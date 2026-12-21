import Foundation
import UIKit
import WebKit

// MARK: - Helper Box Continuation Sekali Panggil untuk callAsyncJavaScript

private final class AsyncJSOnceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Never>?

    init(_ continuation: CheckedContinuation<String, Never>) {
        self.continuation = continuation
    }

    func resumeOnce(_ value: String) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }
}

// MARK: - Ekstensi Eksekusi Async JS Terisolasi di BrowserTabController

extension BrowserTabController {
    /// RONDE72_JS_ERROR_JSON: envelope error JS wajib JSON valid.
    /// Dulu detail localizedDescription (bisa berisi pesan exception
    /// halaman) hanya di-escape backslash + quote; newline/tab/CR/
    /// kontrol lain membuatnya JSON tidak valid, parseEnvelopeJSON
    /// jatuh ke fallback ok:false tanpa error_code, dan detailnya
    /// tanpa cap. Kini detail di-cap 512 byte lalu di-escape penuh
    /// RFC 8259 per scalar: quote, backslash, \b \f \n \r \t, dan
    /// kontrol <0x20 lain sebagai \u00XX. Bentuk envelope dan urutan
    /// kunci sama seperti lama; detail normal yang dulu valid
    /// menghasilkan byte yang sama.
    static func jsErrorEnvelope72(detail: String) -> String {
        let capped72 = PersistenceStore.capUTF8(detail, maxBytes: 512)
        var esc72 = ""
        esc72.reserveCapacity(capped72.utf8.count + 8)
        for scalar in capped72.unicodeScalars {
            switch scalar.value {
            case 0x22: esc72 += "\\\""
            case 0x5C: esc72 += "\\\\"
            case 0x08: esc72 += "\\b"
            case 0x0C: esc72 += "\\f"
            case 0x0A: esc72 += "\\n"
            case 0x0D: esc72 += "\\r"
            case 0x09: esc72 += "\\t"
            default:
                if scalar.value < 0x20 {
                    esc72 += String(format: "\\u%04x", scalar.value)
                } else {
                    esc72.unicodeScalars.append(scalar)
                }
            }
        }
        return "{\"ok\":false,\"error_code\":\"JS_ERROR\",\"detail\":\"\(esc72)\"}"
    }

    /// Jalankan fungsi JavaScript async (mendukung `await` & `MutationObserver`) di `WKContentWorld.defaultClient`
    /// sehingga registry `ref` agent terisolasi dari skrip situs namun memiliki akses penuh ke DOM halaman.
    func callAgentDOMAsyncJS(
        body: String,
        arguments: [String: Any] = [:],
        timeoutSeconds: Double = 10
    ) async -> String {
        let wv = self.webView
        let clamped = min(max(timeoutSeconds, 2.0), 45.0)
        return await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            let box = AsyncJSOnceBox(cont)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(clamped * 1_000_000_000))
                box.resumeOnce(#"{"ok":false,"error_code":"JS_TIMEOUT","detail":"Eksekusi DOM melewati batas waktu."}"#)
            }
            wv.callAsyncJavaScript(
                body,
                arguments: arguments,
                in: nil,
                in: .defaultClient
            ) { result in
                switch result {
                case .success(let val):
                    if let s = val as? String {
                        // Ronde 16: hasil JS bridge cap 4MB; string JSON
                        // (diawali {/[) juga depth<=64.
                        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        let looksJSON = trimmed.hasPrefix("{") || trimmed.hasPrefix("[")
                        if s.utf8.count > JSONDepthGuard.jsBridgeMaxBytes
                            || (looksJSON && !JSONDepthGuard.validateData(
                                Data(s.utf8), maxBytes: JSONDepthGuard.jsBridgeMaxBytes,
                                maxDepth: JSONDepthGuard.jsBridgeMaxDepth)) {
                            box.resumeOnce("")
                        } else {
                            box.resumeOnce(s)
                        }
                    } else if JSONDepthGuard.validateObject(
                                val, maxDepth: JSONDepthGuard.jsBridgeMaxDepth,
                                maxNodes: JSONDepthGuard.jsBridgeMaxNodes,
                                maxStringBytes: JSONDepthGuard.jsBridgeMaxBytes),
                              JSONSerialization.isValidJSONObject(val),
                              let d = try? SafeJSON103.data(withJSONObject: val),
                              d.count <= JSONDepthGuard.jsBridgeMaxBytes,
                              let json = String(data: d, encoding: .utf8) {
                        box.resumeOnce(json)
                    } else if let n = val as? NSNumber {
                        box.resumeOnce(n.doubleValue.isFinite ? n.stringValue : "")
                    } else {
                        box.resumeOnce("")
                    }
                case .failure(let err):
                    box.resumeOnce(Self.jsErrorEnvelope72(
                        detail: err.localizedDescription))
                }
            }
        }
    }

    /// Tunggu navigasi WebKit selesai + `document.readyState` siap + quiet window DOM 420ms.
    func waitForPageReadyAndSettled(navigationTimeoutMs: Int = 9000, settleQuietMs: Int = 420) async {
        if isLoading {
            await waitForFinishLoading(timeoutMs: navigationTimeoutMs)
        }
        let settleJS = """
        \(BrowserDOMEngine.bootstrapLibraryJS)
        await window.__baysDOM.waitForReadyAndSettle(quietMs, maxWaitMs);
        return JSON.stringify({
          url: location.href || '',
          title: document.title || '',
          readyState: document.readyState || ''
        });
        """
        _ = await callAgentDOMAsyncJS(
            body: settleJS,
            arguments: [
                "quietMs": settleQuietMs,
                "maxWaitMs": min(max(navigationTimeoutMs / 2, 1200), 3200)
            ],
            timeoutSeconds: 6
        )
        if let wv = webViewInstance {
            if let u = wv.url?.absoluteString, !u.isEmpty { urlString = u }
            if let t = wv.title, !t.isEmpty { title = t }
        }
    }
}

// MARK: - Mesin DOM Terstruktur v2 (Ref Stabil e1..eN, Revisi r1..rN, Strict Actionability, Auto-Diff, Blocker Detector)

enum BrowserDOMEngine {
    /// Ronde 30 A3: argumen tool numerik dijepit di domain Double
    /// sebelum konversi Int; NaN/inf/absen memakai default. Int(1e30)
    /// langsung adalah crash, bukan clamp.
    static func clampedToolInt(_ value: Double?, default fallback: Int,
                               min lo: Int = -1_000_000,
                               max hi: Int = 1_000_000) -> Int {
        guard let value, value.isFinite else { return fallback }
        return Int(min(max(value, Double(lo)), Double(hi)))
    }

    /// Ronde 30 A1: blocker fail-closed. Field absen/bukan string
    /// dikenal (timeout/error JS) BUKAN "none"; mutasi tidak boleh
    /// jalan atas bukti yang tidak terbaca.
    static func normalizedBlocker(_ raw: Any?) -> String {
        guard let s = raw as? String,
              ["none", "AUTH_REQUIRED", "AUTH_WALL",
               "CAPTCHA_OR_BOT_WALL"].contains(s)
        else { return "BLOCKED_UNKNOWN" }
        return s
    }

    /// Library JS deterministik yang dipasang idempoten di `WKContentWorld.defaultClient`.
    static let bootstrapLibraryJS: String = #"""
    if (!window.__baysDOM) {
      window.__baysDOM = (function() {
        const state = {
          rev: 0,
          epoch: 1,
          lastUrl: '',
          nextRefNum: 1,
          elToRef: new WeakMap(),
          refToEl: new Map(),
          refMeta: new Map(),
          prevLineMap: new Map(),
          lastAutoDismissedAt: 0,
          // Ronde 29 B4: nonce atribut ref per tab/halaman; atribut
          // data-bays-ref bawaan halaman bukan bukti identitas.
          refNonce: (function() {
            try {
              const buf = new Uint8Array(8);
              (window.crypto || {}).getRandomValues
                ? window.crypto.getRandomValues(buf)
                : buf.forEach(function(_, i) { buf[i] = Math.floor(Math.random() * 256); });
              return Array.from(buf).map(b => b.toString(16).padStart(2, '0')).join('');
            } catch (_) { return String(Date.now()) + Math.floor(Math.random() * 1e9); }
          })(),
          lastRefError: ''
        };

        function refAttrName() { return 'data-bays-ref-' + state.refNonce; }

        // Ronde 29 B4: bersihkan atribut data-bays-ref* bawaan halaman
        // sebelum cap kita dipasang, agar halaman tidak bisa menanam ref.
        function stripPageRefAttrs(el) {
          try {
            Array.from(el.attributes || []).forEach(function(attr) {
              if (attr.name.indexOf('data-bays-ref') === 0
                  || attr.name === 'data-bays-idx') el.removeAttribute(attr.name);
            });
          } catch (_) {}
        }

        function stampRef(el, ref) {
          stripPageRefAttrs(el);
          el.setAttribute(refAttrName(), ref);
        }

        // Konteks identitas ref untuk self-healing ketat (R29 B4).
        function refContextOf(el) {
          const form = el.form || el.closest('form');
          const landmarkEl = el.closest('nav, header, dialog, [role="dialog"], [aria-modal="true"], form, footer, main');
          const rowEl = el.closest('tr, li, [role="row"], [role="listitem"]');
          return {
            formID: form ? String(form.id || form.getAttribute('name') || '') : '',
            landmark: landmarkEl ? landmarkEl.tagName.toLowerCase() : '',
            rowContext: rowEl ? normText(rowEl.innerText || rowEl.textContent || '', 80) : ''
          };
        }

        function normText(s, maxLen) {
          const clean = String(s || '').replace(/\s+/g, ' ').trim();
          if (!maxLen || clean.length <= maxLen) return clean;
          return clean.slice(0, maxLen - 1) + '…';
        }

        function isElementVisible(el) {
          if (!el || !el.isConnected || !el.getBoundingClientRect) return false;
          const style = window.getComputedStyle(el);
          if (!style) return false;
          if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity || '1') <= 0.02) {
            return false;
          }
          if (el.getAttribute('aria-hidden') === 'true') return false;
          const r = el.getBoundingClientRect();
          return r.width >= 3 && r.height >= 3;
        }

        function isInViewport(rect) {
          const vw = window.innerWidth || document.documentElement.clientWidth || 390;
          const vh = window.innerHeight || document.documentElement.clientHeight || 780;
          return rect.bottom > 0 && rect.right > 0 && rect.top < vh && rect.left < vw;
        }

        function isSensitiveField(el) {
          if (!el) return false;
          // Ronde 29 B5: union semua sinyal, tanpa short-circuit name:
          // type + autocomplete + name + id + placeholder + aria-label
          // + label terkait semuanya diperiksa.
          const rawType = String(el.type || '').toLowerCase();
          if (rawType === 'password') return true;
          const autoTokens = String(el.getAttribute('autocomplete') || '')
            .toLowerCase().split(/\s+/).filter(Boolean);
          if (autoTokens.some(t => t === 'one-time-code'
              || t === 'current-password' || t === 'new-password'
              || t.indexOf('cc-') === 0)) return true;
          let labelText = '';
          try {
            if (el.id) {
              const lbl = document.querySelector('label[for="' + CSS.escape(el.id) + '"]');
              if (lbl) labelText += ' ' + (lbl.innerText || lbl.textContent || '');
            }
            const parentLbl = el.closest('label');
            if (parentLbl) labelText += ' ' + (parentLbl.innerText || parentLbl.textContent || '');
          } catch (_) {}
          const signals = [
            String(el.name || ''), String(el.id || ''),
            String(el.getAttribute('placeholder') || ''),
            String(el.getAttribute('aria-label') || ''),
            labelText
          ].join(' ').toLowerCase();
          if (/(password|passwd|one[-_ ]?time[-_ ]?code|otp|cvv|cvc|credit[-_ ]?card|card[-_ ]?number|cc[-_]|pin[-_ ]?code)/.test(signals)) return true;
          return false;
        }

        function inferRole(el) {
          const explicit = String(el.getAttribute('role') || '').toLowerCase().trim();
          if (explicit) return explicit;
          const tag = el.tagName.toLowerCase();
          if (tag === 'a') return 'link';
          if (tag === 'button' || tag === 'summary') return 'button';
          if (tag === 'select') return 'combobox';
          if (tag === 'textarea') return 'textbox';
          if (tag === 'input') {
            const t = String(el.type || 'text').toLowerCase();
            if (t === 'submit' || t === 'button' || t === 'reset') return 'button';
            if (t === 'checkbox') return 'checkbox';
            if (t === 'radio') return 'radio';
            if (t === 'search') return 'searchbox';
            return 'textbox';
          }
          if (el.isContentEditable) return 'textbox';
          return tag;
        }

        function computeAccessibleName(el) {
          const aria = el.getAttribute('aria-label');
          if (aria && aria.trim()) return normText(aria, 76);
          const labelledBy = el.getAttribute('aria-labelledby');
          if (labelledBy) {
            const parts = labelledBy.split(/\s+/).map(id => {
              const target = document.getElementById(id);
              return target ? (target.innerText || target.textContent || '') : '';
            }).filter(Boolean);
            if (parts.length) return normText(parts.join(' '), 76);
          }
          const tag = el.tagName.toLowerCase();
          if (tag === 'input' || tag === 'textarea' || tag === 'select') {
            if (el.id) {
              try {
                const lbl = document.querySelector('label[for="' + CSS.escape(el.id) + '"]');
                if (lbl && lbl.innerText) return normText(lbl.innerText, 76);
              } catch (_) {}
            }
            const parentLbl = el.closest('label');
            if (parentLbl && parentLbl.innerText) {
              const pt = normText(parentLbl.innerText, 76);
              if (pt) return pt;
            }
            const ph = el.getAttribute('placeholder') || el.getAttribute('title') || el.name || el.id || '';
            if (ph) return normText(ph, 76);
          }
          const txt = el.innerText || el.textContent || el.value || el.getAttribute('title') || el.getAttribute('alt') || '';
          return normText(txt, 76);
        }

        function getOrAssignRef(el, metaHint) {
          let existing = state.elToRef.get(el);
          if (existing) return existing;
          // Ronde 29 B4: re-render SPA hanya mewarisi ref bila tepat
          // 1 kandidat cocok (tag, role, accessibleName, href,
          // formID/landmark, rowContext); 0/>=2 = ref baru.
          if (metaHint && state.lastUrl === (location.href || '')) {
            const matches = [];
            for (const [oldRef, oldMeta] of state.refMeta.entries()) {
              const oldEl = state.refToEl.get(oldRef);
              if (oldEl && oldEl.isConnected) continue;
              if (oldMeta.tag === metaHint.tag &&
                  oldMeta.role === metaHint.role &&
                  oldMeta.name && oldMeta.name === metaHint.name &&
                  (oldMeta.href || '') === (metaHint.href || '') &&
                  (oldMeta.formID || '') === (metaHint.formID || '') &&
                  (oldMeta.landmark || '') === (metaHint.landmark || '') &&
                  (oldMeta.rowContext || '') === (metaHint.rowContext || '')) {
                matches.push(oldRef);
              }
            }
            if (matches.length === 1) {
              state.elToRef.set(el, matches[0]);
              state.refToEl.set(matches[0], el);
              return matches[0];
            }
          }
          const assigned = 's' + state.epoch + ':e' + (state.nextRefNum++);
          state.elToRef.set(el, assigned);
          state.refToEl.set(assigned, el);
          return assigned;
        }

        function highlightElement(el, refLabel, colorHex) {
          try {
            if (!el || !el.getBoundingClientRect || !document.body) return;
            const r = el.getBoundingClientRect();
            const box = document.createElement('div');
            const col = colorHex || '#F97316';
            box.style.cssText = [
              'position:fixed',
              'left:' + Math.max(0, Math.round(r.left - 3)) + 'px',
              'top:' + Math.max(0, Math.round(r.top - 3)) + 'px',
              'width:' + Math.round(r.width + 6) + 'px',
              'height:' + Math.round(r.height + 6) + 'px',
              'border:2px solid ' + col,
              'background:rgba(249,115,22,0.14)',
              'border-radius:6px',
              'z-index:2147483647',
              'pointer-events:none',
              'transition:opacity 0.25s ease'
            ].join(';');
            if (refLabel) {
              const badge = document.createElement('span');
              badge.textContent = refLabel;
              badge.style.cssText = 'position:absolute;top:-17px;left:-2px;background:' + col + ';color:#fff;font:700 10px -apple-system,monospace;padding:1px 5px;border-radius:4px;';
              box.appendChild(badge);
            }
            document.body.appendChild(box);
            setTimeout(function() {
              box.style.opacity = '0';
              setTimeout(function() { box.remove(); }, 260);
            }, 560);
          } catch (_) {}
        }

        async function waitForReadyAndSettle(quietMs, maxWaitMs) {
          const qMs = Math.max(120, quietMs || 420);
          const capMs = Math.max(qMs + 150, maxWaitMs || 2600);
          const start = Date.now();

          while (document.readyState === 'loading' && (Date.now() - start) < capMs) {
            await new Promise(r => setTimeout(r, 60));
          }
          const remain = capMs - (Date.now() - start);
          if (remain <= 80 || !document.documentElement) {
            return Date.now() - start;
          }

          await new Promise(resolve => {
            let quietTimer = null;
            let capTimer = null;
            let obs = null;
            function done() {
              if (quietTimer) clearTimeout(quietTimer);
              if (capTimer) clearTimeout(capTimer);
              if (obs) obs.disconnect();
              resolve();
            }
            obs = new MutationObserver(function(mutations) {
              let significant = false;
              for (const m of mutations) {
                if (m.type === 'childList' && (m.addedNodes.length > 0 || m.removedNodes.length > 0)) {
                  significant = true; break;
                }
                if (m.type === 'attributes') {
                  significant = true; break;
                }
              }
              if (significant) {
                if (quietTimer) clearTimeout(quietTimer);
                quietTimer = setTimeout(done, qMs);
              }
            });
            obs.observe(document.documentElement, {
              childList: true,
              subtree: true,
              attributes: true,
              attributeFilter: ['class', 'style', 'disabled', 'aria-expanded', 'aria-hidden', 'open', 'value']
            });
            quietTimer = setTimeout(done, qMs);
            capTimer = setTimeout(done, remain);
          });
          return Date.now() - start;
        }

        // Blocker WAJIB multi-sinyal: satu sinyal lemah (form login tersembunyi,
        // invisible reCAPTCHA, iframe kecil di luar viewport) TIDAK cukup untuk
        // Ambil Alih. Keputusan + sinyal bukti dicatat agar agent bisa menganalisis.
        function blockerEvidence() {
          const titleLower = String(document.title || '').toLowerCase();
          const urlLower = String(location.href || '').toLowerCase();
          const bodySnippet = normText((document.body && document.body.innerText) ? document.body.innerText.slice(0, 2400) : '', 2400).toLowerCase();
          const signals = [];
          function bigInViewport(el, minW, minH) {
            if (!el || !isElementVisible(el)) return false;
            const r = el.getBoundingClientRect();
            return r.width >= minW && r.height >= minH && isInViewport(r);
          }

          // CAPTCHA: elemen tantangan besar terlihat DI viewport + sinyal kedua.
          const captchaEls = Array.from(document.querySelectorAll(
            'iframe[src*="challenges.cloudflare.com"], iframe[src*="recaptcha"], iframe[src*="hcaptcha.com"], #cf-challenge-running, .cf-turnstile, .g-recaptcha, .h-captcha'
          ));
          const captchaVisible = captchaEls.some(el => bigInViewport(el, 50, 50));
          if (captchaVisible) signals.push('captcha_element_visible_50x50_viewport');
          const challengeText = /(verify you are human|verifikasi bahwa anda manusia|checking your browser|security check|are you a robot|i am not a robot|saya bukan robot)/.test(bodySnippet);
          if (challengeText) signals.push('challenge_text_visible');
          const challengeTitle = /(just a moment|attention required|security check|verify)/.test(titleLower);
          if (challengeTitle) signals.push('challenge_title');
          if (captchaVisible && (challengeText || challengeTitle)) {
            return { blocker: 'CAPTCHA_OR_BOT_WALL', signals: signals, confidence: 'high' };
          }
          if (!captchaVisible && challengeTitle && challengeText && /(cloudflare|checking your browser)/.test(bodySnippet)) {
            signals.push('cloudflare_interstitial_text');
            return { blocker: 'CAPTCHA_OR_BOT_WALL', signals: signals, confidence: 'high' };
          }

          // AUTH: password besar terlihat di viewport (wajib) + minimal 1 sinyal
          // pendukung (path/title auth ATAU form login utuh terlihat).
          const pwVisible = Array.from(document.querySelectorAll('input[type="password"]'))
            .some(el => bigInViewport(el, 80, 20));
          if (pwVisible) signals.push('password_field_visible_viewport');
          const authPath = /(\/login|\/signin|\/sign-in|\/auth|\/sso|\/account\/login)/.test(urlLower) ||
                           /(sign in|log in|masuk|autentikasi)/.test(titleLower);
          if (authPath) signals.push('auth_url_or_title');
          const userField = Array.from(document.querySelectorAll(
            'input[type="email"], input[autocomplete="username"], input[name*="user" i], input[name*="email" i]'
          )).some(el => bigInViewport(el, 80, 20));
          const loginSubmit = Array.from(document.querySelectorAll('button, input[type="submit"], [role="button"]'))
            .filter(el => bigInViewport(el, 40, 20))
            .some(el => /^(sign in|log in|login|masuk|continue|lanjut)$/i.test(
              normText(el.innerText || el.value || el.getAttribute('aria-label') || '', 30)));
          if (userField && loginSubmit) signals.push('login_form_complete_visible');
          if (pwVisible && (authPath || (userField && loginSubmit))) {
            return { blocker: 'AUTH_REQUIRED', signals: signals, confidence: 'high' };
          }
          // Sinyal tunggal = false positive ditolak, dicatat sebagai bukti lemah.
          return { blocker: 'none', signals: signals, confidence: signals.length ? 'weak_rejected' : 'none' };
        }

        function detectBlockers() {
          return blockerEvidence().blocker;
        }

        function findCookieBannerInfo(autoDismiss) {
          const selectors = [
            '#onetrust-banner-sdk', '#CybotCookiebotDialog', '.cc-window', '.cc-banner',
            '[id*="cookie-banner" i]', '[class*="cookie-banner" i]', '[id*="cookie-consent" i]',
            '[class*="cookie-consent" i]', '[aria-label*="cookie" i]', '[id*="gdpr" i]'
          ];
          let banner = null;
          for (const sel of selectors) {
            try {
              const found = document.querySelector(sel);
              if (found && isElementVisible(found)) { banner = found; break; }
            } catch (_) {}
          }
          if (!banner) {
            // Cek dialog/fixed overlay kecil yang teksnya jelas soal cookie
            const dialogs = Array.from(document.querySelectorAll('dialog[open], [role="dialog"], [role="alertdialog"]')).filter(isElementVisible);
            for (const d of dialogs) {
              const t = String(d.innerText || '').toLowerCase();
              if (t.length < 1200 && (t.includes('we use cookies') || t.includes('cookie policy') || t.includes('kami menggunakan cookie'))) {
                banner = d;
                break;
              }
            }
          }
          if (!banner) return { detected: false, dismissed: false, summary: 'none' };

          const btns = Array.from(banner.querySelectorAll('button, a[role="button"], input[type="button"], input[type="submit"]')).filter(isElementVisible);
          const acceptRegex = /^(accept|accept all|allow all|agree|i agree|got it|ok|okay|setuju|terima|terima semua|tutup|close)$/i;
          let safeBtn = btns.find(b => acceptRegex.test(normText(b.innerText || b.value || b.getAttribute('aria-label') || '', 40)));
          if (!safeBtn) {
            safeBtn = btns.find(b => /(accept all|terima semua|allow all|setuju|got it)/i.test(normText(b.innerText || b.value || '', 50)));
          }

          if (autoDismiss && safeBtn && (Date.now() - state.lastAutoDismissedAt > 2000)) {
            state.lastAutoDismissedAt = Date.now();
            try {
              safeBtn.click();
              return { detected: true, dismissed: true, summary: 'auto-dismissed ("' + computeAccessibleName(safeBtn) + '")' };
            } catch (_) {}
          }

          const btnRefs = btns.slice(0, 3).map(b => {
            const nm = computeAccessibleName(b) || 'button';
            const r = getOrAssignRef(b, { tag: b.tagName.toLowerCase(), role: 'button', name: nm, href: '' });
            return r + ' "' + nm + '"';
          });
          return {
            detected: true,
            dismissed: false,
            summary: btnRefs.length ? ('active [' + btnRefs.join(', ') + ']') : 'active'
          };
        }

        function deepQueryAll(rootNode, selector, limit) {
          const out = [];
          const seenRoots = new Set();
          function walk(node) {
            if (!node || out.length >= (limit || 400) || seenRoots.has(node)) return;
            seenRoots.add(node);
            try {
              node.querySelectorAll(selector).forEach(el => { if (out.length < (limit || 400)) out.push(el); });
            } catch (_) {}
            let all = [];
            try { all = Array.from(node.querySelectorAll('*')); } catch (_) {}
            for (const el of all) {
              if (el.shadowRoot) walk(el.shadowRoot);
              if (out.length >= (limit || 400)) break;
            }
          }
          walk(rootNode || document);
          return out;
        }

        function deepElementFromPoint(x, y) {
          let el = document.elementFromPoint(x, y);
          let guard = 0;
          while (el && el.shadowRoot && guard++ < 6) {
            const inner = el.shadowRoot.elementFromPoint ? el.shadowRoot.elementFromPoint(x, y) : null;
            if (!inner || inner === el) break;
            el = inner;
          }
          return el;
        }

        function isComposedAncestor(ancestor, el) {
          let cur = el;
          let guard = 0;
          while (cur && guard++ < 40) {
            if (cur === ancestor) return true;
            cur = cur.parentNode || (cur.getRootNode && cur.getRootNode().host) || null;
            if (cur && cur.nodeType === 11) cur = cur.host;
          }
          return false;
        }

        function formatElementLine(ref, meta) {
          let line = '  ' + ref + ' ' + meta.role;
          if (meta.name) line += ' "' + meta.name.replace(/"/g, "'") + '"';
          if (meta.sensitive) {
            // Ronde 29 B5: nilai sensitif selalu [SENSITIVE_MASKED].
            if (meta.value) line += ' val="[SENSITIVE_MASKED]"';
            line += ' [SENSITIVE/PASSWORD - minta Ambil Alih]';
          } else if (meta.value !== undefined && meta.value !== '') {
            line += ' val="' + normText(meta.value, 42).replace(/"/g, "'") + '"';
          }
          if (meta.checked === true) line += ' [checked]';
          if (meta.disabled) line += ' [disabled]';
          if (meta.href) line += ' -> ' + normText(meta.href, 110);
          if (meta.landmark) line += ' [' + meta.landmark + ']';
          if (!meta.inViewport) line += ' [offscreen]';
          return line;
        }


        function cleanBlockText(el, maxLen) {
          let t = String((el && (el.innerText || el.textContent)) || '');
          t = t.replace(/[ \t]+\n/g, '\n').replace(/\n{3,}/g, '\n\n').trim();
          // Buang label UI tombol umum di ekor blok pesan
          t = t.replace(/\n(Salin|Copy|Bagikan|Share|Suka|Tidak suka|Like|Dislike|Coba lagi|Retry|Dengarkan|Listen)\s*$/gi, '').trim();
          if (maxLen && t.length > maxLen) t = t.slice(0, maxLen - 1) + '…';
          return t;
        }

        function inferChatRole(el) {
          const attr = String(el.getAttribute('data-message-author-role') || el.getAttribute('data-author-role') || el.getAttribute('data-author') || '').toLowerCase();
          if (attr.includes('user') || attr.includes('human')) return 'user';
          if (attr.includes('assistant') || attr.includes('model')) return 'assistant';
          // Kontainer level-turn (mis. ChatGPT conversation-turn):
          // role dari turunan penanda role di dalamnya.
          const inner = el.querySelector ? el.querySelector('[data-message-author-role], [data-author-role]') : null;
          if (inner && inner !== el) {
            const innerRole = inferChatRole(inner);
            if (innerRole !== 'message') return innerRole;
          }
          const tag = el.tagName.toLowerCase();
          const cls = String(el.className || '').toLowerCase();
          const testId = String(el.getAttribute('data-testid') || '').toLowerCase();
          const aria = String(el.getAttribute('aria-label') || '').toLowerCase();
          if (tag === 'user-query' || cls.includes('user-query') || cls.includes('user-message') ||
              cls.includes('user-turn') || cls.includes('human') ||
              testId.includes('user') || aria.startsWith('you') || aria.startsWith('anda')) return 'user';
          if (tag === 'model-response' || cls.includes('model-response') || cls.includes('assistant') ||
              cls.includes('markdown') || testId.includes('assistant') || testId.includes('model')) return 'assistant';
          return 'message';
        }

        function extractChatMessages(root) {
          const selectors = [
            '[data-message-author-role]', 'message-content', 'model-response', 'user-query',
            '.model-response-text', '[class*="message-content" i]', '[class*="chat-message" i]',
            '[class*="response-content" i]', '[data-testid*="conversation-turn" i]',
            '[data-author-role]', '[class*="user-turn" i]', '[class*="assistant-turn" i]',
            '[class*="markdown" i]'
          ].join(',');
          let els = [];
          try { els = Array.from(root.querySelectorAll(selectors)).filter(isElementVisible); } catch (_) { els = []; }
          // Buang elemen yang termuat di elemen pesan lain (hindari duplikat induk-anak)
          els = els.filter(el => !els.some(other => other !== el && other.contains(el)));
          const items = [];
          const seen = new Set();
          for (const el of els) {
            const text = cleanBlockText(el, 2200);
            if (!text || text.length < 2) continue;
            const key = text.slice(0, 120).toLowerCase();
            if (seen.has(key)) continue;
            seen.add(key);
            items.push({ role: inferChatRole(el), text: text });
          }
          if (!items.length) return '';
          const last = items.slice(-8);
          // Anggaran total ~6500 char, prioritaskan pesan terakhir
          let budget = 6500;
          const kept = [];
          for (let i = last.length - 1; i >= 0; i--) {
            const item = last[i];
            const take = Math.min(item.text.length, Math.max(400, budget));
            kept.unshift({ role: item.role, text: item.text.slice(0, take) });
            budget -= take;
            if (budget <= 0) break;
          }
          return kept.map((m, i) => '[PESAN ' + (i + 1) + ' | ' + m.role + ']\n' + m.text).join('\n\n');
        }

        function extractMainContentText(root) {
          const chat = extractChatMessages(root);
          if (chat) return 'CHAT_MESSAGES (urutan percakapan, terakhir paling bawah):\n' + chat;
          const source = root.querySelector('article') || root.querySelector('main') ||
                         root.querySelector('[role="main"]') || root;
          const clone = source.cloneNode(true);
          clone.querySelectorAll('script, style, noscript, svg, nav, footer, aside, header, form, button, [aria-hidden="true"]').forEach(n => n.remove());
          let text = String(clone.innerText || clone.textContent || '');
          const lines = [];
          const seen = new Set();
          for (const raw of text.split('\n')) {
            const line = raw.replace(/\s+/g, ' ').trim();
            if (line.length < 3) continue;
            const key = line.slice(0, 100).toLowerCase();
            if (seen.has(key)) continue;
            seen.add(key);
            lines.push(line);
          }
          text = lines.join('\n').slice(0, 5500);
          return text ? ('MAIN_CONTENT:\n' + text) : '';
        }

        function extractStructuredContentSummary(root) {
          const lines = [];

          // 1. Pola khusus Hacker News / situs daftar berita berbaris (.athing)
          const hnRows = Array.from(root.querySelectorAll('tr.athing'));
          if (hnRows.length > 0) {
            hnRows.slice(0, 15).forEach(function(row, idx) {
              const titleLink = row.querySelector('.titleline > a') || row.querySelector('a.storylink') || row.querySelector('td.title a[href]');
              if (!titleLink) return;
              const title = normText(titleLink.innerText || titleLink.textContent, 120);
              const href = titleLink.href || titleLink.getAttribute('href') || '';
              const siteEl = row.querySelector('.sitestr');
              const site = siteEl ? (' (' + normText(siteEl.innerText, 40) + ')') : '';
              const subRow = row.nextElementSibling;
              let metaInfo = '';
              if (subRow) {
                const score = subRow.querySelector('.score');
                const subLinks = Array.from(subRow.querySelectorAll('a'));
                const cmtLink = subLinks.find(a => /comment|discuss/i.test(a.innerText || ''));
                const parts = [];
                if (score) parts.push(normText(score.innerText, 24));
                if (cmtLink) parts.push(normText(cmtLink.innerText, 28));
                if (parts.length) metaInfo = ' | ' + parts.join(' · ');
              }
              const ref = state.elToRef.get(titleLink);
              const refTag = ref ? (' [' + ref + ']') : '';
              lines.push((idx + 1) + '. ' + title + site + metaInfo + (href ? (' -> ' + href) : '') + refTag);
            });
            return lines.join('\n');
          }

          // 2. Heading, Alert, Artikel, atau Kartu Item Utama
          const alerts = Array.from(root.querySelectorAll('[role="alert"], [role="status"], .error, .alert')).filter(isElementVisible);
          alerts.slice(0, 3).forEach(function(a) {
            const t = normText(a.innerText, 120);
            if (t) lines.push('! ALERT: ' + t);
          });

          const blocks = Array.from(root.querySelectorAll('h1, h2, h3, article, [role="article"], main p, table tr, ul > li, ol > li'))
            .filter(isElementVisible);
          const seen = new Set();
          for (const b of blocks) {
            if (lines.length >= 20) break;
            const tag = b.tagName.toLowerCase();
            const txt = normText(b.innerText || b.textContent, 145);
            if (!txt || txt.length < 10) continue;
            // Hindari duplikasi induk-anak yang persis sama
            const key = txt.slice(0, 60).toLowerCase();
            if (seen.has(key)) continue;
            seen.add(key);
            if (tag === 'h1' || tag === 'h2' || tag === 'h3') {
              lines.push('# ' + txt);
            } else {
              const firstLink = b.querySelector && b.querySelector('a[href]');
              const ref = firstLink ? state.elToRef.get(firstLink) : null;
              lines.push('- ' + txt + (ref ? (' [' + ref + ']') : ''));
            }
          }

          if (lines.length === 0) {
            const fallbackText = normText(root.innerText || '', 1600);
            if (fallbackText) lines.push(fallbackText);
          }
          return lines.join('\n');
        }

        function collectSnapshot(opts) {
          const options = opts || {};
          const mode = String(options.mode || 'interactive').toLowerCase();
          const scopeRef = String(options.scopeRef || '').trim();
          const maxInteractive = Math.min(Math.max(Number(options.maxElements || 85), 15), 120);
          const autoDismissCookies = options.autoDismissCookies !== false;

          const currentUrl = location.href || 'about:blank';
          if (currentUrl !== state.lastUrl) {
            if (state.lastUrl) {
              state.epoch += 1;
              state.nextRefNum = 1;
              state.refToEl = new Map();
              state.refMeta = new Map();
              state.elToRef = new WeakMap();
            }
            state.lastUrl = currentUrl;
            state.prevLineMap = new Map();
          }

          const cookieInfo = findCookieBannerInfo(autoDismissCookies);
          let root = document.body || document.documentElement;
          if (scopeRef) {
            const scopedEl = resolveTargetElement({ ref: scopeRef, selector: scopeRef });
            if (scopedEl) root = scopedEl;
          }
          if (!root) {
            return { ok: false, rev: state.rev, text: 'DOM halaman belum siap.' };
          }

          if (mode === 'html') {
            return {
              ok: true,
              rev: state.rev,
              blocker: detectBlockers(),
              scrollBucket: Math.floor((window.scrollY || 0) / 200),
              text: String(root.outerHTML || '').slice(0, Number(options.maxChars || 8000))
            };
          }

          if (mode === 'read' || mode === 'text') {
            const cleanBody = extractMainContentText(root).slice(0, Number(options.maxChars || 9000));
            state.rev += 1;
            const blocker = detectBlockers();
            const header = [
              'PAGE:',
              '  rev: r' + state.rev,
              '  url: ' + currentUrl,
              '  title: ' + normText(document.title, 100),
              '  blockers: ' + blocker,
              '',
              'READ_CONTENT:',
              cleanBody || '(tidak ada teks utama)'
            ].join('\n');
            return {
              ok: true,
              rev: state.rev,
              blocker: blocker,
              scrollBucket: Math.floor((window.scrollY || 0) / 200),
              text: header
            };
          }

          // Mode interactive / links
          const query = (mode === 'links')
            ? 'a[href]'
            : 'a[href], button, input:not([type="hidden"]), textarea, select, summary, [role="button"], [role="link"], [role="tab"], [role="menuitem"], [role="checkbox"], [role="radio"], [role="combobox"], [role="textbox"], [role="switch"], [contenteditable="true"], [onclick]';

          const rawCandidates = deepQueryAll(root, query, 400).filter(isElementVisible);

          // Urutkan elemen dalam viewport lebih dulu, sambil menjaga urutan baca vertikal
          const decorated = rawCandidates.map(function(el, domOrder) {
            const r = el.getBoundingClientRect();
            return { el: el, rect: r, inVP: isInViewport(r), domOrder: domOrder };
          });
          decorated.sort(function(a, b) {
            if (a.inVP !== b.inVP) return a.inVP ? -1 : 1;
            return a.domOrder - b.domOrder;
          });

          const totalInteractive = decorated.length;
          const selected = decorated.slice(0, maxInteractive);
          const currLineMap = new Map();
          const interactiveLines = [];

          selected.forEach(function(item, idx) {
            const el = item.el;
            const tag = el.tagName.toLowerCase();
            const role = inferRole(el);
            const name = computeAccessibleName(el);
            const href = (tag === 'a' && el.href) ? el.href : '';
            const sensitive = isSensitiveField(el);
            let val = '';
            if (tag === 'input' || tag === 'textarea' || tag === 'select') {
              if (el.type === 'checkbox' || el.type === 'radio') {
                val = '';
              } else if (sensitive) {
                // Ronde 29 B5: nilai asli tidak pernah masuk snapshot.
                val = String(el.value || '') ? '[SENSITIVE_MASKED]' : '';
              } else {
                val = String(el.value || '');
              }
            }
            const checked = (el.type === 'checkbox' || el.type === 'radio') ? !!el.checked : (el.getAttribute('aria-checked') === 'true');
            const disabled = !!el.disabled || el.getAttribute('aria-disabled') === 'true';
            const ctx = refContextOf(el);

            const meta = {
              tag: tag,
              role: role,
              name: name,
              href: href,
              value: val,
              checked: checked,
              disabled: disabled,
              sensitive: sensitive,
              inViewport: item.inVP,
              landmark: ctx.landmark,
              formID: ctx.formID,
              rowContext: ctx.rowContext,
              idx: idx
            };
            const ref = getOrAssignRef(el, meta);
            state.refMeta.set(ref, meta);
            stampRef(el, ref);
            el.setAttribute('data-bays-idx', String(idx));

            const line = formatElementLine(ref, meta);
            currLineMap.set(ref, line);
            interactiveLines.push(line);
          });

          // Hitung diff terhadap revisi sebelumnya
          const diffLines = [];
          const prevRev = state.rev;
          for (const [oldRef, oldLine] of state.prevLineMap.entries()) {
            if (!currLineMap.has(oldRef)) {
              diffLines.push('  -' + oldLine.slice(1));
            }
          }
          for (const [newRef, newLine] of currLineMap.entries()) {
            const oldLine = state.prevLineMap.get(newRef);
            if (!oldLine || oldLine !== newLine) {
              diffLines.push('  +' + newLine.slice(1));
            }
          }

          const domChanged = (prevRev === 0) || (diffLines.length > 0);
          if (domChanged || state.rev === 0) {
            state.rev += 1;
          }
          state.prevLineMap = currLineMap;

          const vw = Math.round(window.innerWidth || 390);
          const vh = Math.round(window.innerHeight || 780);
          const sy = Math.round(window.scrollY || 0);
          const docH = Math.max(
            Math.round((document.documentElement && document.documentElement.scrollHeight) || vh),
            vh
          );
          const maxScroll = Math.max(docH - vh, 1);
          const pct = Math.min(100, Math.max(0, Math.round((sy / maxScroll) * 100)));
          const atBottom = (sy + vh >= docH - 24);
          const blocker = detectBlockers();

          const truncatedCount = Math.max(0, totalInteractive - selected.length);
          const summaryBlock = extractStructuredContentSummary(root);
          const mainContentBlock = extractMainContentText(root);

          // RONDE112_BROWSER_CONTENT_EXTRACT: CONTENT_SUMMARY
          // (judul nyata) tepat sesudah metadata PAGE, sebelum
          // MAIN_CONTENT/INTERACTIVE yang panjang — dulu di ekor
          // sehingga terpotong cap wrap/prefix dan sintesis
          // hanya melihat metadata (device ronde110b).
          const out = [
            'PAGE:',
            '  rev: r' + state.rev + ' epoch: s' + state.epoch,
            '  url: ' + currentUrl,
            '  title: ' + normText(document.title, 100),
            '  scroll: ' + pct + '% (y=' + sy + ', viewport=' + vw + 'x' + vh + ', doc=' + docH + ', at_bottom: ' + atBottom + ')',
            '  blockers: ' + blocker,
            '  cookie_banner: ' + cookieInfo.summary,
            '',
            'CONTENT_SUMMARY:',
            summaryBlock || '  (kosong)',
            '',
            mainContentBlock,
            '',
            'INTERACTIVE (showing ' + selected.length + ' of ' + totalInteractive + ', viewport first):',
            interactiveLines.length ? interactiveLines.join('\n') : '  (tidak ada elemen interaktif terlihat)',
            truncatedCount > 0 ? ('  ... truncated_below: ' + truncatedCount + ' elemen offscreen (pakai browser_scroll atau browser_find)') : ''
          ].filter(s => s !== '').join('\n');

          return {
            ok: true,
            rev: state.rev,
            prevRev: prevRev,
            domChanged: domChanged,
            blocker: blocker,
            scrollY: sy,
            scrollBucket: Math.floor(sy / 200),
            atBottom: atBottom,
            diffText: diffLines.length ? diffLines.slice(0, 35).join('\n') : '  - None',
            text: out
          };
        }

        function normalizeRefToken(raw) {
          if (raw === null || raw === undefined) return '';
          let s = String(raw).trim();
          if (s.startsWith('@')) s = s.slice(1);
          if (/^\d+$/.test(s)) return 's' + state.epoch + ':e' + s;
          const m = s.match(/^(?:s(\d+):)?e(\d+)$/i);
          if (m) {
            const ep = m[1] ? Number(m[1]) : state.epoch;
            if (ep !== state.epoch) return 'stale-epoch:s' + ep + ':e' + m[2];
            return 's' + ep + ':e' + m[2];
          }
          return '';
        }

        // Ronde 32 (temuan 5): ronde32-ref-forgery-guard. Atribut
        // ref/idx di DOM bisa dibaca+ditiru halaman; jalur atribut
        // hanya sah bila tepat 1 elemen dan cocok penuh refMeta.
        function refMetaMatchesElement(meta, el) {
          if (!meta || !el || !el.isConnected) return false;
          if (el.tagName.toLowerCase() !== meta.tag) return false;
          if (inferRole(el) !== meta.role) return false;
          if (meta.name
              && computeAccessibleName(el).toLowerCase()
                 !== meta.name.toLowerCase()) return false;
          const href = (meta.tag === 'a' && el.href) ? el.href : '';
          if (href !== (meta.href || '')) return false;
          const ctx = refContextOf(el);
          return ctx.formID === (meta.formID || '')
            && ctx.landmark === (meta.landmark || '')
            && ctx.rowContext === (meta.rowContext || '');
        }

        function resolveTargetElement(spec) {
          state.lastRefError = '';
          const refTok = normalizeRefToken(spec.ref);
          if (refTok) {
            const direct = state.refToEl.get(refTok);
            if (direct && direct.isConnected) return direct;
            // Ronde 29 B4: hanya atribut ber-nonce kita yang dipercaya;
            // data-bays-ref halaman bukan bukti identitas.
            const byAttrAll = Array.from(document.querySelectorAll(
              '[' + refAttrName() + '="' + refTok + '"]'))
              .filter(function(e) { return e.isConnected; });
            if (byAttrAll.length > 0) {
              const meta0 = state.refMeta.get(refTok);
              if (byAttrAll.length === 1
                  && refMetaMatchesElement(meta0, byAttrAll[0])) {
                state.refToEl.set(refTok, byAttrAll[0]);
                state.elToRef.set(byAttrAll[0], refTok);
                return byAttrAll[0];
              }
              state.lastRefError = 'BROWSER_REF_FORGED_AMBIGUOUS';
              return null;
            }
            // Self-healing ketat: tepat 1 kandidat cocok
            // (tag, role, accessibleName, formID/landmark, rowContext);
            // 0 atau >=2 = BROWSER_REF_STALE_AMBIGUOUS, jangan menebak.
            const meta = state.refMeta.get(refTok);
            if (meta && meta.name) {
              const all = Array.from(document.querySelectorAll(meta.tag || '*')).filter(isElementVisible);
              const candidates = all.filter(function(c) {
                if (inferRole(c) !== meta.role) return false;
                if (computeAccessibleName(c).toLowerCase() !== meta.name.toLowerCase()) return false;
                const ctx = refContextOf(c);
                return ctx.formID === (meta.formID || '')
                  && ctx.landmark === (meta.landmark || '')
                  && ctx.rowContext === (meta.rowContext || '');
              });
              if (candidates.length === 1) {
                state.refToEl.set(refTok, candidates[0]);
                state.elToRef.set(candidates[0], refTok);
                stampRef(candidates[0], refTok);
                return candidates[0];
              }
              state.lastRefError = 'BROWSER_REF_STALE_AMBIGUOUS';
              return null;
            }
            state.lastRefError = 'BROWSER_REF_STALE_AMBIGUOUS';
            return null;
          }
          if (spec.index !== null && spec.index !== undefined && spec.index !== '') {
            const idxStr = String(spec.index);
            const byIdxAll = Array.from(document.querySelectorAll(
              '[data-bays-idx="' + idxStr + '"]'))
              .filter(function(e) { return e.isConnected; });
            if (byIdxAll.length === 1) {
              const cand = byIdxAll[0];
              const candRef = state.elToRef.get(cand);
              const candMeta = candRef ? state.refMeta.get(candRef) : null;
              if (candMeta && candMeta.idx === Number(idxStr)
                  && refMetaMatchesElement(candMeta, cand)) return cand;
            }
            if (byIdxAll.length > 0) {
              state.lastRefError = 'BROWSER_REF_FORGED_AMBIGUOUS';
              return null;
            }
            const asRef = state.refToEl.get('e' + idxStr);
            if (asRef && asRef.isConnected) return asRef;
          }
          if (spec.selector && String(spec.selector).trim()) {
            const rawSel = String(spec.selector).trim();
            const maybeRef = normalizeRefToken(rawSel);
            if (maybeRef && state.refToEl.get(maybeRef)) {
              const rEl = state.refToEl.get(maybeRef);
              if (rEl && rEl.isConnected) return rEl;
            }
            // Selector tidak boleh memakai atribut identitas kita
            // untuk mem-bypass guard ref di atas.
            if (/data-bays-(ref|idx)/i.test(rawSel)) {
              state.lastRefError = 'BROWSER_REF_FORGED_AMBIGUOUS';
              return null;
            }
            try {
              const q = document.querySelector(rawSel);
              if (q) return q;
            } catch (_) {}
          }
          if (spec.text && String(spec.text).trim()) {
            const needle = String(spec.text).toLowerCase().trim();
            const candidates = Array.from(document.querySelectorAll(
              'button, a[href], [role="button"], [role="link"], [role="tab"], [role="menuitem"], input[type="submit"], input[type="button"], summary, label'
            )).filter(isElementVisible);
            const exact = candidates.find(c => computeAccessibleName(c).toLowerCase() === needle);
            if (exact) return exact;
            const partial = candidates.find(c => computeAccessibleName(c).toLowerCase().includes(needle));
            if (partial) return partial;
          }
          if (typeof spec.x === 'number' && typeof spec.y === 'number') {
            return deepElementFromPoint(spec.x, spec.y);
          }
          return null;
        }

        function checkStrictHitTest(el) {
          const r = el.getBoundingClientRect();
          if (r.width < 2 || r.height < 2) {
            return { ok: false, code: 'ELEMENT_NOT_VISIBLE', detail: 'Ukuran elemen 0x0 atau tersembunyi.' };
          }
          const cx = Math.min(Math.max(Math.round(r.left + r.width / 2), 1), (window.innerWidth || 390) - 2);
          const cy = Math.min(Math.max(Math.round(r.top + r.height / 2), 1), (window.innerHeight || 780) - 2);
          const topEl = deepElementFromPoint(cx, cy);
          if (!topEl) {
            return { ok: true, cx: cx, cy: cy };
          }
          // Hit-test pakai contains (target/anak/induk sah), bukan kesamaan persis ===;
          // isComposedAncestor menutup kasus shadow DOM yang tidak terjangkau contains.
          if (el.contains(topEl) || topEl.contains(el) || isComposedAncestor(el, topEl) || isComposedAncestor(topEl, el)) {
            return { ok: true, cx: cx, cy: cy };
          }
          // Izinkan <label> yang membungkus atau menunjuk ke input ini
          if (topEl.tagName === 'LABEL' && (topEl.control === el || (el.id && topEl.getAttribute('for') === el.id))) {
            return { ok: true, cx: cx, cy: cy };
          }
          // Temukan overlay/dialog pembungkus yang menutupi elemen
          const overlayRoot = topEl.closest('dialog, [role="dialog"], [role="alertdialog"], [id*="cookie" i], [class*="modal" i], [class*="overlay" i], [class*="popup" i]') || topEl;
          const overlayBtns = Array.from(overlayRoot.querySelectorAll('button, a[role="button"], [aria-label*="close" i], [aria-label*="tutup" i]'))
            .filter(isElementVisible)
            .slice(0, 4)
            .map(function(b) {
              const nm = computeAccessibleName(b) || b.tagName.toLowerCase();
              const oRef = getOrAssignRef(b, { tag: b.tagName.toLowerCase(), role: 'button', name: nm, href: '' });
              return oRef + ' (' + nm + ')';
            });
          return {
            ok: false,
            code: 'OBSCURED_BY',
            detail: 'Elemen tertutup di (' + cx + ',' + cy + ') oleh <' + topEl.tagName.toLowerCase() + '> "' + normText(overlayRoot.innerText || topEl.className || '', 80) + '"',
            obscuringButtons: overlayBtns
          };
        }

        function dispatchRealisticClick(el, cx, cy) {
          const opts = { bubbles: true, cancelable: true, view: window, clientX: cx, clientY: cy };
          try { el.dispatchEvent(new PointerEvent('pointerdown', opts)); } catch (_) {}
          el.dispatchEvent(new MouseEvent('mousedown', opts));
          if (el.focus) el.focus({ preventScroll: true });
          try { el.dispatchEvent(new PointerEvent('pointerup', opts)); } catch (_) {}
          el.dispatchEvent(new MouseEvent('mouseup', opts));
          el.click();
        }

        function setNativeValue(el, nextVal) {
          if (el.isContentEditable) {
            let inserted = false;
            try {
              el.focus({ preventScroll: true });
              const sel = window.getSelection();
              const range = document.createRange();
              range.selectNodeContents(el);
              sel.removeAllRanges();
              sel.addRange(range);
              inserted = document.execCommand('insertText', false, nextVal);
            } catch (_) { inserted = false; }
            if (!inserted || String(el.innerText || '').trim() !== String(nextVal).trim()) {
              el.innerText = nextVal;
            }
          } else {
            const proto = el.tagName === 'TEXTAREA'
              ? window.HTMLTextAreaElement.prototype
              : window.HTMLInputElement.prototype;
            const desc = Object.getOwnPropertyDescriptor(proto, 'value');
            if (desc && desc.set) {
              desc.set.call(el, nextVal);
            } else {
              el.value = nextVal;
            }
          }
          try {
            el.dispatchEvent(new InputEvent('input', { bubbles: true, data: nextVal, inputType: 'insertText' }));
          } catch (_) {
            el.dispatchEvent(new Event('input', { bubbles: true }));
          }
          el.dispatchEvent(new Event('change', { bubbles: true }));
        }

        async function actClick(spec) {
          const beforeUrl = location.href || '';
          const beforeTitle = document.title || '';
          let el = resolveTargetElement(spec);

          if (!el) {
            const fresh = collectSnapshot({ mode: 'interactive', maxElements: 70 });
            const requestedRef = spec.ref || spec.selector || spec.text || spec.index || '?';
            return {
              ok: false,
              error_code: state.lastRefError || 'STALE_REF',
              text: [
                'ACTION_RESULT:',
                '  tool: browser_click',
                '  target: ' + requestedRef,
                '  ok: false',
                '  error_code: ' + (state.lastRefError || 'STALE_REF'),
                '  detail: "Elemen tidak ditemukan atau DOM sudah berubah. Gunakan ref dari snapshot terbaru di bawah."',
                '',
                fresh.text
              ].join('\n'),
              blocker: fresh.blocker,
              rev: fresh.rev,
              scrollBucket: fresh.scrollBucket
            };
          }

          if (el.disabled || el.getAttribute('aria-disabled') === 'true') {
            return {
              ok: false,
              error_code: 'ELEMENT_DISABLED',
              text: 'ACTION_RESULT:\n  tool: browser_click\n  ok: false\n  error_code: ELEMENT_DISABLED\n  detail: "Elemen target sedang disabled (nonaktif)."',
              blocker: detectBlockers(),
              rev: state.rev,
              scrollBucket: Math.floor((window.scrollY || 0) / 200)
            };
          }

          if (spec.fallback === true) {
            try { el.focus && el.focus({ preventScroll: true }); } catch (_) {}
            el.click();
            const fbSettle = await waitForReadyAndSettle(350, 1500);
            return {
              ok: true,
              urlChanged: (location.href || '') !== beforeUrl,
              domChanged: true,
              blocker: detectBlockers(),
              rev: state.rev,
              scrollBucket: Math.floor((window.scrollY || 0) / 200),
              text: 'ACTION_RESULT:\n  tool: browser_click\n  ok: true\n  strategy: fallback_direct_click\n  verify:\n    settle_ms: ' + fbSettle + '\n    url: ' + (location.href || '')
            };
          }

          el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
          await new Promise(r => requestAnimationFrame(() => setTimeout(r, 45)));

          let hit = checkStrictHitTest(el);
          if (!hit.ok && hit.code === 'OBSCURED_BY') {
            // Coba auto-dismiss banner cookie 1x lalu uji ulang hit-test
            const dismissedCookie = findCookieBannerInfo(true);
            if (dismissedCookie.dismissed) {
              await new Promise(r => setTimeout(r, 220));
              hit = checkStrictHitTest(el);
            }
          }

          const refLabel = state.elToRef.get(el) || normalizeRefToken(spec.ref) || '';
          const targetLabel = (refLabel ? (refLabel + ' ') : '') + '<' + el.tagName.toLowerCase() + '> "' + computeAccessibleName(el) + '"';

          if (!hit.ok && hit.code === 'OBSCURED_BY') {
            // Ronde 29 B6: overlay recovery hanya kontainer
            // dialog/modal (role=dialog/aria-modal) dan tombol tutup
            // non-afirmatif (close/tutup/dismiss/×); ok/accept/setuju
            // DILARANG — itu persetujuan, bukan penutup.
            const attempts = [];
            const dialogRoots = Array.from(document.querySelectorAll(
              'dialog[open], [role="dialog"], [role="alertdialog"], [aria-modal="true"]'
            )).filter(isElementVisible);
            const closeBtns = [];
            for (const root of dialogRoots) {
              for (const b of Array.from(root.querySelectorAll('button, a[role="button"], input[type="button"]'))) {
                if (!isElementVisible(b)) continue;
                const label = normText(
                  b.getAttribute('aria-label') || b.innerText || b.value || '', 30);
                if (/^(ok|okay|accept|accept all|agree|i agree|setuju|terima|terima semua|got it|allow|izinkan)$/i.test(label)) continue;
                if (/^(close|tutup|dismiss|×|x)$/i.test(label)) closeBtns.push(b);
              }
            }
            for (const b of closeBtns.slice(0, 3)) {
              try { b.click(); attempts.push('tutup-overlay'); } catch (_) {}
              await new Promise(r => setTimeout(r, 250));
              hit = checkStrictHitTest(el);
              if (hit.ok) break;
            }
            if (!hit.ok) {
              el.scrollIntoView({ block: 'start', behavior: 'instant' });
              await new Promise(r => setTimeout(r, 200));
              hit = checkStrictHitTest(el);
              attempts.push('scroll-start');
            }
            if (!hit.ok) {
              // Strategi terakhir: klik langsung elemen (melewati overlay visual).
              try {
                el.focus && el.focus({ preventScroll: true });
                el.click();
                const sMs = await waitForReadyAndSettle(420, 2200);
                const snap2 = collectSnapshot({ mode: 'interactive', maxElements: 70 });
                return {
                  ok: true, urlChanged: (location.href || '') !== beforeUrl,
                  domChanged: snap2.domChanged, blocker: snap2.blocker,
                  rev: snap2.rev, scrollBucket: snap2.scrollBucket,
                  text: 'ACTION_RESULT:\n  tool: browser_click\n  target: ' + targetLabel +
                    '\n  ok: true\n  strategy: obscured_recovery_direct_click\n  attempts: [' + attempts.join(', ') + ']' +
                    '\n  verify:\n    url_changed: ' + ((location.href || '') !== beforeUrl) +
                    '\n    dom_changed: ' + snap2.domChanged + '\n    settle_ms: ' + sMs +
                    '\n  diff_since: r' + snap2.prevRev + ' -> r' + snap2.rev + '\n  changes:\n' + snap2.diffText
                };
              } catch (_) {}
            }
          }

          if (!hit.ok) {
            const hintBtns = (hit.obscuringButtons && hit.obscuringButtons.length)
              ? ('\n  obscuring_controls: [' + hit.obscuringButtons.join(', ') + ']\n  hint: "Klik salah satu tombol penutup overlay di atas terlebih dahulu, lalu ulangi."')
              : '\n  hint: "Tutup modal/overlay penghalang atau panggil browser_read_dom."';
            return {
              ok: false,
              error_code: hit.code,
              text: [
                'ACTION_RESULT:',
                '  tool: browser_click',
                '  target: ' + targetLabel,
                '  ok: false',
                '  error_code: ' + hit.code,
                '  verify:',
                '    url_changed: false',
                '    dom_changed: false',
                '  detail: "' + hit.detail.replace(/"/g, "'") + '"' + hintBtns
              ].join('\n'),
              blocker: detectBlockers(),
              rev: state.rev,
              scrollBucket: Math.floor((window.scrollY || 0) / 200)
            };
          }

          highlightElement(el, refLabel || 'CLICK', '#0A84FF');
          dispatchRealisticClick(el, hit.cx, hit.cy);

          const settleMs = await waitForReadyAndSettle(450, 2600);
          const afterUrl = location.href || '';
          const afterTitle = document.title || '';
          const urlChanged = (afterUrl !== beforeUrl);
          const titleChanged = (afterTitle !== beforeTitle);
          const snap = collectSnapshot({ mode: 'interactive', maxElements: 75 });

          const resultHeader = [
            'ACTION_RESULT:',
            '  tool: browser_click',
            '  target: ' + targetLabel,
            '  ok: true',
            '  verify:',
            '    url_changed: ' + urlChanged,
            '    title_changed: ' + titleChanged,
            '    dom_changed: ' + (urlChanged || snap.domChanged),
            '    settle_ms: ' + settleMs,
            '    blockers: ' + snap.blocker
          ];

          if (urlChanged) {
            resultHeader.push('', snap.text);
          } else {
            resultHeader.push(
              '  diff_since: r' + snap.prevRev + ' -> r' + snap.rev,
              '  changes:',
              snap.diffText
            );
          }

          return {
            ok: true,
            urlChanged: urlChanged,
            domChanged: (urlChanged || snap.domChanged),
            blocker: snap.blocker,
            rev: snap.rev,
            scrollBucket: snap.scrollBucket,
            text: resultHeader.join('\n')
          };
        }

        async function actType(spec) {
          const beforeUrl = location.href || '';
          let el = resolveTargetElement(spec);
          if (!el && !spec.ref && !spec.selector && spec.index === undefined) {
            el = Array.from(document.querySelectorAll('input[type="search"], input[type="text"], input:not([type]), textarea'))
              .find(isElementVisible) || null;
          }
          if (!el) {
            const fresh = collectSnapshot({ mode: 'interactive', maxElements: 65 });
            return {
              ok: false,
              error_code: state.lastRefError || 'STALE_REF',
              text: 'ACTION_RESULT:\n  tool: browser_type\n  ok: false\n  error_code: ' + (state.lastRefError || 'STALE_REF') + '\n  detail: "Kolom input tidak ditemukan. Pilih ref textbox/searchbox dari snapshot berikut."\n\n' + fresh.text,
              blocker: fresh.blocker,
              rev: fresh.rev,
              scrollBucket: fresh.scrollBucket
            };
          }

          if (isSensitiveField(el)) {
            return {
              ok: false,
              error_code: 'AUTH_TAKEOVER_REQUIRED',
              blocker: 'AUTH_REQUIRED',
              rev: state.rev,
              scrollBucket: Math.floor((window.scrollY || 0) / 200),
              text: [
                'ACTION_RESULT:',
                '  tool: browser_type',
                '  ok: false',
                '  error_code: AUTH_TAKEOVER_REQUIRED',
                '  detail: "Kolom password/OTP/sensitif terdeteksi. Agent dilarang mengisi kredensial otomatis. Minta user menekan tombol Ambil Alih pada kartu Browser di chat."'
              ].join('\n')
            };
          }

          el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
          await new Promise(r => requestAnimationFrame(() => setTimeout(r, 35)));
          const refLabel = state.elToRef.get(el) || normalizeRefToken(spec.ref) || 'TYPE';
          highlightElement(el, refLabel, '#F97316');
          if (el.focus) el.focus({ preventScroll: true });

          const shouldClear = (spec.clear !== false);
          const rawText = String(spec.text || '');
          const currentVal = el.isContentEditable ? (el.innerText || '') : (el.value || '');
          const expectedVal = (shouldClear ? '' : currentVal) + rawText;
          setNativeValue(el, expectedVal);

          const actualAfter = el.isContentEditable ? String(el.innerText || '').trim() : String(el.value || '');
          const valueVerified = actualAfter === expectedVal || actualAfter.includes(rawText);

          // IDEMPOTENT SUBMIT GUARD: satu upaya kirim, lalu WAJIB cek bubble/stream
          // sebelum retry apa pun. Retry hanya bila tidak ada bubble user baru,
          // tidak ada sinyal streaming/jaringan, dan teks masih utuh di input.
          let submittedVerified = false;
          let submitAttempts = 0;
          if (spec.submit === true) {
            const needle = rawText.slice(0, Math.min(40, rawText.length));
            const bubbleCount = () => {
              const bodyTxt = String(document.body ? document.body.innerText : '');
              return needle ? (bodyTxt.split(needle).length - 1) : 0;
            };
            const streamSignal = () => {
              const ds = (document.documentElement && document.documentElement.dataset) || {};
              if (Number(ds.baysNetActive || 0) > 0 || Number(ds.baysSseActive || 0) > 0) return true;
              if (document.querySelector('[aria-busy="true"],[data-streaming="true"],.streaming,[data-testid*="stop" i]')) return true;
              return Array.from(document.querySelectorAll('button,[role="button"]')).some(b => {
                const l = String(b.getAttribute('aria-label') || b.innerText || '').trim().toLowerCase();
                return isElementVisible(b) && /^(stop|berhenti)/.test(l);
              });
            };
            const inputStillHasText = () => {
              const v = el.isContentEditable ? String(el.innerText || '') : String(el.value || '');
              return needle && v.includes(needle.slice(0, Math.min(20, needle.length)));
            };
            const baselineBubbles = bubbleCount();
            const sentCheck = () => !inputStillHasText() || bubbleCount() > baselineBubbles;
            const pressEnter = () => {
              const keyOpts = { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true };
              el.dispatchEvent(new KeyboardEvent('keydown', keyOpts));
              el.dispatchEvent(new KeyboardEvent('keypress', keyOpts));
              el.dispatchEvent(new KeyboardEvent('keyup', keyOpts));
            };
            // Ronde 32 (temuan 10): ronde32-scoped-send-button.
            // Tombol kirim hanya di form/dialog yang sama, atau
            // ancestor terdekat berisi tepat 1 kandidat; ambigu
            // (>1) = jangan klik apa pun (fallback Enter di input).
            const clickSend = () => {
              const isSend = b => isElementVisible(b) && !b.disabled &&
                /send|kirim|submit/i.test(String(b.getAttribute('aria-label') || b.textContent || b.value || ''));
              const inScope = root => deepQueryAll(root,
                'button, [role="button"], input[type="submit"]', 200).filter(isSend);
              const formScope = el.form
                || el.closest('form, [role="dialog"], [aria-modal="true"], dialog');
              if (formScope) {
                const cands = inScope(formScope);
                if (cands.length === 1) { cands[0].click(); return true; }
                return false;
              }
              let node = el.parentElement;
              for (let depth = 0; node && depth < 8; depth++) {
                if (node === document.body
                    || node.tagName.toLowerCase() === 'main') break;
                const cands = inScope(node);
                if (cands.length === 1) { cands[0].click(); return true; }
                if (cands.length > 1) return false;
                node = node.parentElement;
              }
              return false;
            };
            // Upaya 1: tombol kirim bila ada, selain itu Enter. BUKAN keduanya.
            submitAttempts = 1;
            if (!clickSend()) pressEnter();
            await new Promise(r => setTimeout(r, 900));
            submittedVerified = sentCheck();
            // Cek bubble/stream dulu: bila ada sinyal terkirim, DILARANG retry.
            if (!submittedVerified && !streamSignal() && bubbleCount() <= baselineBubbles && inputStillHasText()) {
              submitAttempts = 2;
              pressEnter();
              await new Promise(r => setTimeout(r, 900));
              submittedVerified = sentCheck();
            }
            if (!submittedVerified && !streamSignal() && bubbleCount() <= baselineBubbles && inputStillHasText() && el.form) {
              submitAttempts = 3;
              try { el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit(); } catch (_) {}
              await new Promise(r => setTimeout(r, 700));
              submittedVerified = sentCheck();
            }
            if (!submittedVerified && (streamSignal() || bubbleCount() > baselineBubbles)) {
              // Sudah terkirim walau input belum kosong: anggap terverifikasi, jangan kirim ulang.
              submittedVerified = true;
            }
          }
          const isFallback = spec.fallback === true;
          const settleMs = await waitForReadyAndSettle(
            isFallback ? 300 : (spec.submit ? 480 : 240),
            isFallback ? 1200 : (spec.submit ? 1200 : 900));
          const afterUrl = location.href || '';
          const urlChanged = (afterUrl !== beforeUrl);
          const snap = (isFallback || spec.submit === true)
            ? { text: '', diffText: '', prevRev: state.rev, rev: state.rev, domChanged: true, blocker: detectBlockers(), scrollBucket: Math.floor((window.scrollY || 0) / 200) }
            : collectSnapshot({ mode: 'interactive', maxElements: 75 });

          const out = [
            'ACTION_RESULT:',
            '  tool: browser_type',
            '  target: ' + refLabel + ' (' + computeAccessibleName(el) + ')',
            '  ok: ' + valueVerified,
            '  verify:',
            '    input_value_verified: ' + valueVerified,
            '    submitted: ' + submittedVerified + '\n    submitted_verified: ' + submittedVerified + '\n    submit_attempts: ' + submitAttempts + '\n    submit_guard: idempotent (retry hanya tanpa bubble/stream)',
            '    url_changed: ' + urlChanged,
            '    dom_changed: ' + (urlChanged || snap.domChanged),
            '    settle_ms: ' + settleMs,
            '    blockers: ' + snap.blocker
          ];

          if ((urlChanged || spec.submit === true) && snap.text) {
            out.push('', snap.text);
          } else {
            out.push('  diff_since: r' + snap.prevRev + ' -> r' + snap.rev, '  changes:', snap.diffText);
          }

          return {
            ok: valueVerified,
            urlChanged: urlChanged,
            domChanged: (urlChanged || snap.domChanged),
            blocker: snap.blocker,
            rev: snap.rev,
            scrollBucket: snap.scrollBucket,
            text: out.join('\n')
          };
        }

        async function actSelect(spec) {
          // Ronde 29 B5: value kosong/whitespace ditolak sebelum mutasi.
          const targetVal = String(spec.value || '').trim();
          if (!targetVal) {
            return {
              ok: false,
              error_code: 'SELECT_VALUE_INVALID',
              blocker: detectBlockers(),
              rev: state.rev,
              scrollBucket: Math.floor((window.scrollY || 0) / 200),
              text: 'ACTION_RESULT:\n  tool: browser_select\n  ok: false\n  error_code: SELECT_VALUE_INVALID\n  detail: "Value dropdown kosong/whitespace ditolak."'
            };
          }
          const el = resolveTargetElement(spec);
          if (el && isSensitiveField(el)) {
            return {
              ok: false,
              error_code: 'AUTH_TAKEOVER_REQUIRED',
              blocker: 'AUTH_REQUIRED',
              rev: state.rev,
              scrollBucket: Math.floor((window.scrollY || 0) / 200),
              text: 'ACTION_RESULT:\n  tool: browser_select\n  ok: false\n  error_code: AUTH_TAKEOVER_REQUIRED\n  detail: "Field sensitif terdeteksi. Minta user Ambil Alih."'
            };
          }
          if (!el) {
            const fresh = collectSnapshot({ mode: 'interactive', maxElements: 65 });
            return {
              ok: false,
              error_code: state.lastRefError || 'STALE_REF',
              text: 'ACTION_RESULT:\n  tool: browser_select\n  ok: false\n  error_code: ' + (state.lastRefError || 'STALE_REF') + '\n  detail: "Elemen dropdown tidak ditemukan."\n\n' + fresh.text,
              blocker: fresh.blocker,
              rev: fresh.rev,
              scrollBucket: fresh.scrollBucket
            };
          }

          el.scrollIntoView({ block: 'center', behavior: 'instant' });
          const refLabel = state.elToRef.get(el) || normalizeRefToken(spec.ref) || 'SELECT';
          highlightElement(el, refLabel, '#10B981');

          let chosenLabel = '';
          let matched = false;
          if (el.tagName.toLowerCase() === 'select') {
            const opts = Array.from(el.options || []);
            const needle = targetVal.toLowerCase();
            const hit = opts.find(o => String(o.value).toLowerCase() === needle || normText(o.text, 100).toLowerCase() === needle)
                     || opts.find(o => normText(o.text, 100).toLowerCase().includes(needle) || String(o.value).toLowerCase().includes(needle));
            if (hit) {
              el.value = hit.value;
              hit.selected = true;
              el.dispatchEvent(new Event('input', { bubbles: true }));
              el.dispatchEvent(new Event('change', { bubbles: true }));
              chosenLabel = normText(hit.text, 80) + ' (value=' + hit.value + ')';
              matched = (el.value === hit.value);
            } else {
              const avail = opts.slice(0, 12).map(o => '"' + normText(o.text, 40) + '" (' + o.value + ')').join(', ');
              return {
                ok: false,
                error_code: 'OPTION_NOT_FOUND',
                blocker: detectBlockers(),
                rev: state.rev,
                scrollBucket: Math.floor((window.scrollY || 0) / 200),
                text: 'ACTION_RESULT:\n  tool: browser_select\n  ok: false\n  error_code: OPTION_NOT_FOUND\n  available_options: [' + avail + ']'
              };
            }
          } else {
            // Combobox ARIA custom: klik pembuka lalu cari option yang cocok
            el.click();
            await new Promise(r => setTimeout(r, 180));
            const needle = targetVal.toLowerCase();
            const ariaOpts = Array.from(document.querySelectorAll('[role="option"], [role="menuitem"], li[data-value]')).filter(isElementVisible);
            const hit = ariaOpts.find(o => normText(o.innerText, 80).toLowerCase() === needle)
                     || ariaOpts.find(o => normText(o.innerText, 80).toLowerCase().includes(needle));
            if (hit) {
              hit.click();
              chosenLabel = normText(hit.innerText, 80);
              matched = true;
            }
          }

          const settleMs = await waitForReadyAndSettle(350, 1800);
          const snap = collectSnapshot({ mode: 'interactive', maxElements: 70 });
          return {
            ok: matched,
            blocker: snap.blocker,
            rev: snap.rev,
            scrollBucket: snap.scrollBucket,
            text: [
              'ACTION_RESULT:',
              '  tool: browser_select',
              '  target: ' + refLabel,
              '  selected: ' + (chosenLabel || targetVal),
              '  ok: ' + matched,
              '  verify:',
              '    value_verified: ' + matched,
              '    dom_changed: ' + snap.domChanged,
              '    settle_ms: ' + settleMs,
              '  diff_since: r' + snap.prevRev + ' -> r' + snap.rev,
              '  changes:',
              snap.diffText
            ].join('\n')
          };
        }

        async function actFillForm(spec) {
          const fields = Array.isArray(spec.fields) ? spec.fields : [];
          if (fields.length === 0) {
            return {
              ok: false,
              error_code: 'EMPTY_FIELDS',
              blocker: detectBlockers(),
              rev: state.rev,
              scrollBucket: 0,
              text: 'ACTION_RESULT:\n  tool: browser_fill_form\n  ok: false\n  detail: "Parameter fields wajib berisi array [{ref, value}]."'
            };
          }

          // Ronde 29 B6 FASE 1: validasi SEMUA field (ada, tidak
          // sensitif, bisa diisi) + target submit, dengan 0 mutasi.
          // Satu gagal/sensitif = batal semua.
          const planned = [];
          const problems = [];
          let sensitiveRef = '';
          for (const f of fields) {
            const fRef = f.ref || f.selector || '?';
            const el = resolveTargetElement({ ref: f.ref, selector: f.selector, text: f.label });
            if (!el || !el.isConnected) {
              problems.push('  - ' + fRef + ': GAGAL (' + (state.lastRefError || 'STALE_REF') + ' / tidak ditemukan)');
              continue;
            }
            if (isSensitiveField(el)) {
              sensitiveRef = String(fRef);
              problems.push('  - ' + fRef + ': SENSITIF');
              continue;
            }
            const tag = el.tagName.toLowerCase();
            const inputType = String(el.type || '').toLowerCase();
            const valStr = String(f.value !== undefined ? f.value : '');
            const fillable = tag === 'select' || tag === 'textarea'
              || el.isContentEditable
              || (tag === 'input' && ['hidden', 'submit', 'button', 'reset', 'file', 'image'].indexOf(inputType) < 0);
            if (!fillable || el.disabled || el.getAttribute('aria-disabled') === 'true'
                || (el.readOnly && inputType !== 'checkbox' && inputType !== 'radio' && tag !== 'select')) {
              problems.push('  - ' + fRef + ': TIDAK_BISA_DIISI');
              continue;
            }
            if (tag === 'select') {
              if (!valStr.trim()) {
                problems.push('  - ' + fRef + ': SELECT_VALUE_INVALID');
                continue;
              }
              const opts = Array.from(el.options || []);
              const hit = opts.find(o => o.value.toLowerCase() === valStr.toLowerCase()
                || normText(o.text, 80).toLowerCase() === valStr.toLowerCase());
              if (!hit) {
                problems.push('  - ' + fRef + ': GAGAL (opsi "' + valStr + '" tidak ada)');
                continue;
              }
              planned.push({ el: el, fRef: fRef, tag: tag, inputType: inputType, valStr: valStr, option: hit });
            } else {
              planned.push({ el: el, fRef: fRef, tag: tag, inputType: inputType, valStr: valStr, rawValue: f.value });
            }
          }

          // Target submit divalidasi di fase 1 juga: hanya tombol di
          // form/landmark yang sama dengan input + unik.
          let submitEl = null;
          let submitAmbiguous = false;
          if (spec.submitRef) {
            submitEl = resolveTargetElement({ ref: spec.submitRef, selector: spec.submitRef });
            const containers = planned.map(function(pl) {
              return pl.el.form || pl.el.closest('form, [role="dialog"], [aria-modal="true"], main, section');
            });
            const sameContainer = containers.length > 0
              && containers.every(c => c && c === containers[0]);
            const submitTag = submitEl ? submitEl.tagName.toLowerCase() : '';
            const submitType = submitEl ? String(submitEl.type || '').toLowerCase() : '';
            const submitLike = !!submitEl && (submitTag === 'button'
              || (submitTag === 'input' && (submitType === 'submit' || submitType === 'button'))
              || submitEl.getAttribute('role') === 'button');
            let unique = false;
            if (submitLike && sameContainer && containers[0].contains(submitEl)) {
              const wanted = computeAccessibleName(submitEl).toLowerCase();
              const peers = Array.from(containers[0].querySelectorAll(
                'button, input[type="submit"], input[type="button"], [role="button"]'
              )).filter(b => isElementVisible(b)
                && computeAccessibleName(b).toLowerCase() === wanted);
              unique = peers.length === 1 && peers[0] === submitEl;
            }
            if (!unique) submitAmbiguous = true;
          }

          if (sensitiveRef) {
            return {
              ok: false,
              error_code: 'FILL_FORM_SENSITIVE_ABORTED',
              blocker: 'AUTH_REQUIRED',
              rev: state.rev,
              scrollBucket: Math.floor((window.scrollY || 0) / 200),
              text: 'ACTION_RESULT:\n  tool: browser_fill_form\n  ok: false\n  error_code: FILL_FORM_SENSITIVE_ABORTED\n  mutated: false\n  detail: "Field sensitif terdeteksi pada ' + sensitiveRef + '; seluruh form dibatalkan tanpa mutasi. Minta user Ambil Alih."\n  fields_verified:\n' + problems.join('\n')
            };
          }
          if (problems.length) {
            return {
              ok: false,
              error_code: 'FILL_FORM_VALIDATION_ABORTED',
              blocker: detectBlockers(),
              rev: state.rev,
              scrollBucket: Math.floor((window.scrollY || 0) / 200),
              text: 'ACTION_RESULT:\n  tool: browser_fill_form\n  ok: false\n  error_code: FILL_FORM_VALIDATION_ABORTED\n  mutated: false\n  detail: "Validasi fase 1 gagal; seluruh form dibatalkan tanpa mutasi."\n  fields_verified:\n' + problems.join('\n')
            };
          }
          if (submitAmbiguous) {
            return {
              ok: false,
              error_code: 'SUBMIT_TARGET_AMBIGUOUS',
              blocker: detectBlockers(),
              rev: state.rev,
              scrollBucket: Math.floor((window.scrollY || 0) / 200),
              text: 'ACTION_RESULT:\n  tool: browser_fill_form\n  ok: false\n  error_code: SUBMIT_TARGET_AMBIGUOUS\n  mutated: false\n  detail: "Tombol submit wajib unik di form/landmark yang sama dengan input; form dibatalkan tanpa mutasi."'
            };
          }

          // FASE 2: semua valid, baru mutasi.
          findCookieBannerInfo(true);
          const reports = [];
          let allOk = true;
          for (const pl of planned) {
            const el = pl.el;
            if (!el.isConnected || isSensitiveField(el)) {
              allOk = false;
              reports.push('  - ' + pl.fRef + ': GAGAL (berubah saat eksekusi)');
              continue;
            }
            el.scrollIntoView({ block: 'center', behavior: 'instant' });
            highlightElement(el, String(pl.fRef), '#10B981');
            if (pl.tag === 'select') {
              el.value = pl.option.value;
              pl.option.selected = true;
              el.dispatchEvent(new Event('input', { bubbles: true }));
              el.dispatchEvent(new Event('change', { bubbles: true }));
              const verified = (el.value === pl.option.value);
              if (!verified) allOk = false;
              reports.push('  - ' + pl.fRef + ' (select): ' + (verified ? 'OK' : 'GAGAL') + ' -> "' + normText(pl.option.text, 50) + '"');
            } else if (pl.inputType === 'checkbox' || pl.inputType === 'radio') {
              const wantChecked = (pl.rawValue === true || pl.valStr.toLowerCase() === 'true' || pl.valStr === '1' || pl.valStr.toLowerCase() === 'yes' || pl.valStr.toLowerCase() === 'checked');
              if (Boolean(el.checked) !== wantChecked) {
                el.click();
              }
              const verified = (Boolean(el.checked) === wantChecked);
              if (!verified) allOk = false;
              reports.push('  - ' + pl.fRef + ' (' + pl.inputType + '): ' + (verified ? 'OK' : 'GAGAL') + ' (checked=' + Boolean(el.checked) + ')');
            } else {
              if (el.focus) el.focus({ preventScroll: true });
              setNativeValue(el, pl.valStr);
              const verified = el.isContentEditable
                ? (String(el.innerText || '').trim() === pl.valStr.trim())
                : (String(el.value || '') === pl.valStr);
              if (!verified) allOk = false;
              reports.push('  - ' + pl.fRef + ' (textbox): ' + (verified ? 'OK' : 'PARSIAL') + ' (verified=' + verified + ')');
            }
          }

          let submitted = false;
          const beforeUrl = location.href || '';
          if (submitEl && allOk && submitEl.isConnected) {
            submitEl.scrollIntoView({ block: 'center', behavior: 'instant' });
            submitEl.click();
            submitted = true;
          }

          const settleMs = await waitForReadyAndSettle(submitted ? 480 : 260, submitted ? 2800 : 1200);
          const urlChanged = ((location.href || '') !== beforeUrl);
          const snap = collectSnapshot({ mode: 'interactive', maxElements: 75 });

          const lines = [
            'ACTION_RESULT:',
            '  tool: browser_fill_form',
            '  ok: ' + allOk,
            '  fields_verified:',
            reports.join('\n'),
            '  verify:',
            '    all_fields_ok: ' + allOk,
            '    submitted: ' + submitted,
            '    url_changed: ' + urlChanged,
            '    dom_changed: ' + (urlChanged || snap.domChanged),
            '    settle_ms: ' + settleMs
          ];
          if (urlChanged || submitted) {
            lines.push('', snap.text);
          } else {
            lines.push('  diff_since: r' + snap.prevRev + ' -> r' + snap.rev, '  changes:', snap.diffText);
          }

          return {
            ok: allOk,
            blocker: snap.blocker,
            rev: snap.rev,
            scrollBucket: snap.scrollBucket,
            text: lines.join('\n')
          };
        }


        function actFind(spec) {
          const rawQ = String(spec.query || '').trim();
          const roleFilter = String(spec.role || '').toLowerCase().trim();
          const maxRes = Math.min(Math.max(Number(spec.maxResults || 12), 1), 25);
          if (!rawQ) {
            return { ok: false, rev: state.rev, text: 'Parameter query wajib diisi.' };
          }
          const qLower = rawQ.toLowerCase();
          const allCandidates = Array.from(document.querySelectorAll(
            'a[href], button, input:not([type="hidden"]), textarea, select, summary, [role="button"], [role="link"], [role="tab"], [role="option"], h1, h2, h3, label'
          )).filter(isElementVisible);

          const hits = [];
          for (const el of allCandidates) {
            if (hits.length >= maxRes) break;
            const role = inferRole(el);
            if (roleFilter && role !== roleFilter) continue;
            const name = computeAccessibleName(el);
            const href = (el.tagName.toLowerCase() === 'a' && el.href) ? el.href : '';
            const contextText = normText((el.closest('tr, li, article, div, form') || el).innerText || '', 110);
            if (name.toLowerCase().includes(qLower) || href.toLowerCase().includes(qLower) || contextText.toLowerCase().includes(qLower)) {
              const r = el.getBoundingClientRect();
              const inVP = isInViewport(r);
              const ctx = refContextOf(el);
              const meta = {
                tag: el.tagName.toLowerCase(),
                role: role,
                name: name,
                href: href,
                value: '',
                checked: false,
                disabled: !!el.disabled,
                sensitive: isSensitiveField(el),
                inViewport: inVP,
                landmark: ctx.landmark,
                formID: ctx.formID,
                rowContext: ctx.rowContext
              };
              const ref = getOrAssignRef(el, meta);
              const prevMeta = state.refMeta.get(ref);
              if (prevMeta && typeof prevMeta.idx === 'number') {
                meta.idx = prevMeta.idx;
              }
              state.refMeta.set(ref, meta);
              stampRef(el, ref);
              if (typeof meta.idx === 'number') {
                el.setAttribute('data-bays-idx', String(meta.idx));
              }
              hits.push('  ' + ref + ' ' + role + ' "' + (name || contextText) + '"' + (href ? (' -> ' + normText(href, 90)) : '') + (inVP ? '' : ' [offscreen]'));
            }
          }

          return {
            ok: true,
            rev: state.rev,
            blocker: detectBlockers(),
            scrollBucket: Math.floor((window.scrollY || 0) / 200),
            text: [
              'FIND_RESULTS (query="' + rawQ + '", matches=' + hits.length + '):',
              hits.length ? hits.join('\n') : '  (tidak ada elemen cocok dengan "' + rawQ + '")'
            ].join('\n')
          };
        }

        async function actScroll(spec) {
          const dir = String(spec.direction || 'down').toLowerCase();
          const vh = window.innerHeight || 780;
          const amount = Number(spec.amount) > 0 ? Number(spec.amount) : Math.round(vh * 0.80);
          const container = spec.ref ? resolveTargetElement({ ref: spec.ref, selector: spec.ref }) : null;

          const beforeY = container ? container.scrollTop : (window.scrollY || 0);
          if (container) {
            if (dir === 'top') container.scrollTo({ top: 0, behavior: 'instant' });
            else if (dir === 'bottom') container.scrollTo({ top: container.scrollHeight, behavior: 'instant' });
            else if (dir === 'up') container.scrollBy({ top: -Math.abs(amount), behavior: 'instant' });
            else container.scrollBy({ top: Math.abs(amount), behavior: 'instant' });
          } else {
            if (dir === 'top') window.scrollTo({ top: 0, behavior: 'instant' });
            else if (dir === 'bottom') window.scrollTo({ top: document.documentElement.scrollHeight, behavior: 'instant' });
            else if (dir === 'up') window.scrollBy({ top: -Math.abs(amount), behavior: 'instant' });
            else window.scrollBy({ top: Math.abs(amount), behavior: 'instant' });
          }

          await waitForReadyAndSettle(200, 900);
          const afterY = container ? Math.round(container.scrollTop) : Math.round(window.scrollY || 0);
          const scrollChanged = Math.abs(afterY - beforeY) >= 4;
          const snap = collectSnapshot({ mode: 'interactive', maxElements: 65 });

          return {
            ok: true,
            scrollChanged: scrollChanged,
            blocker: snap.blocker,
            rev: snap.rev,
            scrollBucket: snap.scrollBucket,
            text: [
              'ACTION_RESULT:',
              '  tool: browser_scroll',
              '  direction: ' + dir,
              '  verify:',
              '    scroll_changed: ' + scrollChanged,
              '    scroll_y: ' + Math.round(beforeY) + ' -> ' + afterY,
              '    at_bottom: ' + snap.atBottom,
              '',
              snap.text
            ].join('\n')
          };
        }

        return {
          waitForReadyAndSettle: waitForReadyAndSettle,
          collectSnapshot: collectSnapshot,
          actClick: actClick,
          actType: actType,
          actSelect: actSelect,
          actFillForm: actFillForm,
          actFind: actFind,
          actScroll: actScroll,
          detectBlockers: detectBlockers
        };
      })();
    }
    """#

    /// Ronde 26: escape atribut pagar + netralkan penutup </untrusted_
    /// di body (ZWSP) agar satu blok pagar selalu utuh.
    static func escapeUntrustedAttr(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func neutralizeUntrustedBody(_ raw: String) -> String {
        raw.replacingOccurrences(of: "</untrusted_",
                                 with: "</\u{200B}untrusted_",
                                 options: .caseInsensitive)
    }

    /// Bungkus output halaman web eksternal dengan pagar anti-prompt-injection yang konsisten.
    @MainActor static func wrapUntrustedPageOutput(tab: BrowserTabController, tabPositionLabel: String, body: String, maxChars: Int = 9000) -> String {
        let clipped = neutralizeUntrustedBody(String(body.prefix(maxChars)))
        return """
        <untrusted_page_content tab="\(escapeUntrustedAttr(tabPositionLabel))" url="\(escapeUntrustedAttr(tab.urlString))" title="\(escapeUntrustedAttr(tab.title))">
        \(clipped)
        </untrusted_page_content>
        """
    }

    /// Ronde 27: catatan kiriman browser_chat_turn terakhir per tab
    /// untuk dedupe 90 detik retry internal panggilan yang sama.
    struct ChatTurnSendRecord {
        var promptHash: String
        var timestamp: Date
        var canonicalURL: String
        var userCountBefore: Int
        var turnCountBefore: Int
        var completed: Bool
        var inFlight: Bool
    }

    private static var lastChatTurnByTab: [UUID: ChatTurnSendRecord] = [:]
    private static let chatTurnLock = NSLock()

    static func lastChatTurn(tabID: UUID) -> ChatTurnSendRecord? {
        chatTurnLock.lock(); defer { chatTurnLock.unlock() }
        return lastChatTurnByTab[tabID]
    }

    static func recordChatTurn(tabID: UUID, record: ChatTurnSendRecord) {
        chatTurnLock.lock(); defer { chatTurnLock.unlock() }
        lastChatTurnByTab[tabID] = record
    }

    /// RONDE60_TAB_STATE_PURGE: catatan dedupe tab mati dibuang.
    static func forgetChatTurn60(tabID: UUID) {
        chatTurnLock.lock(); defer { chatTurnLock.unlock() }
        lastChatTurnByTab.removeValue(forKey: tabID)
    }

    static func markChatTurnCompleted(tabID: UUID) {
        chatTurnLock.lock(); defer { chatTurnLock.unlock() }
        lastChatTurnByTab[tabID]?.completed = true
        lastChatTurnByTab[tabID]?.inFlight = false
    }

    /// Panggilan berakhir tanpa balasan terverifikasi: catatan tetap
    /// pending untuk dedupe 90 detik, tetapi tidak lagi in-flight.
    static func markChatTurnFinished(tabID: UUID) {
        chatTurnLock.lock(); defer { chatTurnLock.unlock() }
        lastChatTurnByTab[tabID]?.inFlight = false
    }

    /// Hash prompt FNV-1a stabil (prompt mentah tidak disimpan).
    static func chatPromptHash(_ text: String) -> String {
        var hash: UInt64 = 1469598103934665603
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return String(hash, radix: 16)
    }

    /// URL kanonik tanpa fragment untuk kunci dedupe per tab.
    static func canonicalChatURL(_ raw: String) -> String {
        guard var comps = URLComponents(string: raw) else {
            return raw.split(separator: "#", maxSplits: 1).first.map(String.init) ?? raw
        }
        comps.fragment = nil
        return comps.string ?? raw
    }

    static func parseEnvelopeJSON(_ rawJSON: String) -> [String: Any] {
        guard let d = rawJSON.data(using: .utf8),
              let dict = try? CappedJSON.parseObject(with: d) as? [String: Any] else {
            return ["ok": false, "text": rawJSON]
        }
        return dict
    }

    /// RONDE109_KLIK_NAVIGASI_VERDICT: hasil aksi yang memicu loading
    /// dinilai dari envelope + keadaan sesudah wait, bukan dari
    /// isLoading semata. "failed" = envelope terstruktur membuktikan
    /// aksi tidak terjadi (STALE_REF/ELEMENT_DISABLED/OBSCURED_BY
    /// dll) walau tab loading karena sebab lain. "ok" hanya bila
    /// envelope ok DAN navigasi benar-benar selesai bersih.
    /// Sisanya "unknown" (termasuk JS_ERROR: konteks JS bisa hancur
    /// karena navigasi sah, jadi bukan gagal mutlak dan bukan
    /// sukses) — pemanggil wajib melarang pengulangan aksi.
    /// urlChanged selalu dihitung dari URL sebelum/sesudah.
    static func navigationVerdict109(envOK: Bool, errorCode: String,
                                     beforeURL: String, afterURL: String,
                                     stillLoading: Bool, navError: Bool,
                                     snapshotError: Bool)
        -> (outcome: String, urlChanged: Bool) {
        let urlChanged = afterURL != beforeURL
        if !envOK, !errorCode.isEmpty, errorCode != "JS_ERROR" {
            return ("failed", urlChanged)
        }
        let settled = !stillLoading && !navError && !snapshotError
            && !afterURL.isEmpty && afterURL != "about:blank"
        if envOK, settled { return ("ok", urlChanged) }
        return ("unknown", urlChanged)
    }
}

// MARK: - Ekstensi BrowserSessionStore: Eksekutor Tool Browser v2 Berbasis Ref

extension BrowserSessionStore {
    func tabPositionLabel(for tab: BrowserTabController) -> String {
        let idx = (tabs.firstIndex(where: { $0.id == tab.id }) ?? 0) + 1
        return "t\(idx) (\(idx)/\(max(tabs.count, 1)), id=\(tab.id.uuidString.prefix(8)))"
    }

    func updateTabTelemetryAndBlocker(from envelope: [String: Any], on tab: BrowserTabController) {
        if let rev = (envelope["rev"] as? NSNumber)?.intValue, rev > 0 {
            domRevisionByTab[tab.id] = rev
        }
        if let sb = (envelope["scrollBucket"] as? NSNumber)?.intValue {
            scrollBucketByTab[tab.id] = sb
        }
        let blocker = (envelope["blocker"] as? String ?? "none")
        let errCode = (envelope["error_code"] as? String ?? "")
        if blocker == "AUTH_REQUIRED" || blocker == "AUTH_WALL" || errCode == "AUTH_TAKEOVER_REQUIRED" {
            // Auto-pause: agent berhenti, kendali pindah ke user (Ambil Alih).
            if controlMode != .userTakeover {
                requestTakeoverForBlocker(reason: "Butuh Anda: Login / Password")
            }
        } else if blocker == "CAPTCHA_OR_BOT_WALL" {
            if controlMode != .userTakeover {
                requestTakeoverForBlocker(reason: "Butuh Anda: Verifikasi CAPTCHA / Bot Wall")
            }
        } else if blocker == "none" && errCode != "AUTH_TAKEOVER_REQUIRED" {
            if controlMode != .userTakeover {
                blockerNotice = nil
                needsUserTakeoverPrompt = false
            }
        }
    }

    func captureStructuredDOMSnapshot(
        on tab: BrowserTabController,
        mode: String = "interactive",
        scopeRef: String = "",
        maxChars: Int = 8500
    ) async -> (text: String, isError: Bool) {
        let js = """
        \(BrowserDOMEngine.bootstrapLibraryJS)
        return JSON.stringify(window.__baysDOM.collectSnapshot({
          mode: mode,
          scopeRef: scopeRef,
          maxChars: maxChars,
          maxElements: 82,
          autoDismissCookies: true
        }));
        """
        let raw = await tab.callAgentDOMAsyncJS(
            body: js,
            arguments: [
                "mode": mode,
                "scopeRef": scopeRef,
                "maxChars": maxChars
            ],
            timeoutSeconds: 10
        )
        let env = BrowserDOMEngine.parseEnvelopeJSON(raw)
        updateTabTelemetryAndBlocker(from: env, on: tab)
        let ok = (env["ok"] as? Bool) ?? true
        let content = (env["text"] as? String) ?? raw
        let wrapped = BrowserDOMEngine.wrapUntrustedPageOutput(
            tab: tab,
            tabPositionLabel: tabPositionLabel(for: tab),
            body: content,
            maxChars: maxChars + 1200
        )
        return (wrapped, !ok)
    }

    func executeRefBrowserAction(name: String, args: [String: Any]) async -> (String, Bool) {
        // RONDE54_TAB_ID_STRICT: tab_id salah/ambigu ditolak, tidak
        // memutasi tab lain.
        let (resolvedTab54, tabErr54) = resolveTargetTab(args["tab_id"] as? String)
        guard let tab = resolvedTab54 else {
            return ("ACTION_RESULT:\n  tool: \(name)\n  ok: false\n  submitted: false\n  error_code: TAB_ID_INVALID_RONDE54\n  detail: \(tabErr54 ?? "tab_id tidak valid")", true)
        }
        _ = tab.webView

        // Ronde8 B3: gate blocker universal untuk tool langsung yang
        // memutasi halaman — auth/CAPTCHA wall menolak click/type/fill_form,
        // bukan hanya makro chat_turn. Ronde 29 B5: browser_select
        // masuk gate yang sama.
        if ["browser_click", "browser_type", "browser_fill_form", "browser_select"].contains(name) {
            let gateJS = "\(BrowserDOMEngine.bootstrapLibraryJS)\nreturn JSON.stringify({blocker: window.__baysDOM.detectBlockers()});"
            let gateRaw = await tab.callAgentDOMAsyncJS(body: gateJS, timeoutSeconds: 6)
            // Ronde 30 A1: gate fail-closed; blocker tak terbaca =
            // BLOCKED_UNKNOWN, bukan izin mutasi.
            let gateBlocker = BrowserDOMEngine.normalizedBlocker(
                BrowserDOMEngine.parseEnvelopeJSON(gateRaw)["blocker"])
            if gateBlocker != "none" {
                requestTakeoverForBlocker(reason: gateBlocker == "CAPTCHA_OR_BOT_WALL"
                    ? "Butuh Anda: Verifikasi CAPTCHA / Bot Wall"
                    : gateBlocker == "BLOCKED_UNKNOWN"
                        ? "Butuh Anda: Verifikasi halaman (status blocker tidak terbaca)"
                        : "Butuh Anda: Login / Password")
                recordAgentLog(tool: name, summary: "Ditolak gate blocker \(gateBlocker) sebelum mutasi DOM", succeeded: false)
                let gateCode = gateBlocker == "BLOCKED_UNKNOWN"
                    ? "BLOCKED_UNKNOWN" : "BLOCKED_AUTH_OR_CAPTCHA"
                return ("ACTION_RESULT:\n  tool: \(name)\n  ok: false\n  submitted: false\n  error_code: \(gateCode)\n  blocker: \(gateBlocker)\n  retry_policy: takeover_only", true)
            }
            if controlMode == .userTakeover {
                return ("AGENT_CONTROL_REVOKED: user mengambil alih saat gate blocker berjalan; aksi dibatalkan. submitted: false", true)
            }
        }

        switch name {
        case "browser_navigate":
            var rawURL = (args["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawURL.isEmpty else {
                return ("Parameter 'url' wajib diisi.", true)
            }
            if let parsed = Self.resolveInputURL(rawURL),
               let host = parsed.host,
               blockPrivateHosts && LocalTools.isPrivateHost(host) {
                recordAgentLog(tool: name, summary: "Ditolak host lokal \(host)", succeeded: false)
                return ("Host lokal/privat (\(host)) diblokir oleh pengaturan keamanan browser.", true)
            }
            // RONDE94_USERINFO_GATE: label aksi, pesan error, tab,
            // dan transkrip tool hanya melihat URL host asli bersih.
            if let parsed94 = Self.resolveInputURL(rawURL),
               let stripped94 = Self.strippedUserinfo94(parsed94) {
                rawURL = stripped94.absoluteString
            }
            let openNew = (args["new_tab"] as? Bool) ?? false
            let waitMs = BrowserDOMEngine.clampedToolInt((args["wait_ms"] as? NSNumber)?.doubleValue, default: 8500, min: 0, max: 120_000)
            if (args["show_browser"] as? Bool) == true {
                onRequestPresentBrowser?()
            }

            currentAgentActionLabel = "Membuka \(rawURL)…"
            let targetTab = openNew ? openNewTab(urlString: rawURL, isPrivate: false, makeActive: true) : tab
            if !openNew {
                targetTab.load(rawURL)
            } else {
                _ = targetTab.webView
            }
            await targetTab.waitForPageReadyAndSettled(navigationTimeoutMs: waitMs, settleQuietMs: 450)
            if targetTab.errorMessage != nil || targetTab.urlString == "about:blank" {
                targetTab.load(rawURL)
                await targetTab.waitForPageReadyAndSettled(navigationTimeoutMs: waitMs, settleQuietMs: 450)
            }
            _ = await targetTab.captureSnapshot(width: 320)

            let (snapText, snapErr) = await captureStructuredDOMSnapshot(on: targetTab, mode: "interactive", maxChars: 7500)
            let navFailed = (targetTab.errorMessage != nil) || snapErr
            recordAgentLog(tool: name, summary: "Buka \(targetTab.urlString)", succeeded: !navFailed)
            if let navErr = targetTab.errorMessage {
                return ("Navigasi gagal ke \(rawURL): \(navErr)\n\n\(snapText)", true)
            }
            return (snapText, false)

        case "browser_read_dom", "browser_snapshot":
            let mode = (args["mode"] as? String ?? "interactive").lowercased()
            let scopeRef = (args["scope_ref"] as? String) ?? (args["selector"] as? String) ?? ""
            let maxChars = BrowserDOMEngine.clampedToolInt((args["max_chars"] as? NSNumber)?.doubleValue, default: 12000, min: 600, max: 16_000)
            currentAgentActionLabel = "Membaca snapshot halaman (\(mode))…"
            await tab.waitForPageReadyAndSettled(navigationTimeoutMs: 4000, settleQuietMs: 220)
            let (out, isErr) = await captureStructuredDOMSnapshot(on: tab, mode: mode, scopeRef: scopeRef, maxChars: maxChars)
            recordAgentLog(tool: name, summary: "Snapshot (\(mode)) r\(domRevisionByTab[tab.id] ?? 1) di \(tab.title)", succeeded: !isErr)
            return (out, isErr)

        case "browser_wait":
            let wantText = (args["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let absentText = (args["absent_text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let wantSelector = (args["selector"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let timeoutSec = min(max((args["timeout_seconds"] as? NSNumber)?.doubleValue ?? 60, 1), 120)
            let stableMs = min(max((args["stable_ms"] as? NSNumber)?.doubleValue ?? 2500, 500), 15000)
            currentAgentActionLabel = "Menunggu halaman selesai…"
            let probeJS = """
            const bodyText = (document.body ? document.body.innerText : '') || '';
            const lower = bodyText.toLowerCase();
            const ds = (document.documentElement && document.documentElement.dataset) || {};
            const netActive = Number(ds.baysNetActive || 0);
            const sseActive = Number(ds.baysSseActive || 0);
            const netLastActivity = Number(ds.baysNetLastActivity || 0);
            const stopLabels = ['stop generating','stop response','berhenti membuat','berhenti menghasilkan','stop'];
            let stopSignal = false;
            document.querySelectorAll('button,[role="button"]').forEach(el => {
              const label = ((el.getAttribute('aria-label') || '') + ' ' + (el.innerText || '')).trim().toLowerCase();
              if (stopLabels.some(s => label === s || label.startsWith(s + ' '))) stopSignal = true;
              if (/stop|berhenti/.test(label) && el.offsetParent !== null) stopSignal = true;
            });
            const busySignal = !!document.querySelector('[aria-busy="true"],[data-streaming="true"],.streaming,[data-testid*="stop" i]');
            const typingSignal = !!document.querySelector('[class*="typing" i],[class*="thinking" i],[class*="loading-dots" i]');
            const msgEls = document.querySelectorAll('model-response,[data-message-author-role="assistant"],.model-response-text,message-content');
            const lastMsgLen = msgEls.length ? String(msgEls[msgEls.length-1].innerText || '').length : 0;
            let selectorFound = false;
            if (wantSelector) { try { selectorFound = !!document.querySelector(wantSelector); } catch (e) {} }
            // Blocker multi-sinyal: elemen besar di viewport + sinyal pendukung.
            // Form tersembunyi / invisible captcha = false positive, ditolak.
            let blocker = 'none';
            const inVP = r => r.bottom > 0 && r.right > 0 && r.top < window.innerHeight && r.left < window.innerWidth;
            const visBig = (el, w, h) => { const r = el.getBoundingClientRect(); const s = getComputedStyle(el);
              return r.width >= w && r.height >= h && inVP(r) && s.display !== 'none' && s.visibility !== 'hidden' && parseFloat(s.opacity || '1') > 0.02; };
            const capVisible = Array.from(document.querySelectorAll('iframe[src*="challenges.cloudflare.com"], iframe[src*="recaptcha"], iframe[src*="hcaptcha.com"], .cf-turnstile, .g-recaptcha, .h-captcha'))
              .some(el => visBig(el, 50, 50));
            const challengeText = /(verify you are human|checking your browser|security check|are you a robot|saya bukan robot)/.test(lower.slice(0, 2400));
            if (capVisible && challengeText) blocker = 'CAPTCHA_OR_BOT_WALL';
            const pwVisible = Array.from(document.querySelectorAll('input[type="password"]'))
              .some(el => visBig(el, 80, 20));
            const authHost = /(^|\\.)(accounts\\.google\\.com|login\\.microsoftonline\\.com|appleid\\.apple\\.com|auth0\\.com|okta\\.com)$/.test(location.hostname.toLowerCase());
            if (blocker === 'none' && (authHost || (pwVisible && /(login|signin|sign-in|auth|sso)/.test(location.href.toLowerCase())))) blocker = authHost || pwVisible ? 'AUTH_WALL' : 'AUTH_REQUIRED';
            return JSON.stringify({
              len: bodyText.length,
              hash: bodyText.slice(-4000),
              streaming: stopSignal || busySignal || netActive > 0 || sseActive > 0,
              stopSignal: stopSignal, busySignal: busySignal, typingSignal: typingSignal,
              netActive: netActive, sseActive: sseActive, netLastActivity: netLastActivity,
              blocker: blocker,
              hasText: wantText ? lower.includes(wantText.toLowerCase()) : false,
              hasAbsent: absentText ? lower.includes(absentText.toLowerCase()) : false,
              selectorFound: selectorFound,
              msgCount: msgEls.length,
              lastMsgLen: lastMsgLen
            });
            """
            func probe() async -> [String: Any] {
                let raw = await tab.callAgentDOMAsyncJS(
                    body: probeJS,
                    arguments: ["wantText": wantText, "absentText": absentText, "wantSelector": wantSelector],
                    timeoutSeconds: 8
                )
                if let d = raw.data(using: .utf8),
                   let obj = try? CappedJSON.parseObject(with: d) as? [String: Any] { return obj }
                return [:]
            }
            // Dual-timer: total budget timeoutSec + stall timer 35 detik tanpa
            // perubahan sinyal apa pun (teks/pesan/jaringan/streaming).
            let waitStart = Date()
            let stallLimitSec: Double = 35
            var lastHash = ""
            var baselineHash: String? = nil
            var baselineLen = -1
            var sawContentChange = false
            var stableSince = Date()
            var lastProgressAt = Date()
            var lastNetActivity: Double = 0
            var lastMsgLen = -1
            var sawStreaming = false
            var matched = false
            var reason = "timeout total budget"
            var blockerHit = "none"
            while Date().timeIntervalSince(waitStart) < timeoutSec {
                if Task.isCancelled { reason = "dibatalkan"; break }
                let p = await probe()
                let hash = p["hash"] as? String ?? ""
                let streaming = p["streaming"] as? Bool ?? false
                if streaming { sawStreaming = true }
                let curLen = (p["len"] as? NSNumber)?.intValue ?? 0
                let netAct = (p["netLastActivity"] as? NSNumber)?.doubleValue ?? 0
                let msgLen = (p["lastMsgLen"] as? NSNumber)?.intValue ?? 0
                if baselineHash == nil { baselineHash = hash; baselineLen = curLen; lastMsgLen = msgLen; lastNetActivity = netAct }
                else if hash != baselineHash || abs(curLen - baselineLen) > 40 { sawContentChange = true }
                if hash != lastHash || msgLen != lastMsgLen || netAct != lastNetActivity {
                    lastHash = hash; lastMsgLen = msgLen; lastNetActivity = netAct
                    stableSince = Date(); lastProgressAt = Date()
                }
                let stableFor = Date().timeIntervalSince(stableSince) * 1000
                blockerHit = p["blocker"] as? String ?? "none"
                if blockerHit != "none" {
                    reason = "auto-pause blocker: \(blockerHit)"
                    requestTakeoverForBlocker(reason: (blockerHit == "AUTH_REQUIRED" || blockerHit == "AUTH_WALL")
                        ? "Butuh Anda: Login / Password" : "Butuh Anda: Verifikasi CAPTCHA / Bot Wall")
                    break
                }
                if !wantText.isEmpty, p["hasText"] as? Bool == true { matched = true; reason = "teks muncul"; break }
                if !absentText.isEmpty, p["hasAbsent"] as? Bool == false { matched = true; reason = "teks hilang"; break }
                if !wantSelector.isEmpty, p["selectorFound"] as? Bool == true { matched = true; reason = "selector muncul"; break }
                if wantText.isEmpty && absentText.isEmpty && wantSelector.isEmpty {
                    // Selesai hanya bila SEMUA sinyal diam: stop/busy/net/SSE mati + teks stabil.
                    if sawStreaming && !streaming && stableFor >= 1200 { matched = true; reason = "streaming selesai (multi-signal diam)"; break }
                    if !streaming && (sawContentChange || sawStreaming)
                        && stableFor >= stableMs && Date().timeIntervalSince(waitStart) > 3 {
                        matched = true; reason = "konten baru stabil (multi-signal diam)"; break
                    }
                }
                if Date().timeIntervalSince(lastProgressAt) >= stallLimitSec
                    && Date().timeIntervalSince(waitStart) >= stallLimitSec {
                    reason = "stall 35 detik tanpa perubahan sinyal"
                    matched = sawContentChange || sawStreaming
                    break
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            let waited = Int(Date().timeIntervalSince(waitStart))
            await tab.waitForPageReadyAndSettled(navigationTimeoutMs: 3000, settleQuietMs: 250)
            _ = await tab.captureSnapshot(width: 320)
            let (snapText, snapErr) = await captureStructuredDOMSnapshot(on: tab, mode: "interactive", maxChars: 12000)
            recordAgentLog(tool: name, summary: "Wait \(waited)s: \(reason)", succeeded: matched && !snapErr)
            let header = "ACTION_RESULT:\n  tool: browser_wait\n  ok: \(matched)\n  waited_seconds: \(waited)\n  total_budget_seconds: \(Int(timeoutSec))\n  stall_limit_seconds: 35\n  reason: \(reason)\n\n"
            return (header + snapText, blockerHit != "none" || (snapErr && matched))

        case "browser_find":
            let query = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let role = args["role"] as? String ?? ""
            let maxRes = BrowserDOMEngine.clampedToolInt((args["max_results"] as? NSNumber)?.doubleValue, default: 12, min: 1, max: 100)
            guard !query.isEmpty else {
                return ("Parameter 'query' wajib diisi.", true)
            }
            currentAgentActionLabel = "Mencari '\(query)' di halaman…"
            let js = """
            \(BrowserDOMEngine.bootstrapLibraryJS)
            return JSON.stringify(window.__baysDOM.actFind({
              query: query,
              role: role,
              maxResults: maxRes
            }));
            """
            let raw = await tab.callAgentDOMAsyncJS(
                body: js,
                arguments: ["query": query, "role": role, "maxRes": maxRes],
                timeoutSeconds: 8
            )
            let env = BrowserDOMEngine.parseEnvelopeJSON(raw)
            updateTabTelemetryAndBlocker(from: env, on: tab)
            let text = (env["text"] as? String) ?? raw
            let ok = (env["ok"] as? Bool) ?? true
            recordAgentLog(tool: name, summary: "Find '\(query)'", succeeded: ok)
            return (BrowserDOMEngine.wrapUntrustedPageOutput(tab: tab, tabPositionLabel: tabPositionLabel(for: tab), body: text), !ok)

        case "browser_click":
            let ref = (args["ref"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let selector = args["selector"] as? String ?? ""
            let textTarget = args["text"] as? String ?? ""
            let idxVal: Any = args["index"] ?? ""
            let xVal: Any = args["x"] ?? ""
            let yVal: Any = args["y"] ?? ""
            let labelDesc = !ref.isEmpty ? ref : (!selector.isEmpty ? selector : (!textTarget.isEmpty ? textTarget : "elemen"))
            currentAgentActionLabel = "Mengklik \(labelDesc)…"

            var specDict: [String: Any] = [
                "ref": ref,
                "selector": selector,
                "text": textTarget
            ]
            if let n = idxVal as? NSNumber { specDict["index"] = BrowserDOMEngine.clampedToolInt(n.doubleValue, default: 0, min: 0, max: 10_000) }
            if let xn = xVal as? NSNumber, let yn = yVal as? NSNumber {
                specDict["x"] = xn.doubleValue
                specDict["y"] = yn.doubleValue
            }

            let js = """
            \(BrowserDOMEngine.bootstrapLibraryJS)
            return JSON.stringify(await window.__baysDOM.actClick(spec));
            """
            // RONDE109_KLIK_NAVIGASI_VERDICT: URL sebelum klik wajib
            // ditangkap agar url_changed dihitung, bukan dikarang.
            let beforeURL109 = tab.urlString
            let raw = await tab.callAgentDOMAsyncJS(body: js, arguments: ["spec": specDict], timeoutSeconds: 25)
            // Ronde8 B2: timeout bisa terjadi SETELAH klik terkirim; retry
            // fallback el.click() dilarang (klik Send/Hapus/Beli dobel).
            if raw.contains("JS_TIMEOUT") {
                recordAgentLog(tool: name, summary: "Klik timeout: hasil tidak diketahui, tanpa klik ulang", succeeded: false)
                return ("ACTION_RESULT:\n  tool: browser_click\n  target: \(labelDesc)\n  ok: false\n  submitted: unknown_timeout\n  error_code: SUBMIT_OUTCOME_AMBIGUOUS\n  submit_guard: idempotent_no_reclick\n  hint: \"Verifikasi via browser_snapshot/browser_read_dom. JANGAN klik ulang target yang sama sebelum terbukti belum terjadi.\"", true)
            }
            // RONDE109_KLIK_NAVIGASI_VERDICT: envelope dibaca DULU.
            // Gagal terstruktur = klik terbukti tidak terjadi; loading
            // tab (navigasi lama/auto-refresh) tidak boleh mengubahnya
            // jadi sukses. Jalur itu jatuh ke envelope apa adanya di
            // bawah. Hanya ok/JS_ERROR yang masuk cabang navigasi.
            let env109 = BrowserDOMEngine.parseEnvelopeJSON(raw)
            let envOK109 = (env109["ok"] as? Bool) ?? false
            let err109 = (env109["error_code"] as? String) ?? ""
            let structuredFailed109 = !envOK109 && !err109.isEmpty && err109 != "JS_ERROR"
            if tab.isLoading, !structuredFailed109 {
                await tab.waitForPageReadyAndSettled(navigationTimeoutMs: 7500, settleQuietMs: 420)
                _ = await tab.captureSnapshot(width: 320)
                let (freshSnap, snapErr109) = await captureStructuredDOMSnapshot(on: tab, mode: "interactive", maxChars: 7000)
                let verdict109 = BrowserDOMEngine.navigationVerdict109(
                    envOK: envOK109, errorCode: err109,
                    beforeURL: beforeURL109, afterURL: tab.urlString,
                    stillLoading: tab.isLoading,
                    navError: tab.errorMessage != nil,
                    snapshotError: snapErr109)
                if verdict109.outcome == "ok" {
                    recordAgentLog(tool: name, summary: "Klik \(labelDesc) -> \(tab.urlString)", succeeded: true)
                    return ("ACTION_RESULT:\n  tool: browser_click\n  target: \(labelDesc)\n  ok: true\n  verify:\n    url_changed: \(verdict109.urlChanged)\n    new_url: \(tab.urlString)\n\n\(freshSnap)", false)
                }
                // Navigasi belum terverifikasi (macet/error/blank/
                // snapshot gagal/JS_ERROR): jujur unknown, tanpa
                // klik ulang (klik bisa sudah terkirim).
                recordAgentLog(tool: name, summary: "Klik \(labelDesc): navigasi belum terverifikasi", succeeded: false)
                return ("ACTION_RESULT:\n  tool: browser_click\n  target: \(labelDesc)\n  ok: false\n  submitted: unknown\n  error_code: ACTION_NAVIGATION_UNVERIFIED\n  submit_guard: idempotent_no_reclick\n  verify:\n    url_changed: \(verdict109.urlChanged)\n    new_url: \(tab.urlString)\n  hint: \"Verifikasi via browser_snapshot/browser_read_dom. JANGAN klik ulang target yang sama sebelum terbukti belum terjadi.\"\n\n\(freshSnap)", true)
            }
            _ = await tab.captureSnapshot(width: 320)
            let env = BrowserDOMEngine.parseEnvelopeJSON(raw)
            updateTabTelemetryAndBlocker(from: env, on: tab)
            let ok = (env["ok"] as? Bool) ?? false
            let outText = (env["text"] as? String) ?? raw
            recordAgentLog(tool: name, summary: "Klik \(labelDesc) -> \(ok ? "OK" : "Gagal")", succeeded: ok)
            return (BrowserDOMEngine.wrapUntrustedPageOutput(tab: tab, tabPositionLabel: tabPositionLabel(for: tab), body: outText), !ok)

        case "browser_type":
            let ref = (args["ref"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let selector = args["selector"] as? String ?? ""
            let textToType = args["text"] as? String ?? ""
            let shouldSubmit = (args["submit"] as? Bool) ?? false
            let shouldClear = (args["clear"] as? Bool) ?? true
            // RONDE109_KLIK_NAVIGASI_VERDICT: URL sebelum ketik+submit.
            let beforeURL109 = tab.urlString
            currentAgentActionLabel = "Mengetik ke \(ref.isEmpty ? "input" : ref)…"

            var specDict: [String: Any] = [
                "ref": ref,
                "selector": selector,
                "text": textToType,
                "submit": shouldSubmit,
                "clear": shouldClear
            ]
            if let idxN = args["index"] as? NSNumber { specDict["index"] = BrowserDOMEngine.clampedToolInt(idxN.doubleValue, default: 0, min: 0, max: 10_000) }

            let js = """
            \(BrowserDOMEngine.bootstrapLibraryJS)
            return JSON.stringify(await window.__baysDOM.actType(spec));
            """
            // Jalur LITE dulu untuk situs chat (Gemini dll): skrip kecil tanpa
            // bootstrap/snapshot mahal yang memicu JS_TIMEOUT. Pendekatan beda:
            // contenteditable/textarea langsung + execCommand + tombol kirim.
            let liteJS = """
            const txt = String(text || '');
            const vis = el => { const r = el.getBoundingClientRect(); const s = getComputedStyle(el);
              return r.width > 40 && r.height > 12 && s.visibility !== 'hidden' && s.display !== 'none'; };
            const cands = Array.from(document.querySelectorAll(
              '[contenteditable="true"], textarea, input[type="text"], input:not([type]), [role="textbox"]'))
              .filter(el => vis(el));
            const el = cands.find(e => /minta|ask|message|pesan|chat|prompt/i.test(
                String(e.getAttribute('aria-label') || e.getAttribute('placeholder') || ''))) || cands[0];
            if (!el) return JSON.stringify({ok:false,error_code:'NO_INPUT',text:'Tidak ada kolom chat terlihat.'});
            // Ronde 26: cek field sensitif setara isSensitiveField
            // (password/OTP/kartu/autocomplete) sebelum mengetik apa pun.
            const __rt = String(el.type || '').toLowerCase();
            const __ac = String(el.getAttribute('autocomplete') || '').toLowerCase();
            const __nm = String(el.name || el.id || '').toLowerCase();
            if (__rt === 'password' || __ac.includes('password')
                || __ac.includes('cc-') || __ac === 'one-time-code'
                || /(^|[_-])(passwd|password|otp|cvv|cvc|pin_code)($|[_-])/.test(__nm)) {
              return JSON.stringify({ok:false,error_code:'AUTH_TAKEOVER_REQUIRED',
                text:'ACTION_RESULT:\\n  tool: browser_type\\n  ok: false\\n  error_code: AUTH_TAKEOVER_REQUIRED\\n  detail: "Field password/sensitif terdeteksi. Minta user Ambil Alih."'});
            }
            el.focus();
            let inserted = false;
            try {
              const sel = window.getSelection(); const range = document.createRange();
              range.selectNodeContents(el); sel.removeAllRanges(); sel.addRange(range);
              inserted = document.execCommand('insertText', false, txt);
            } catch (_) {}
            if (!inserted) {
              if (el.isContentEditable) { el.innerText = txt; }
              else { const d = Object.getOwnPropertyDescriptor(
                el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype, 'value');
                if (d && d.set) d.set.call(el, txt); else el.value = txt; }
            }
            try { el.dispatchEvent(new InputEvent('input', {bubbles:true, data:txt, inputType:'insertText'})); }
            catch (_) { el.dispatchEvent(new Event('input', {bubbles:true})); }
            el.dispatchEvent(new Event('change', {bubbles:true}));
            await new Promise(r => setTimeout(r, 350));
            const nowVal = el.isContentEditable ? String(el.innerText || '') : String(el.value || '');
            const typed = nowVal.includes(txt.slice(0, Math.min(24, txt.length)));
            let sent = false;
            if (submit === true && typed) {
              // Ronde 32: ronde32-scoped-send-button (lite). Hanya
              // form/dialog sama atau ancestor terdekat berkandidat
              // tunggal; ambigu = Enter di input, bukan klik tebakan.
              const __isSend = b => vis(b) && !b.disabled
                && /kirim|send|submit/i.test(
                  String(b.getAttribute('aria-label') || b.textContent || ''));
              const __inScope = root => Array.from(root.querySelectorAll(
                'button, [role="button"], input[type="submit"]')).filter(__isSend);
              let sendBtn = null;
              const __formScope = el.form
                || el.closest('form, [role="dialog"], [aria-modal="true"], dialog');
              if (__formScope) {
                const __c = __inScope(__formScope);
                if (__c.length === 1) sendBtn = __c[0];
              } else {
                let __node = el.parentElement;
                for (let __d = 0; __node && __d < 8; __d++) {
                  if (__node === document.body
                      || __node.tagName.toLowerCase() === 'main') break;
                  const __c = __inScope(__node);
                  if (__c.length === 1) { sendBtn = __c[0]; break; }
                  if (__c.length > 1) break;
                  __node = __node.parentElement;
                }
              }
              if (sendBtn) { sendBtn.click(); sent = true; }
              else {
                for (const type of ['keydown','keypress','keyup']) {
                  el.dispatchEvent(new KeyboardEvent(type, {key:'Enter', code:'Enter', keyCode:13, which:13, bubbles:true, cancelable:true}));
                }
                sent = true;
              }
              await new Promise(r => setTimeout(r, 900));
              const afterVal = el.isContentEditable ? String(el.innerText || '') : String(el.value || '');
              const ds = (document.documentElement && document.documentElement.dataset) || {};
              const streamingNow = Number(ds.baysNetActive || 0) > 0 || Number(ds.baysSseActive || 0) > 0 ||
                !!document.querySelector('[aria-busy="true"],[data-streaming="true"]');
              const bubbleNow = String(document.body ? document.body.innerText : '')
                .split(txt.slice(0, Math.min(40, txt.length))).length - 1;
              // Idempotent guard: retry Enter HANYA bila teks masih di input,
              // tidak ada bubble terkirim, dan tidak ada stream/jaringan aktif.
              if (afterVal.includes(txt.slice(0, Math.min(24, txt.length))) && !streamingNow && bubbleNow < 2) {
                for (const type of ['keydown','keypress','keyup']) {
                  el.dispatchEvent(new KeyboardEvent(type, {key:'Enter', code:'Enter', keyCode:13, which:13, bubbles:true, cancelable:true}));
                }
                await new Promise(r => setTimeout(r, 900));
              }
            }
            const finalVal = el.isContentEditable ? String(el.innerText || '') : String(el.value || '');
            const sentVerified = submit === true && !finalVal.includes(txt.slice(0, Math.min(24, txt.length)));
            return JSON.stringify({ok: typed, text: 'ACTION_RESULT:\\n  tool: browser_type\\n  strategy: lite_chat_input\\n  ok: ' + typed +
              '\\n  verify:\\n    input_value_verified: ' + typed + '\\n    submitted: ' + sent +
              '\\n    submitted_verified: ' + sentVerified +
              '\\n  hint: "Bila submitted true, panggil browser_wait lalu browser_read_dom untuk membaca balasan."'});
            """
            // Ronde 26: lite hanya tanpa ref/selector agar target eksplisit
            // + clear tidak diabaikan; selain itu jalur ref penuh.
            let liteAllowed = ref.isEmpty
                && selector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            var raw = liteAllowed
                ? await tab.callAgentDOMAsyncJS(
                    body: liteJS, arguments: ["text": textToType, "submit": shouldSubmit], timeoutSeconds: 12)
                : "{\"ok\":false}"
            let liteOK = (BrowserDOMEngine.parseEnvelopeJSON(raw)["ok"] as? Bool) ?? false
            // Idempotent guard Swift: timeout sesudah submit bisa berarti pesan SUDAH
            // terkirim. Dilarang menjalankan ulang browser_type; verifikasi via wait/read.
            if shouldSubmit && raw.contains("JS_TIMEOUT") {
                recordAgentLog(tool: name, summary: "Ketik+submit timeout: verifikasi bubble/stream, tanpa kirim ulang", succeeded: true)
                return ("ACTION_RESULT:\n  tool: browser_type\n  ok: true\n  verify:\n    submitted: unknown_timeout\n    submit_guard: idempotent_no_resend\n  hint: \"Panggil browser_wait lalu browser_read_dom untuk verifikasi bubble/balasan. JANGAN kirim ulang pesan yang sama.\"", false)
            }
            if !liteOK {
                // Pendekatan 2: jalur ref/snapshot penuh.
                raw = await tab.callAgentDOMAsyncJS(body: js, arguments: ["spec": specDict], timeoutSeconds: 25)
                if raw.contains("JS_TIMEOUT") && !shouldSubmit {
                    // Pendekatan 3 hanya tanpa submit: fallback actType yang
                    // submit ulang sesudah timeout = pesan dobel (ronde8 B2).
                    specDict["fallback"] = true
                    raw = await tab.callAgentDOMAsyncJS(body: js, arguments: ["spec": specDict], timeoutSeconds: 30)
                }
                if raw.contains("JS_TIMEOUT") && !shouldSubmit && liteAllowed {
                    // Pendekatan 4 hanya untuk ketik tanpa submit (aman diulang).
                    raw = await tab.callAgentDOMAsyncJS(
                        body: liteJS, arguments: ["text": textToType, "submit": shouldSubmit], timeoutSeconds: 15)
                } else if raw.contains("JS_TIMEOUT") && shouldSubmit {
                    return ("ACTION_RESULT:\n  tool: browser_type\n  ok: true\n  verify:\n    submitted: unknown_timeout\n    submit_guard: idempotent_no_resend\n  hint: \"Verifikasi via browser_wait/browser_read_dom. JANGAN kirim ulang.\"", false)
                }
            }
            // RONDE109_KLIK_NAVIGASI_VERDICT: submit+loading dinilai
            // verdict yang sama; gagal terstruktur jatuh ke envelope
            // apa adanya, belum terverifikasi = unknown tanpa kirim
            // ulang, bukan submitted:true karangan.
            let env109 = BrowserDOMEngine.parseEnvelopeJSON(raw)
            let envOK109 = (env109["ok"] as? Bool) ?? false
            let err109 = (env109["error_code"] as? String) ?? ""
            let structuredFailed109 = !envOK109 && !err109.isEmpty && err109 != "JS_ERROR"
            if shouldSubmit, tab.isLoading, !structuredFailed109 {
                await tab.waitForPageReadyAndSettled(navigationTimeoutMs: 7500, settleQuietMs: 420)
                _ = await tab.captureSnapshot(width: 320)
                let (freshSnap, snapErr109) = await captureStructuredDOMSnapshot(on: tab, mode: "interactive", maxChars: 7000)
                let verdict109 = BrowserDOMEngine.navigationVerdict109(
                    envOK: envOK109, errorCode: err109,
                    beforeURL: beforeURL109, afterURL: tab.urlString,
                    stillLoading: tab.isLoading,
                    navError: tab.errorMessage != nil,
                    snapshotError: snapErr109)
                if verdict109.outcome == "ok" {
                    recordAgentLog(tool: name, summary: "Ketik + submit -> \(tab.urlString)", succeeded: true)
                    return ("ACTION_RESULT:\n  tool: browser_type\n  ok: true\n  verify:\n    submitted: true\n    url_changed: \(verdict109.urlChanged)\n    new_url: \(tab.urlString)\n\n\(freshSnap)", false)
                }
                recordAgentLog(tool: name, summary: "Ketik + submit: navigasi belum terverifikasi", succeeded: false)
                return ("ACTION_RESULT:\n  tool: browser_type\n  ok: false\n  verify:\n    submitted: unknown\n    url_changed: \(verdict109.urlChanged)\n    new_url: \(tab.urlString)\n  error_code: ACTION_NAVIGATION_UNVERIFIED\n  submit_guard: idempotent_no_resend\n  hint: \"Verifikasi via browser_snapshot/browser_read_dom. JANGAN kirim ulang pesan yang sama sebelum terbukti belum terkirim.\"\n\n\(freshSnap)", true)
            }
            _ = await tab.captureSnapshot(width: 320)
            let env = BrowserDOMEngine.parseEnvelopeJSON(raw)
            updateTabTelemetryAndBlocker(from: env, on: tab)
            let ok = (env["ok"] as? Bool) ?? false
            let outText = (env["text"] as? String) ?? raw
            recordAgentLog(tool: name, summary: "Ketik (\(textToType.count) chars)\(shouldSubmit ? " + submit" : "") -> \(ok ? "OK" : "Gagal")", succeeded: ok)
            return (BrowserDOMEngine.wrapUntrustedPageOutput(tab: tab, tabPositionLabel: tabPositionLabel(for: tab), body: outText), !ok)

        case "browser_select":
            let ref = (args["ref"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let selector = args["selector"] as? String ?? ""
            let val = (args["value"] as? String) ?? (args["label"] as? String) ?? ""
            // Ronde 29 B5: value kosong/whitespace ditolak di Swift juga.
            guard !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return ("ACTION_RESULT:\n  tool: browser_select\n  ok: false\n  error_code: SELECT_VALUE_INVALID\n  detail: \"Value dropdown kosong/whitespace ditolak.\"", true)
            }
            currentAgentActionLabel = "Memilih '\(val)' pada \(ref.isEmpty ? "dropdown" : ref)…"
            let specDict: [String: Any] = ["ref": ref, "selector": selector, "value": val]
            let js = """
            \(BrowserDOMEngine.bootstrapLibraryJS)
            return JSON.stringify(await window.__baysDOM.actSelect(spec));
            """
            let raw = await tab.callAgentDOMAsyncJS(body: js, arguments: ["spec": specDict], timeoutSeconds: 10)
            _ = await tab.captureSnapshot(width: 320)
            let env = BrowserDOMEngine.parseEnvelopeJSON(raw)
            updateTabTelemetryAndBlocker(from: env, on: tab)
            let ok = (env["ok"] as? Bool) ?? false
            let outText = (env["text"] as? String) ?? raw
            recordAgentLog(tool: name, summary: "Select \(ref)='\(val)' -> \(ok ? "OK" : "Gagal")", succeeded: ok)
            return (BrowserDOMEngine.wrapUntrustedPageOutput(tab: tab, tabPositionLabel: tabPositionLabel(for: tab), body: outText), !ok)

        case "browser_fill_form":
            let fieldsAny: [[String: Any]] = {
                if let arr = args["fields"] as? [[String: Any]] { return arr }
                if let jsonStr = args["fields"] as? String,
                   let d = jsonStr.data(using: .utf8),
                   let parsed = try? CappedJSON.parseObject(with: d) as? [[String: Any]] {
                    return parsed
                }
                return []
            }()
            let submitRef = (args["submit_ref"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            currentAgentActionLabel = "Mengisi \(fieldsAny.count) kolom form…"
            let specDict: [String: Any] = [
                "fields": fieldsAny,
                "submitRef": submitRef
            ]
            let js = """
            \(BrowserDOMEngine.bootstrapLibraryJS)
            return JSON.stringify(await window.__baysDOM.actFillForm(spec));
            """
            let raw = await tab.callAgentDOMAsyncJS(body: js, arguments: ["spec": specDict], timeoutSeconds: 14)
            if !submitRef.isEmpty && tab.isLoading {
                await tab.waitForPageReadyAndSettled(navigationTimeoutMs: 7500, settleQuietMs: 420)
            }
            _ = await tab.captureSnapshot(width: 320)
            let env = BrowserDOMEngine.parseEnvelopeJSON(raw)
            updateTabTelemetryAndBlocker(from: env, on: tab)
            let ok = (env["ok"] as? Bool) ?? false
            let outText = (env["text"] as? String) ?? raw
            recordAgentLog(tool: name, summary: "Isi form (\(fieldsAny.count) field) -> \(ok ? "OK" : "Perlu cek")", succeeded: ok)
            return (BrowserDOMEngine.wrapUntrustedPageOutput(tab: tab, tabPositionLabel: tabPositionLabel(for: tab), body: outText), !ok)

        case "browser_scroll":
            let direction = (args["direction"] as? String ?? "down").lowercased()
            let amount = BrowserDOMEngine.clampedToolInt((args["amount"] as? NSNumber)?.doubleValue, default: 0, min: -100_000, max: 100_000)
            let ref = (args["ref"] as? String) ?? (args["container_ref"] as? String) ?? ""
            currentAgentActionLabel = "Menggulir halaman (\(direction))…"
            let specDict: [String: Any] = [
                "direction": direction,
                "amount": amount,
                "ref": ref
            ]
            let js = """
            \(BrowserDOMEngine.bootstrapLibraryJS)
            return JSON.stringify(await window.__baysDOM.actScroll(spec));
            """
            let raw = await tab.callAgentDOMAsyncJS(body: js, arguments: ["spec": specDict], timeoutSeconds: 8)
            _ = await tab.captureSnapshot(width: 320)
            let env = BrowserDOMEngine.parseEnvelopeJSON(raw)
            updateTabTelemetryAndBlocker(from: env, on: tab)
            let outText = (env["text"] as? String) ?? raw
            recordAgentLog(tool: name, summary: "Scroll \(direction)", succeeded: true)
            return (BrowserDOMEngine.wrapUntrustedPageOutput(tab: tab, tabPositionLabel: tabPositionLabel(for: tab), body: outText), false)

        case "browser_chat_turn":
            // MACRO analitis 1 iterasi: observasi bukti -> keputusan -> eksekusi
            // idempoten -> verifikasi -> ubah strategi bila bukti berubah.
            let turnText = ((args["text"] as? String) ?? (args["message"] as? String) ?? (args["prompt"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !turnText.isEmpty else {
                return ("ACTION_RESULT:\n  tool: browser_chat_turn\n  ok: false\n  submitted: false\n  submitted_verified: false\n  error_code: MISSING_TEXT\n  retry_policy: fix_parameters", true)
            }
            let turnTimeout = min(max((args["timeout_seconds"] as? NSNumber)?.doubleValue ?? 90, 10), 120)
            let turnGoal = (args["goal"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var decisions: [String] = []
            currentAgentActionLabel = "Diskusi satu putaran…"

            // Ronde 27: probe berjangkar. Kandidat assistant hanya
            // sesudah anchor bubble user terakhir (DOCUMENT_POSITION_FOLLOWING),
            // di luar composer/nav/header/footer, tanpa duplikat
            // ancestor/descendant; fallback hanya irisan assistant
            // sesudah anchor sampai sebelum composer.
            let probeJS = """
            const prompt = (typeof promptText === 'string') ? promptText : '';
            const inVP = r => r.bottom > 0 && r.right > 0 && r.top < window.innerHeight && r.left < window.innerWidth;
            const visBig = (el, w, h) => { if (!el) return false; const r = el.getBoundingClientRect(); const st = getComputedStyle(el);
              return r.width >= w && r.height >= h && inVP(r) && st.display !== 'none' && st.visibility !== 'hidden' && parseFloat(st.opacity || '1') > 0.02; };
            const inputs = Array.from(document.querySelectorAll('[contenteditable="true"], textarea, [role="textbox"]'))
              .filter(el => visBig(el, 60, 16) && el.type !== 'password');
            const composer = inputs.find(e => /minta|ask|message|pesan|chat|prompt/i.test(
              String(e.getAttribute('aria-label') || e.getAttribute('placeholder') || ''))) || inputs[inputs.length - 1] || null;
            const composerValue = el => el ? String(el.isContentEditable ? (el.innerText || '') : (el.value || '')) : '';
            const draftNeedle = prompt.slice(0, Math.min(24, prompt.length));
            const draftIntact = !!draftNeedle && inputs.some(el => composerValue(el).includes(draftNeedle));
            const composerEmpty = !!composer && composerValue(composer).trim() === '';
            const ds = (document.documentElement && document.documentElement.dataset) || {};
            const generating = Number(ds.baysNetActive || 0) > 0 || Number(ds.baysSseActive || 0) > 0 ||
              !!document.querySelector('[aria-busy="true"],[data-streaming="true"],.result-streaming,[data-testid*="stop" i]') ||
              Array.from(document.querySelectorAll('button,[role="button"]')).some(b => visBig(b, 20, 16) &&
                /^(stop|berhenti)/i.test(String(b.getAttribute('aria-label') || b.innerText || '').trim()));
            function roleOf(el) {
              const attr = String(el.getAttribute('data-message-author-role') || el.getAttribute('data-author-role') || el.getAttribute('data-author') || '').toLowerCase();
              if (attr.includes('user') || attr.includes('human')) return 'user';
              if (attr.includes('assistant') || attr.includes('model')) return 'assistant';
              const inner = el.querySelector ? el.querySelector('[data-message-author-role],[data-author-role]') : null;
              if (inner && inner !== el) { const r = roleOf(inner); if (r !== 'message') return r; }
              const tag = el.tagName.toLowerCase();
              const cls = String(el.className || '').toLowerCase();
              const testId = String(el.getAttribute('data-testid') || '').toLowerCase();
              if (tag === 'user-query' || cls.includes('user-query') || cls.includes('user-message') ||
                  cls.includes('user-turn') || cls.includes('query-text') || testId.includes('user')) return 'user';
              if (tag === 'model-response' || cls.includes('model-response') || cls.includes('assistant') ||
                  cls.includes('markdown') || testId.includes('assistant') || testId.includes('model')) return 'assistant';
              return 'message';
            }
            const candSel = '[data-message-author-role],[data-author-role],message-content,model-response,user-query,' +
              '.model-response-text,.user-query,.query-text,[class*="message-content" i],[class*="chat-message" i],' +
              '[class*="response-content" i],[data-testid*="conversation-turn" i],[class*="user-turn" i],' +
              '[class*="assistant-turn" i],[class*="markdown" i]';
            let cands = Array.from(document.querySelectorAll(candSel)).filter(el => {
              if (!el.isConnected) return false;
              const st = getComputedStyle(el);
              if (st.display === 'none' || st.visibility === 'hidden') return false;
              if (el.closest('nav,header,footer,aside')) return false;
              if (composer && (el.contains(composer) || composer.contains(el))) return false;
              if (el.isContentEditable) return false;
              const r = el.getBoundingClientRect();
              return r.height > 0 || String(el.innerText || '').trim().length > 0;
            });
            // Buang tumpang tindih: kontainer level-turn dipertahankan,
            // paragraf anak se-role dibuang; kontainer campuran role
            // dibuang agar anak user/assistant yang dipakai.
            cands = cands.filter(el => {
              const role = roleOf(el);
              const hasInner = cands.some(o => o !== el && el.contains(o));
              if (hasInner && (role === 'message' || cands.some(o => o !== el && el.contains(o) && roleOf(o) !== role))) return false;
              if (cands.some(o => o !== el && o.contains(el) && roleOf(o) === role)) return false;
              return true;
            });
            const userEls = cands.filter(el => roleOf(el) === 'user');
            const asstEls = cands.filter(el => roleOf(el) === 'assistant');
            const anchor = userEls.length ? userEls[userEls.length - 1] : null;
            const composerAfterAnchor = !!(anchor && composer &&
              (anchor.compareDocumentPosition(composer) & Node.DOCUMENT_POSITION_FOLLOWING));
            const asstAfter = asstEls.filter(el => {
              if (anchor && !(anchor.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING)) return false;
              if (composerAfterAnchor && !(el.compareDocumentPosition(composer) & Node.DOCUMENT_POSITION_FOLLOWING)) return false;
              return true;
            });
            const cleanTxt = el => String(el.innerText || el.textContent || '')
              .replace(/\\n(Salin|Copy|Bagikan|Share|Suka|Tidak suka|Like|Dislike|Coba lagi|Retry)\\s*$/gi, '').trim();
            const asstTexts = asstAfter.map(cleanTxt).filter(t => t.length >= 2);
            const lastAsst = asstTexts.length ? asstTexts[asstTexts.length - 1] : '';
            const fallbackAsst = asstTexts.join('\\n\\n').slice(-6000);
            const bodyLower = String(document.body ? document.body.innerText : '').toLowerCase();
            const capVisible = Array.from(document.querySelectorAll('iframe[src*="challenges.cloudflare.com"], iframe[src*="recaptcha"], iframe[src*="hcaptcha.com"], .cf-turnstile, .g-recaptcha, .h-captcha'))
              .some(el => visBig(el, 50, 50));
            const challengeText = /(verify you are human|checking your browser|security check|are you a robot|saya bukan robot)/.test(bodyLower.slice(0, 2400));
            const pwVisible = Array.from(document.querySelectorAll('input[type="password"]')).some(el => visBig(el, 80, 20));
            const authPath = /(login|signin|sign-in|auth|sso)/.test(location.href.toLowerCase());
            let blocker = 'none'; const signals = [];
            if (capVisible) signals.push('captcha_visible_50x50_viewport');
            if (challengeText) signals.push('challenge_text');
            if (pwVisible) signals.push('password_visible_viewport');
            if (authPath) signals.push('auth_url');
            const authHost = /(^|\\.)(accounts\\.google\\.com|login\\.microsoftonline\\.com|appleid\\.apple\\.com|auth0\\.com|okta\\.com)$/.test(location.hostname.toLowerCase());
            if (authHost) signals.push('explicit_auth_host');
            if (capVisible && challengeText) blocker = 'CAPTCHA_OR_BOT_WALL';
            else if ((authHost || pwVisible) && authPath) blocker = 'AUTH_WALL';
            else if (pwVisible && authPath) blocker = 'AUTH_REQUIRED';
            return JSON.stringify({
              inputVisible: inputs.length > 0,
              userCount: userEls.length,
              turnCount: cands.length,
              assistantCount: asstEls.length,
              anchoredAssistantCount: asstAfter.length,
              lastAssistant: lastAsst.slice(0, 6000),
              fallbackAssistant: fallbackAsst,
              generating: generating,
              composerEmpty: composerEmpty,
              draftIntact: draftIntact,
              blocker: blocker,
              signals: signals.join(',')
            });
            """
            func chatProbe() async -> [String: Any] {
                let raw = await tab.callAgentDOMAsyncJS(body: probeJS, arguments: ["promptText": turnText], timeoutSeconds: 8)
                if let d = raw.data(using: .utf8),
                   let obj = try? CappedJSON.parseObject(with: d) as? [String: Any] { return obj }
                return [:]
            }

            // 1) OBSERVASI baseline + verifikasi blocker multi-sinyal.
            var probe = await chatProbe()
            let baselineReply = (probe["lastAssistant"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let baselineUserCount = (probe["userCount"] as? NSNumber)?.intValue ?? 0
            let baselineTurnCount = (probe["turnCount"] as? NSNumber)?.intValue ?? baselineUserCount
            let baselineAssistantCount = (probe["assistantCount"] as? NSNumber)?.intValue ?? 0
            var blockerNow = BrowserDOMEngine.normalizedBlocker(probe["blocker"])
            let inputVisible = probe["inputVisible"] as? Bool ?? false
            decisions.append("observasi: url=\(tab.urlString) input_chat_terlihat=\(inputVisible) blocker=\(blockerNow) sinyal=[\(probe["signals"] as? String ?? "")] user_bubbles=\(baselineUserCount)")

            if blockerNow == "AUTH_WALL" {
                // AUTH_WALL eksplisit: bypass kewajiban 2 strategi, langsung Ambil Alih.
                decisions.append("keputusan: AUTH_WALL eksplisit terverifikasi; bypass 2 strategi alternatif, langsung Ambil Alih; alasan: target login eksplisit tidak boleh diutak-atik agent")
                requestTakeoverForBlocker(reason: "Butuh Anda: Login / Password")
                let report = """
                ACTION_RESULT:
                  tool: browser_chat_turn
                  ok: false
                  submitted: false
                  submitted_verified: false
                  send_count_delta: 0
                  error_code: AUTH_WALL
                  retry_policy: takeover_only
                KEPUTUSAN_DAN_BUKTI:
                \(decisions.map { "- " + $0 }.joined(separator: "\n"))
                - keputusan: Ambil Alih user langsung tanpa strategi alternatif; sesudah Serahkan lanjutkan rencana pause dari halaman ini
                """
                recordAgentLog(tool: name, summary: "AUTH_WALL eksplisit, langsung Ambil Alih", succeeded: false)
                return (report, true)
            } else if blockerNow != "none" {
                // Rute alternatif aman dulu sebelum Ambil Alih: tutup overlay/cookie,
                // scroll ke atas, observasi ulang. Tanpa mengisi kredensial apa pun.
                decisions.append("hipotesis: blocker nyata menghalangi composer; strategi alternatif aman: auto-dismiss overlay + scroll atas + observasi ulang sebelum Ambil Alih")
                _ = await captureStructuredDOMSnapshot(on: tab, mode: "interactive", maxChars: 3000)
                _ = await executeRefBrowserAction(name: "browser_scroll", args: ["direction": "top"])
                probe = await chatProbe()
                blockerNow = BrowserDOMEngine.normalizedBlocker(probe["blocker"])
                let inputNow = probe["inputVisible"] as? Bool ?? false
                decisions.append("observasi ulang: blocker=\(blockerNow) input_chat_terlihat=\(inputNow) sinyal=[\(probe["signals"] as? String ?? "")]")
                if blockerNow != "none" {
                    requestTakeoverForBlocker(reason: blockerNow == "AUTH_REQUIRED"
                        ? "Butuh Anda: Login / Password"
                        : blockerNow == "BLOCKED_UNKNOWN"
                            ? "Butuh Anda: Verifikasi halaman (status blocker tidak terbaca)"
                            : "Butuh Anda: Verifikasi CAPTCHA / Bot Wall")
                    let report = """
                    ACTION_RESULT:
                      tool: browser_chat_turn
                      ok: false
                      submitted: false
                      submitted_verified: false
                      send_count_delta: 0
                      error_code: \(blockerNow)
                      retry_policy: takeover_only
                      blocker_verified_multi_signal: \(blockerNow)
                    KEPUTUSAN_DAN_BUKTI:
                    \(decisions.map { "- " + $0 }.joined(separator: "\n"))
                    - keputusan: Ambil Alih user; alasan: blocker terverifikasi multi-sinyal DAN rute alternatif aman gagal membuka composer; saran: user login/verifikasi lalu tekan Lanjutkan Agent, atau bila tujuan hanya data publik pakai web_search/web_fetch sebagai rute lain
                    """
                    recordAgentLog(tool: name, summary: "Chat turn terhalang \(blockerNow) terverifikasi", succeeded: false)
                    return (report, true)
                }
                decisions.append("keputusan: LANJUT; alasan: rute alternatif membuka jalan (blocker hilang sesudah observasi ulang); inputVisible=\(inputNow) tidak membatalkan blocker multi-sinyal")
            }

            // 2) DEDUPE 90 detik: retry internal panggilan yang sama
            // (hash prompt + URL kanonik tanpa fragment per tab) tidak
            // boleh klik kirim lagi bila sinyal DOM berubah. Pengecualian
            // sah: panggilan sebelumnya selesai (ronde berikutnya),
            // URL berubah/jumlah turn turun (chat baru), atau draft
            // masih utuh + generating mati + teks tak berubah
            // (klik pertama benar gagal).
            let promptHash = BrowserDOMEngine.chatPromptHash(turnText)
            let canonicalURL = BrowserDOMEngine.canonicalChatURL(tab.urlString)
            let priorSend = BrowserDOMEngine.lastChatTurn(tabID: tab.id)
            var dedupeSkipSend = false
            var dedupeBaselineUserCount = baselineUserCount
            if let priorSend, priorSend.promptHash == promptHash, !priorSend.completed,
               Date().timeIntervalSince(priorSend.timestamp) <= 90 {
                let genNow = probe["generating"] as? Bool ?? false
                let draftNow = probe["draftIntact"] as? Bool ?? false
                let composerEmptyNow = probe["composerEmpty"] as? Bool ?? false
                let anchoredNow = (probe["anchoredAssistantCount"] as? NSNumber)?.intValue ?? 0
                let countsNow = (probe["userCount"] as? NSNumber)?.intValue ?? baselineUserCount
                let turnsNow = (probe["turnCount"] as? NSNumber)?.intValue ?? baselineTurnCount
                if priorSend.inFlight {
                    // Panggilan sama masih berjalan: draft utuh di sini
                    // bukan bukti klik gagal, melainkan kiriman sedang
                    // diproses. Jangan klik kirim lagi.
                    dedupeSkipSend = true
                    dedupeBaselineUserCount = priorSend.userCountBefore
                    decisions.append("dedupe 90 detik: panggilan sama masih in-flight; tidak klik kirim lagi, lanjut tunggu balasan")
                } else if canonicalURL != priorSend.canonicalURL || turnsNow < priorSend.turnCountBefore {
                    decisions.append("dedupe 90 detik: URL berubah/turn turun (chat baru), kirim teks sama sah")
                } else if draftNow && !genNow && countsNow == priorSend.userCountBefore
                            && turnsNow == priorSend.turnCountBefore {
                    decisions.append("dedupe 90 detik: draft utuh + generating mati + turn tak berubah, klik pertama gagal, kirim ulang sah")
                } else {
                    // Sinyal berubah (node user/turn naik, composer kosong
                    // + node baru, generating aktif) atau ambigu tanpa
                    // draft: anggap sudah terkirim, jangan klik lagi.
                    dedupeSkipSend = true
                    dedupeBaselineUserCount = priorSend.userCountBefore
                    decisions.append("dedupe 90 detik: kiriman sama belum selesai, sinyal DOM user=\(priorSend.userCountBefore)->\(countsNow) turn=\(priorSend.turnCountBefore)->\(turnsNow) generating=\(genNow) composer_kosong=\(composerEmptyNow) assistant_berjangkar=\(anchoredNow); tidak klik kirim lagi, lanjut tunggu balasan")
                }
            }
            if !dedupeSkipSend {
                BrowserDOMEngine.recordChatTurn(tabID: tab.id, record: .init(
                    promptHash: promptHash, timestamp: Date(),
                    canonicalURL: canonicalURL,
                    userCountBefore: baselineUserCount,
                    turnCountBefore: baselineTurnCount, completed: false, inFlight: true))
            }

            // EKSEKUSI ketik+submit idempoten (guard anti pesan ganda di browser_type).
            var typeArgs: [String: Any] = ["text": turnText, "submit": true]
            if let r = args["ref"] as? String, !r.isEmpty { typeArgs["ref"] = r }
            var typeOut = "dedupe_90s_skip_send"
            var typeErr = false
            var submittedVerified = dedupeSkipSend
            var submitUnknown = false
            if !dedupeSkipSend {
                (typeOut, typeErr) = await executeRefBrowserAction(name: "browser_type", args: typeArgs)
                submittedVerified = typeOut.contains("submitted_verified: true") || typeOut.contains("submitted: true")
                submitUnknown = typeOut.contains("unknown_timeout")
                // Retry by-ref HANYA bila probe ulang membuktikan belum
                // terkirim: node user/turn tak naik, generating mati,
                // dan (draft utuh atau jalur ketik memang error).
                if !submittedVerified && !submitUnknown {
                    let retryProbe = await chatProbe()
                    let retryUser = (retryProbe["userCount"] as? NSNumber)?.intValue ?? baselineUserCount
                    let retryTurn = (retryProbe["turnCount"] as? NSNumber)?.intValue ?? baselineTurnCount
                    let retryGen = retryProbe["generating"] as? Bool ?? false
                    let retryDraft = retryProbe["draftIntact"] as? Bool ?? false
                    let retryEmpty = retryProbe["composerEmpty"] as? Bool ?? false
                    let retryAnchored = (retryProbe["anchoredAssistantCount"] as? NSNumber)?.intValue ?? 0
                    let sentSignals = retryUser > baselineUserCount || retryTurn > baselineTurnCount
                        || retryGen || (retryEmpty && retryAnchored > 0 && retryUser > baselineUserCount)
                    if sentSignals {
                        submittedVerified = true
                        decisions.append("probe sebelum retry: user_bubbles \(baselineUserCount)->\(retryUser) turn \(baselineTurnCount)->\(retryTurn) generating=\(retryGen); pesan terbukti terkirim, retry dibatalkan")
                    } else if retryDraft || typeErr {
                        decisions.append("hipotesis: jalur input langsung gagal (err=\(typeErr) draft_utuh=\(retryDraft) generating=\(retryGen)); strategi berubah: cari ref kotak teks via snapshot lalu ketik by-ref; bukti: \(String(typeOut.prefix(160)))")
                        let (findOut, _) = await executeRefBrowserAction(name: "browser_find", args: ["query": "Minta Gemini"])
                        if let regex = try? NSRegularExpression(pattern: #"s\d+:e\d+|\be\d+\b"#),
                           let m = regex.firstMatch(in: findOut, range: NSRange(findOut.startIndex..<findOut.endIndex, in: findOut)),
                           let range = Range(m.range, in: findOut) {
                            let foundRef = String(findOut[range])
                            decisions.append("keputusan: retry by-ref \(foundRef); alasan: ref dari observasi terbaru lebih presisi daripada tebakan selector")
                            (typeOut, typeErr) = await executeRefBrowserAction(
                                name: "browser_type",
                                args: ["text": turnText, "submit": true, "ref": foundRef])
                            submittedVerified = typeOut.contains("submitted_verified: true") || typeOut.contains("submitted: true")
                            submitUnknown = typeOut.contains("unknown_timeout")
                        }
                    } else {
                        decisions.append("probe sebelum retry: tanpa sinyal terkirim tetapi draft tidak utuh; ambigu, dilarang kirim ulang, lanjut tunggu+observasi")
                    }
                }
                if submitUnknown && !submittedVerified {
                    // Verifikasi bubble/sinyal, DILARANG kirim ulang.
                    probe = await chatProbe()
                    let userNow = (probe["userCount"] as? NSNumber)?.intValue ?? baselineUserCount
                    let turnNow = (probe["turnCount"] as? NSNumber)?.intValue ?? baselineTurnCount
                    let genNow = probe["generating"] as? Bool ?? false
                    submittedVerified = userNow > baselineUserCount || turnNow > baselineTurnCount || genNow
                    decisions.append("verifikasi submit timeout: user_bubbles \(baselineUserCount)->\(userNow) turn \(baselineTurnCount)->\(turnNow) generating=\(genNow); keputusan: \(submittedVerified ? "terkirim, lanjut tunggu balasan" : "belum terbukti terkirim, tetap dilarang kirim ulang, tunggu+observasi")")
                } else {
                    decisions.append("eksekusi: submit \(submittedVerified ? "terverifikasi" : "belum terverifikasi") via guard idempoten")
                }
            }

            // 3) TUNGGU streaming + EKSTRAK balasan + VERIFIKASI berubah dari baseline.
            func extractReply() async -> String {
                // Hanya kandidat assistant sesudah anchor user terakhir
                // (probe), wajib pertumbuhan node/teks sesudah anchor
                // dibanding baseline. Fallback = irisan assistant
                // berjangkar yang sama; kosong berarti belum siap.
                let p = await chatProbe()
                let candidate = (p["lastAssistant"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = (p["fallbackAssistant"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let userNow = (p["userCount"] as? NSNumber)?.intValue ?? baselineUserCount
                let asstNow = (p["assistantCount"] as? NSNumber)?.intValue ?? baselineAssistantCount
                let anchoredNow = (p["anchoredAssistantCount"] as? NSNumber)?.intValue ?? 0
                let effectiveBaselineUser = dedupeSkipSend ? dedupeBaselineUserCount : baselineUserCount
                let effectiveBaselineReply = dedupeSkipSend ? "" : baselineReply
                // Pertumbuhan node (user/assistant naik) ATAU teks
                // assistant berjangkar berubah dari baseline.
                let grew = userNow > effectiveBaselineUser || asstNow > baselineAssistantCount
                    || (anchoredNow > 0 && !candidate.isEmpty && candidate != effectiveBaselineReply)
                if !candidate.isEmpty && grew && (candidate != effectiveBaselineReply || userNow > effectiveBaselineUser) {
                    return candidate
                }
                if !fallback.isEmpty && grew && fallback != effectiveBaselineReply {
                    return String(fallback.suffix(6000))
                }
                // BROWSER_REPLY_NOT_READY: jangan kembalikan ekor mentah
                // transkrip yang bisa berisi bubble user.
                return ""
            }

            _ = await executeRefBrowserAction(
                name: "browser_wait", args: ["timeout_seconds": turnTimeout])
            var reply = await extractReply()
            if reply.isEmpty {
                decisions.append("hipotesis: balasan belum render/streaming belum tuntas; strategi: tunggu 30 detik lagi + ekstrak ulang, TANPA kirim ulang pesan")
                _ = await executeRefBrowserAction(
                    name: "browser_wait", args: ["timeout_seconds": 30])
                reply = await extractReply()
            }
            probe = await chatProbe()
            let finalUserCount = (probe["userCount"] as? NSNumber)?.intValue ?? baselineUserCount
            if finalUserCount > baselineUserCount { submittedVerified = true }
            let replyVerified = !reply.isEmpty && (dedupeSkipSend || reply != baselineReply)
            if replyVerified {
                // Panggilan selesai: ronde berikutnya boleh kirim teks
                // sama secara sah (pengecualian dedupe 90 detik).
                BrowserDOMEngine.markChatTurnCompleted(tabID: tab.id)
            } else if !dedupeSkipSend {
                BrowserDOMEngine.markChatTurnFinished(tabID: tab.id)
            }
            decisions.append("verifikasi akhir: submitted_verified=\(submittedVerified) user_bubbles=\(baselineUserCount)->\(finalUserCount) balasan_baru=\(replyVerified) panjang_balasan=\(reply.count)")
            if !turnGoal.isEmpty {
                decisions.append("tujuan putaran: \(turnGoal); penilaian: \(replyVerified ? "balasan nyata diterima, nilai isinya terhadap tujuan sebelum putaran berikut" : "tujuan belum tercapai, ubah strategi/pertanyaan, jangan ulangi pesan identik")")
            }
            recordAgentLog(tool: name, summary: "Chat turn submit=\(submittedVerified) reply=\(reply.count) chars", succeeded: replyVerified)
            // Ronde 29 (A7): sinyal native untuk verifier; dedupe
            // skip bukan kiriman baru jadi tidak dihitung.
            if submittedVerified && !dedupeSkipSend {
                markNativeSubmittedVerified(tool: name)
            }
            let header = """
            ACTION_RESULT:
              tool: browser_chat_turn
              ok: \(replyVerified)
              submitted: \(submittedVerified)
              submitted_verified: \(submittedVerified)
              submitted_unknown: \(submitUnknown && !submittedVerified)
              send_count_delta: \(dedupeSkipSend ? 0 : (submittedVerified ? 1 : 0))
              dedupe_90s_skip_send: \(dedupeSkipSend)
              reply_chars: \(reply.count)
              error_code: \(replyVerified ? "none" : (submittedVerified || submitUnknown ? "REPLY_NOT_VERIFIED" : "SUBMIT_NOT_VERIFIED"))
              retry_policy: \(submittedVerified || submitUnknown ? "wait_read_only_no_resend" : "reobserve_then_retry")
            KEPUTUSAN_DAN_BUKTI:
            \(decisions.map { "- " + $0 }.joined(separator: "\n"))
            REPLY:
            """
            let body = header + (reply.isEmpty ? "BROWSER_REPLY_NOT_READY (balasan assistant sesudah bubble user terakhir belum terbaca; jangan kirim ulang, observasi halaman dulu)" : reply)
            return (BrowserDOMEngine.wrapUntrustedPageOutput(
                tab: tab, tabPositionLabel: tabPositionLabel(for: tab), body: body, maxChars: 9000), !replyVerified)

        default:
            return ("Tool browser tidak dikenal: \(name)", true)
        }
    }
}

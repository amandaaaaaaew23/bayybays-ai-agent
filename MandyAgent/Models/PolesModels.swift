import Foundation
import SwiftUI

// MARK: - 1. Konfigurasi Nav Bar Bawah iOS 27++ Liquid Glass (4 Tab Custom Penuh)

enum NavBarPreset: String, Codable, CaseIterable, Identifiable {
    case liquidGlass = "liquidGlass"
    case solid = "solid"
    case minimal = "minimal"
    case floatingSmall = "floatingSmall"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .liquidGlass: return "iOS 27 Liquid Glass"
        case .solid: return "Solid"
        case .minimal: return "Minimal"
        case .floatingSmall: return "Floating Kecil"
        }
    }

    var subtitle: String {
        switch self {
        case .liquidGlass: return "Default · Kapsul blur kaca, highlight tepi, biru Muse"
        case .solid: return "Latar pekat kontras tinggi tanpa transparansi"
        case .minimal: return "Ikon garis bersih tanpa label teks"
        case .floatingSmall: return "Kapsul mikro ekstra ringkas & ringan"
        }
    }
}

struct NavBarConfig: Codable, Equatable {
    var preset: String = NavBarPreset.liquidGlass.rawValue
    var sizePreset: String = "small"          // small | medium | large
    var height: Double = 50                   // 40 ... 72 pt
    var showLabels: Bool = true
    var iconSize: Double = 16.5               // 13 ... 24 pt
    var iconWeight: String = "semibold"       // regular | medium | semibold | bold
    var activeColorHex: String = "#0A84FF"    // Biru kontras tinggi seperti Muse
    var capsuleColorHex: String = "#141824"   // Tint dasar kapsul
    var capsuleOpacity: Double = 0.20         // 0.0 ... 1.0
    var blurStyle: String = "ultraThin"       // none | ultraThin | thin | regular | thick
    var showEdgeHighlight: Bool = true        // Bias tepi kaca specular
    var cornerRadius: Double = 26             // 10 ... 36 pt
    var bottomPadding: Double = 2             // 0 ... 28 pt
    var horizontalMargin: Double = 36         // 12 ... 76 pt
    var indicatorAnimation: String = "spring" // spring | snappy | fade | none
    var hapticsEnabled: Bool = true
    var autoHideOnKeyboard: Bool = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NavBarConfig()
        preset = NavBarPreset(rawValue: (try? c.decodeIfPresent(String.self, forKey: .preset)) ?? "")?.rawValue ?? d.preset // ronde31-navbar-preset-default
        sizePreset = try c.decodeIfPresent(String.self, forKey: .sizePreset) ?? d.sizePreset
        height = c.ronde31Double(forKey: .height, default: d.height, range: 40...72)
        showLabels = try c.decodeIfPresent(Bool.self, forKey: .showLabels) ?? d.showLabels
        iconSize = c.ronde31Double(forKey: .iconSize, default: d.iconSize, range: 12...26)
        iconWeight = try c.decodeIfPresent(String.self, forKey: .iconWeight) ?? d.iconWeight
        activeColorHex = try c.decodeIfPresent(String.self, forKey: .activeColorHex) ?? d.activeColorHex
        capsuleColorHex = try c.decodeIfPresent(String.self, forKey: .capsuleColorHex) ?? d.capsuleColorHex
        capsuleOpacity = c.ronde31Double(forKey: .capsuleOpacity, default: d.capsuleOpacity, range: 0...1)
        blurStyle = try c.decodeIfPresent(String.self, forKey: .blurStyle) ?? d.blurStyle
        showEdgeHighlight = try c.decodeIfPresent(Bool.self, forKey: .showEdgeHighlight) ?? d.showEdgeHighlight
        cornerRadius = c.ronde31Double(forKey: .cornerRadius, default: d.cornerRadius, range: 8...38)
        bottomPadding = c.ronde31Double(forKey: .bottomPadding, default: d.bottomPadding, range: 0...32)
        horizontalMargin = c.ronde31Double(forKey: .horizontalMargin, default: d.horizontalMargin, range: 8...84)
        indicatorAnimation = try c.decodeIfPresent(String.self, forKey: .indicatorAnimation) ?? d.indicatorAnimation
        hapticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? d.hapticsEnabled
        autoHideOnKeyboard = try c.decodeIfPresent(Bool.self, forKey: .autoHideOnKeyboard) ?? d.autoHideOnKeyboard
    }

    var swiftUIIconWeight: Font.Weight {
        switch iconWeight {
        case "regular": return .regular
        case "medium": return .medium
        case "bold": return .bold
        default: return .semibold
        }
    }

    mutating func applySizePreset(_ size: String) {
        sizePreset = size
        switch size {
        case "small":
            height = 50
            iconSize = 16.5
            cornerRadius = 26
            horizontalMargin = 36
        case "medium":
            height = 56
            iconSize = 18.5
            cornerRadius = 28
            horizontalMargin = 24
        case "large":
            height = 64
            iconSize = 21
            cornerRadius = 32
            horizontalMargin = 16
        default:
            break
        }
    }

    mutating func applyPreset(_ kind: NavBarPreset) {
        preset = kind.rawValue
        switch kind {
        case .liquidGlass:
            sizePreset = "small"
            height = 50
            showLabels = true
            iconSize = 16.5
            iconWeight = "semibold"
            activeColorHex = "#0A84FF"
            capsuleColorHex = "#141824"
            capsuleOpacity = 0.20
            blurStyle = "ultraThin"
            showEdgeHighlight = true
            cornerRadius = 26
            bottomPadding = 2
            horizontalMargin = 36
            indicatorAnimation = "spring"
            hapticsEnabled = true
        case .solid:
            sizePreset = "medium"
            height = 56
            showLabels = true
            iconSize = 18
            iconWeight = "semibold"
            activeColorHex = "#2563EB"
            capsuleColorHex = "#151923"
            capsuleOpacity = 0.96
            blurStyle = "none"
            showEdgeHighlight = false
            cornerRadius = 24
            bottomPadding = 2
            horizontalMargin = 22
            indicatorAnimation = "snappy"
            hapticsEnabled = true
        case .minimal:
            sizePreset = "small"
            height = 46
            showLabels = false
            iconSize = 18
            iconWeight = "semibold"
            activeColorHex = "#0A84FF"
            capsuleColorHex = "#141824"
            capsuleOpacity = 0.16
            blurStyle = "ultraThin"
            showEdgeHighlight = true
            cornerRadius = 23
            bottomPadding = 2
            horizontalMargin = 52
            indicatorAnimation = "spring"
            hapticsEnabled = true
        case .floatingSmall:
            sizePreset = "small"
            height = 44
            showLabels = true
            iconSize = 14.5
            iconWeight = "bold"
            activeColorHex = "#0A84FF"
            capsuleColorHex = "#10141F"
            capsuleOpacity = 0.24
            blurStyle = "thin"
            showEdgeHighlight = true
            cornerRadius = 22
            bottomPadding = 2
            horizontalMargin = 48
            indicatorAnimation = "spring"
            hapticsEnabled = true
        }
    }
}

// MARK: - 2. Model Browser Rasa Mises Android (Multi-Tab, History, Bookmark, Download, Userscript, Web3)

struct BrowserTabSnapshotRecord: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var urlString: String
    var title: String
    var isDesktopMode: Bool = false
    var createdAt: Date = Date()
    // ronde31-browser-tab-tolerant-decode
    init(id: UUID = UUID(), urlString: String, title: String, isDesktopMode: Bool = false, createdAt: Date = Date()) {
        self.id = id; self.urlString = urlString; self.title = title
        self.isDesktopMode = isDesktopMode; self.createdAt = createdAt
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        urlString = (try? c.decodeIfPresent(String.self, forKey: .urlString)) ?? nil ?? ""
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil ?? ""
        isDesktopMode = (try? c.decodeIfPresent(Bool.self, forKey: .isDesktopMode)) ?? nil ?? false
        createdAt = c.ronde31Date(forKey: .createdAt, default: Date())
    }
}

struct BrowserHistoryItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var urlString: String
    var visitedAt: Date = Date()
    // ronde31-browser-history-tolerant-decode
    init(id: UUID = UUID(), title: String, urlString: String, visitedAt: Date = Date()) {
        self.id = id; self.title = title; self.urlString = urlString; self.visitedAt = visitedAt
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil ?? ""
        urlString = (try? c.decodeIfPresent(String.self, forKey: .urlString)) ?? nil ?? ""
        visitedAt = c.ronde31Date(forKey: .visitedAt, default: Date())
    }
}

struct BrowserBookmarkItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String
    var urlString: String
    var folder: String = "Utama"
    var createdAt: Date = Date()
    // ronde31-browser-bookmark-tolerant-decode
    init(id: UUID = UUID(), title: String, urlString: String, folder: String = "Utama", createdAt: Date = Date()) {
        self.id = id; self.title = title; self.urlString = urlString; self.folder = folder; self.createdAt = createdAt
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil ?? ""
        urlString = (try? c.decodeIfPresent(String.self, forKey: .urlString)) ?? nil ?? ""
        folder = (try? c.decodeIfPresent(String.self, forKey: .folder)) ?? nil ?? "Utama"
        createdAt = c.ronde31Date(forKey: .createdAt, default: Date())
    }

    static var defaultDAppsAndSites: [BrowserBookmarkItem] {
        [
            BrowserBookmarkItem(title: "DuckDuckGo", urlString: "https://duckduckgo.com", folder: "Utama"),
            BrowserBookmarkItem(title: "GitHub", urlString: "https://github.com", folder: "Dev"),
            BrowserBookmarkItem(title: "GreasyFork Userscripts", urlString: "https://greasyfork.org", folder: "Ekstensi"),
            BrowserBookmarkItem(title: "Uniswap dApp", urlString: "https://app.uniswap.org", folder: "Web3"),
            BrowserBookmarkItem(title: "DefiLlama", urlString: "https://defillama.com", folder: "Web3"),
            BrowserBookmarkItem(title: "Revoke.cash", urlString: "https://revoke.cash", folder: "Web3"),
        ]
    }
}

struct BrowserDownloadItem: Identifiable, Equatable {
    var id: UUID = UUID()
    var fileName: String
    var sourceURL: String
    var progress: Double = 0
    var state: String = "downloading" // downloading | completed | failed | cancelled
    var localPath: String? = nil
    var byteCount: Int64 = 0
    var createdAt: Date = Date()
    var errorNote: String? = nil
}

struct BrowserGMMenuCommand: Identifiable, Equatable {
    var id: String { "\(scriptID)::\(commandID)" }
    let scriptID: String
    let scriptName: String
    let commandID: String
    let title: String
}

struct BrowserUserscript: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var namespace: String
    var version: String
    var summary: String
    var matches: [String]
    var excludes: [String]
    var runAt: String           // document-start | document-end
    var connectDomains: [String] // allowlist @connect untuk GM_xmlhttpRequest
    var code: String
    var enabled: Bool
    var isBuiltIn: Bool

    init(id: String = UUID().uuidString,
         name: String,
         namespace: String = "bays.ai",
         version: String = "1.0.0",
         summary: String = "",
         matches: [String] = ["*://*/*"],
         excludes: [String] = [],
         runAt: String = "document-end",
         connectDomains: [String] = [],
         code: String,
         enabled: Bool = true,
         isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.namespace = namespace
        self.version = version
        self.summary = summary
        self.matches = matches
        self.excludes = excludes
        self.runAt = runAt
        self.connectDomains = connectDomains
        self.code = code
        self.enabled = enabled
        self.isBuiltIn = isBuiltIn
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Userscript"
        namespace = try c.decodeIfPresent(String.self, forKey: .namespace) ?? "bays.ai"
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        matches = try c.decodeIfPresent([String].self, forKey: .matches) ?? []
        excludes = try c.decodeIfPresent([String].self, forKey: .excludes) ?? []
        runAt = try c.decodeIfPresent(String.self, forKey: .runAt) ?? "document-end"
        connectDomains = try c.decodeIfPresent([String].self, forKey: .connectDomains) ?? []
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
    }

    var hasGlobalWildcardMatch: Bool {
        matches.contains { raw in
            let p = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return p == "*" || p == "*://*/*" || p == "<all_urls>" || p == "http*://*/*" || p == "https://*/*" || p == "http://*/*"
        }
    }

    /// Ronde 25: matching terstruktur linear (UserscriptSecurityPolicy),
    /// identik dengan wrapper JS; fallback contains-host lama dihapus.
    func matchesURL(_ url: URL) -> Bool {
        UserscriptSecurityPolicy.scriptMatches(self, url: url)
    }

    func isDomainAllowedForXHR(_ host: String) -> Bool {
        UserscriptSecurityPolicy.connectAllows(connectDomains, host: host,
                                               sameOriginHost: nil)
    }

    /// Parser header standar Tampermonkey / Greasemonkey `// ==UserScript==`
    static func parseFromUserJS(source: String, fallbackName: String = "Custom Userscript") -> BrowserUserscript {
        var name = fallbackName
        var namespace = "user.custom"
        var version = "1.0.0"
        var desc = ""
        var matches: [String] = []
        var excludes: [String] = []
        var runAt = "document-end"
        var connects: [String] = []

        var inHeader = false
        for rawLine in source.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.contains("==UserScript==") { inHeader = true; continue }
            if line.contains("==/UserScript==") { break }
            guard inHeader, line.hasPrefix("//") else { continue }
            let body = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("@") else { continue }
            let parts = body.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            let key = String(parts[0]).lowercased()
            let val = String(parts[1]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "@name", "@name:id":
                if name == fallbackName || key == "@name:id" { name = val }
            case "@namespace": namespace = val
            case "@version": version = val
            case "@description", "@description:id":
                if desc.isEmpty || key == "@description:id" { desc = val }
            case "@match", "@include": matches.append(val)
            case "@exclude": excludes.append(val)
            case "@run-at":
                if val.contains("start") { runAt = "document-start" }
                else { runAt = "document-end" }
            case "@connect": connects.append(val)
            default: break
            }
        }

        return BrowserUserscript(
            name: name,
            namespace: namespace,
            version: version,
            summary: desc.isEmpty ? "Userscript dipasang user" : desc,
            matches: matches,
            excludes: excludes,
            runAt: runAt,
            connectDomains: connects,
            code: source,
            enabled: true,
            isBuiltIn: false
        )
    }

    static var builtInCatalog: [BrowserUserscript] {
        [
            BrowserUserscript(
                id: "builtin.cosmetic-adblock",
                name: "Adblock Kosmetik & Auto-Skip Iklan",
                namespace: "bays.ai.mises",
                version: "1.2.0",
                summary: "Sembunyikan sisa ruang banner iklan & otomatis menekan tombol Skip Ad pada pemutar video.",
                matches: ["*://*/*"],
                runAt: "document-end",
                code: """
                // ==UserScript==
                // @name Adblock Kosmetik & Auto-Skip Iklan
                // @match *://*/*
                // ==/UserScript==
                (function() {
                  GM_addStyle(`
                    .adsbygoogle, ins.adsbygoogle, [id^="div-gpt-ad"], [class*="ad-banner"],
                    [class*="sponsor-box"], iframe[src*="doubleclick.net"], iframe[src*="googlesyndication"] {
                      display: none !important;
                      visibility: hidden !important;
                      height: 0 !important;
                    }
                  `);
                  setInterval(function() {
                    const skipSelectors = [
                      '.ytp-ad-skip-button', '.ytp-ad-skip-button-modern', '.ytp-skip-ad-button',
                      '.ytp-ad-overlay-close-button'
                    ];
                    for (const sel of skipSelectors) {
                      const btn = document.querySelector(sel);
                      if (btn) { btn.click(); }
                    }
                  }, 1500);
                })();
                """,
                enabled: true,
                isBuiltIn: true
            ),
            BrowserUserscript(
                id: "builtin.smart-dark-mode",
                name: "Dark Mode Universal (Smart Invert)",
                namespace: "bays.ai.mises",
                version: "1.1.0",
                summary: "Ubah situs terang menyilaukan menjadi gelap nyaman tanpa merusak warna foto dan video.",
                matches: ["*://*/*"],
                runAt: "document-start",
                code: """
                // ==UserScript==
                // @name Dark Mode Universal
                // @match *://*/*
                // @run-at document-start
                // ==/UserScript==
                (function() {
                  function applyDark() {
                    const bg = getComputedStyle(document.documentElement).backgroundColor;
                    if (document.getElementById('bays-smart-dark')) return;
                    GM_addStyle(`
                      html { filter: invert(0.92) hue-rotate(180deg) !important; background: #111 !important; }
                      img, video, picture, canvas, svg, iframe, [style*="background-image"] {
                        filter: invert(1) hue-rotate(180deg) !important;
                      }
                    `);
                    const marker = document.createElement('meta');
                    marker.id = 'bays-smart-dark';
                    (document.head || document.documentElement).appendChild(marker);
                  }
                  applyDark();
                  GM_registerMenuCommand('Toggle Dark Mode Halaman Ini', function() {
                    const html = document.documentElement;
                    html.style.filter = html.style.filter ? '' : 'invert(0.92) hue-rotate(180deg)';
                  });
                })();
                """,
                enabled: false,
                isBuiltIn: true
            ),
            BrowserUserscript(
                id: "builtin.force-select-copy",
                name: "Buka Kunci Copy & Seleksi Teks",
                namespace: "bays.ai.mises",
                version: "1.0.0",
                summary: "Aktifkan seleksi teks dan salin pada situs yang memblokir copy/contextmenu.",
                matches: ["*://*/*"],
                runAt: "document-end",
                code: """
                // ==UserScript==
                // @name Buka Kunci Copy & Seleksi Teks
                // @match *://*/*
                // ==/UserScript==
                (function() {
                  GM_addStyle('* { -webkit-user-select: text !important; user-select: text !important; }');
                  ['copy', 'cut', 'selectstart', 'contextmenu'].forEach(function(ev) {
                    window.addEventListener(ev, function(e) { e.stopPropagation(); }, true);
                  });
                })();
                """,
                enabled: true,
                isBuiltIn: true
            ),
            BrowserUserscript(
                id: "builtin.web3-drainer-guard",
                name: "Web3 Anti-Phishing & Drainer Guard",
                namespace: "bays.ai.mises",
                version: "1.0.0",
                summary: "Peringatan dini saat situs mencurigakan memakai punycode atau meminta tanda tangan berisiko.",
                matches: ["*://*/*"],
                runAt: "document-end",
                code: """
                // ==UserScript==
                // @name Web3 Anti-Phishing & Drainer Guard
                // @match *://*/*
                // ==/UserScript==
                (function() {
                  const host = (location.hostname || '').toLowerCase();
                  if (host.startsWith('xn--')) {
                    const warn = document.createElement('div');
                    warn.textContent = '⚠️ Peringatan bays.Ai: Domain ini memakai Punycode (' + host + '). Waspada phishing Web3!';
                    warn.style.cssText = 'position:fixed;top:0;left:0;right:0;z-index:2147483647;background:#dc2626;color:#fff;padding:10px 14px;font:600 12px -apple-system,sans-serif;text-align:center;';
                    document.body && document.body.appendChild(warn);
                  }
                })();
                """,
                enabled: true,
                isBuiltIn: true
            ),
            BrowserUserscript(
                id: "builtin.media-extractor",
                name: "Ekstraktor Link Video & Media",
                namespace: "bays.ai.mises",
                version: "1.0.0",
                summary: "Tambahkan perintah di menu Puzzle untuk menyalin URL sumber <video> / .mp4 / .m3u8 di halaman.",
                matches: ["*://*/*"],
                runAt: "document-end",
                code: """
                // ==UserScript==
                // @name Ekstraktor Link Video & Media
                // @match *://*/*
                // ==/UserScript==
                (function() {
                  GM_registerMenuCommand('Salin Link Video / Media di Halaman', function() {
                    const urls = new Set();
                    document.querySelectorAll('video, video source, audio source').forEach(function(el) {
                      if (el.src && !el.src.startsWith('blob:')) urls.add(el.src);
                      if (el.currentSrc && !el.currentSrc.startsWith('blob:')) urls.add(el.currentSrc);
                    });
                    const list = Array.from(urls);
                    if (list.length === 0) {
                      alert('Tidak ditemukan URL video/media langsung (mungkin memakai stream blob/DRM). Kamu bisa mengirim URL halaman ini ke yt-dlp di PC Ubuntu.');
                    } else {
                      GM_setClipboard(list.join('\\n'));
                      alert('Berhasil menyalin ' + list.length + ' URL media ke clipboard!');
                    }
                  });
                })();
                """,
                enabled: true,
                isBuiltIn: true
            ),
        ]
    }
}

// MARK: - 3. Web3 Wallet Injector (EIP-1193 + EIP-6963 Native Bridge)

struct Web3ChainConfig: Identifiable, Codable, Equatable {
    var id: String { chainIdHex }
    var chainIdHex: String
    var chainDecimal: Int
    var name: String
    var symbol: String
    var rpcURL: String
    var explorerURL: String
    // ronde31-web3chain-tolerant-decode-clamp
    init(chainIdHex: String, chainDecimal: Int, name: String, symbol: String, rpcURL: String, explorerURL: String) {
        self.chainIdHex = chainIdHex; self.chainDecimal = chainDecimal; self.name = name
        self.symbol = symbol; self.rpcURL = rpcURL; self.explorerURL = explorerURL
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chainIdHex = (try? c.decodeIfPresent(String.self, forKey: .chainIdHex)) ?? nil ?? "0x1"
        chainDecimal = c.ronde31Int(forKey: .chainDecimal, default: 1, range: 0...100000000)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? ""
        symbol = (try? c.decodeIfPresent(String.self, forKey: .symbol)) ?? nil ?? ""
        rpcURL = (try? c.decodeIfPresent(String.self, forKey: .rpcURL)) ?? nil ?? ""
        explorerURL = (try? c.decodeIfPresent(String.self, forKey: .explorerURL)) ?? nil ?? ""
    }

    static let presets: [Web3ChainConfig] = [
        Web3ChainConfig(chainIdHex: "0x1", chainDecimal: 1, name: "Ethereum Mainnet", symbol: "ETH", rpcURL: "https://cloudflare-eth.com", explorerURL: "https://etherscan.io"),
        Web3ChainConfig(chainIdHex: "0xa4b1", chainDecimal: 42161, name: "Arbitrum One", symbol: "ETH", rpcURL: "https://arb1.arbitrum.io/rpc", explorerURL: "https://arbiscan.io"),
        Web3ChainConfig(chainIdHex: "0x2105", chainDecimal: 8453, name: "Base", symbol: "ETH", rpcURL: "https://mainnet.base.org", explorerURL: "https://basescan.org"),
        Web3ChainConfig(chainIdHex: "0xa", chainDecimal: 10, name: "Optimism", symbol: "ETH", rpcURL: "https://mainnet.optimism.io", explorerURL: "https://optimistic.etherscan.io"),
        Web3ChainConfig(chainIdHex: "0x89", chainDecimal: 137, name: "Polygon", symbol: "POL", rpcURL: "https://polygon-rpc.com", explorerURL: "https://polygonscan.com"),
        Web3ChainConfig(chainIdHex: "0x38", chainDecimal: 56, name: "BNB Smart Chain", symbol: "BNB", rpcURL: "https://bsc-dataseed.binance.org", explorerURL: "https://bscscan.com"),
        Web3ChainConfig(chainIdHex: "0xaa36a7", chainDecimal: 11155111, name: "Sepolia Testnet", symbol: "SEP", rpcURL: "https://rpc.sepolia.org", explorerURL: "https://sepolia.etherscan.io"),
    ]
}

struct Web3WalletConfig: Codable, Equatable {
    var enabled: Bool = true
    var address: String = ""
    var activeChainHex: String = "0x1"
    var customRPCByChain: [String: String] = [:]
    var autoAnnounceEIP6963: Bool = true
    var simulateMetaMaskFlag: Bool = true
    /// Opsional URL Selkies / Neko Remote Chromium di PC Ubuntu via Tailscale untuk ekstensi Chrome 100% asli
    var misesCloudURL: String = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Web3WalletConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? d.address
        activeChainHex = try c.decodeIfPresent(String.self, forKey: .activeChainHex) ?? d.activeChainHex
        customRPCByChain = try c.decodeIfPresent([String: String].self, forKey: .customRPCByChain) ?? [:]
        autoAnnounceEIP6963 = try c.decodeIfPresent(Bool.self, forKey: .autoAnnounceEIP6963) ?? d.autoAnnounceEIP6963
        simulateMetaMaskFlag = try c.decodeIfPresent(Bool.self, forKey: .simulateMetaMaskFlag) ?? d.simulateMetaMaskFlag
        misesCloudURL = try c.decodeIfPresent(String.self, forKey: .misesCloudURL) ?? d.misesCloudURL
    }

    var activeChain: Web3ChainConfig {
        Web3ChainConfig.presets.first(where: { $0.chainIdHex.lowercased() == activeChainHex.lowercased() })
            ?? Web3ChainConfig.presets[0]
    }

    func rpcEndpoint(for chainHex: String? = nil) -> String {
        let hex = (chainHex ?? activeChainHex).lowercased()
        if let custom = customRPCByChain[hex], !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // RONDE33_C17_WEB3_RPC_VALIDATE: custom RPC tak valid
            // (scheme/bucket reserved/userinfo/http publik) jatuh ke
            // preset, tidak pernah dipakai apa adanya.
            let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
            if let u = URL(string: trimmed),
               let scheme = u.scheme?.lowercased(),
               let host = u.host, !host.isEmpty,
               u.user == nil, u.password == nil,
               ModelEndpointPolicy.classifyHost(host) != .specialReserved,
               scheme == "https"
                || (scheme == "http"
                    && ModelEndpointPolicy.classifyHost(host) != .publicInternet) {
                return trimmed
            }
        }
        return Web3ChainConfig.presets.first(where: { $0.chainIdHex.lowercased() == hex })?.rpcURL ?? "https://cloudflare-eth.com"
    }
}

struct Web3PendingRequest: Identifiable {
    let id = UUID()
    let origin: String
    let method: String
    let paramsPreview: String
    let createdAt = Date()
}

// MARK: - 4. AI Browser Operator & Ambil Alih (Muse-Style)

enum BrowserControlMode: String, Codable, Equatable {
    case userIdle = "userIdle"
    case agentWorking = "agentWorking"
    case userTakeover = "userTakeover"
}

struct BrowserAgentActionLog: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var timestamp: Date = Date()
    var toolName: String
    var summary: String
    var urlString: String
    var succeeded: Bool
    // ronde31-browser-actionlog-tolerant-decode
    init(id: UUID = UUID(), timestamp: Date = Date(), toolName: String, summary: String, urlString: String, succeeded: Bool) {
        self.id = id; self.timestamp = timestamp; self.toolName = toolName
        self.summary = summary; self.urlString = urlString; self.succeeded = succeeded
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        timestamp = c.ronde31Date(forKey: .timestamp, default: Date())
        toolName = (try? c.decodeIfPresent(String.self, forKey: .toolName)) ?? nil ?? ""
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? nil ?? ""
        urlString = (try? c.decodeIfPresent(String.self, forKey: .urlString)) ?? nil ?? ""
        succeeded = (try? c.decodeIfPresent(Bool.self, forKey: .succeeded)) ?? nil ?? false
    }
}

// MARK: - 5. Pemeta Error Manusiawi & Toast/Undo Global (neon-ux.txt)

struct HumanErrorInfo: Equatable {
    var title: String
    var message: String
    var needsAPIKey: Bool = false
    var suggestFreeMode: Bool = false
    var canRetry: Bool = true
}

enum HumanErrorMapper {
    static func map(_ error: Error, isFreeMode: Bool) -> HumanErrorInfo {
        if let llm = error as? LLMError {
            if let code = llm.statusCode {
                switch code {
                case 401, 403:
                    return HumanErrorInfo(
                        title: isFreeMode ? "Gateway Menolak Akses (\(code))" : "API Key Tidak Valid atau Kosong",
                        message: isFreeMode
                            ? "Gateway gratis sedang membatasi akses. Kamu bisa beralih model gratis lain atau memasang Free-Key pribadi."
                            : "Provider menolak kunci API yang terpasang (HTTP \(code)). Periksa API key di Keychain atau beralih ke Mode Gratis.",
                        needsAPIKey: !isFreeMode,
                        suggestFreeMode: !isFreeMode,
                        canRetry: true
                    )
                case 404:
                    return HumanErrorInfo(
                        title: "Model atau Endpoint Tidak Ditemukan",
                        message: "Nama model atau Base URL tidak dikenali oleh provider (HTTP 404). Cek ejaan model di pengaturan provider.",
                        needsAPIKey: false,
                        suggestFreeMode: !isFreeMode,
                        canRetry: true
                    )
                case 429:
                    let waitInfo = llm.retryAfterSeconds.map { " Tunggu sekitar \($0) detik." } ?? ""
                    return HumanErrorInfo(
                        title: "Batas Permintaan Tercapai (Rate Limit)",
                        message: "Server model sedang sibuk atau kuota menit ini penuh.\(waitInfo) Coba lagi sebentar atau pilih model cadangan.",
                        needsAPIKey: false,
                        suggestFreeMode: !isFreeMode,
                        canRetry: true
                    )
                case 500...599:
                    return HumanErrorInfo(
                        title: "Server Penyedia AI Sedang Gangguan",
                        message: "Layanan AI mengalami kendala internal (HTTP \(code)). Pesanmu aman, silakan tekan Coba Lagi.",
                        needsAPIKey: false,
                        suggestFreeMode: !isFreeMode,
                        canRetry: true
                    )
                default:
                    break
                }
            }
            let lower = llm.message.lowercased()
            if lower.contains("401") || lower.contains("unauthorized") || lower.contains("invalid api key") || lower.contains("api_key") {
                return HumanErrorInfo(
                    title: "Perlu API Key yang Valid",
                    message: "Kunci API belum sesuai atau kedaluwarsa. Pasang API key baru atau gunakan Mode Gratis.",
                    needsAPIKey: true,
                    suggestFreeMode: !isFreeMode,
                    canRetry: true
                )
            }
        }

        if let urlErr = error as? URLError {
            switch urlErr.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return HumanErrorInfo(
                    title: "Koneksi Internet Terputus",
                    message: "iPhone sedang tidak terhubung ke jaringan. Periksa Wi-Fi/seluler lalu tekan Coba Lagi.",
                    canRetry: true
                )
            case .timedOut:
                return HumanErrorInfo(
                    title: "Waktu Tunggu Habis (Timeout)",
                    message: "Server terlalu lama merespons. Coba ulangi atau pilih model yang lebih cepat.",
                    suggestFreeMode: false,
                    canRetry: true
                )
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
                return HumanErrorInfo(
                    title: "Server Tidak Dapat Dihubungi",
                    message: "Gagal tersambung ke alamat server. Pastikan Base URL benar dan sinyal stabil.",
                    canRetry: true
                )
            default:
                break
            }
        }

        return HumanErrorInfo(
            title: "Permintaan Belum Berhasil",
            message: isFreeMode
                ? "Semua jalur model gratis sedang padat. Coba ulangi sebentar atau pilih model lain di bagian atas."
                : "Terjadi kendala saat menghubungi model (\(error.localizedDescription)). Kamu bisa mencoba lagi atau ganti model.",
            needsAPIKey: false,
            suggestFreeMode: !isFreeMode,
            canRetry: true
        )
    }
}

struct ToastNotice: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var icon: String = "checkmark.circle.fill"
    var isError: Bool = false
    var canUndo: Bool = false
}

// MARK: - 6. Model Log Aktivitas Persisten (Halaman Aktivitas Ala Muse)

enum AgentActivityKind: String, Codable, CaseIterable, Identifiable {
    case plan = "plan"
    case reasoning = "reasoning"
    case tool = "tool"
    case browser = "browser"
    case appControl = "app_control"
    case terminal = "terminal"
    case pcVM = "pc_vm"
    case jobs = "jobs"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .plan: return "Rencana"
        case .reasoning: return "Penalaran"
        case .tool: return "Tool"
        case .browser: return "Browser"
        case .appControl: return "Kontrol App"
        case .terminal: return "Terminal"
        case .pcVM: return "PC & VM"
        case .jobs: return "Jobs"
        }
    }

    var icon: String {
        switch self {
        case .plan: return "checklist"
        case .reasoning: return "brain"
        case .tool: return "wrench.and.screwdriver"
        case .browser: return "globe"
        case .appControl: return "slider.horizontal.3"
        case .terminal: return "terminal"
        case .pcVM: return "desktopcomputer"
        case .jobs: return "clock.badge.checkmark"
        }
    }

    var tintColor: Color {
        switch self {
        case .plan: return ColorHex.color("#0A84FF")
        case .reasoning: return ColorHex.color("#0A84FF")
        case .tool: return .teal
        case .browser: return ColorHex.color("#0A84FF")
        case .appControl: return .purple
        case .terminal: return .green
        case .pcVM: return .indigo
        case .jobs: return .orange
        }
    }
}

struct AgentActivityItem: Identifiable, Codable, Equatable {
    var id: String
    var kind: AgentActivityKind
    var title: String
    var summary: String
    var detailText: String
    var argumentsText: String
    var timestamp: Date
    var status: String              // running | done | error | denied
    var chatID: UUID?
    var chatTitle: String
    var modelName: String
    var durationMs: Int?

    init(
        id: String = UUID().uuidString,
        kind: AgentActivityKind,
        title: String,
        summary: String,
        detailText: String,
        argumentsText: String = "",
        timestamp: Date = Date(),
        status: String = "done",
        chatID: UUID? = nil,
        chatTitle: String = "",
        modelName: String = "",
        durationMs: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.summary = summary
        self.detailText = detailText
        self.argumentsText = argumentsText
        self.timestamp = timestamp
        self.status = status
        self.chatID = chatID
        self.chatTitle = chatTitle
        self.modelName = modelName
        self.durationMs = durationMs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        kind = c.ronde31Enum(AgentActivityKind.self, forKey: .kind, default: .tool)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Aktivitas"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        detailText = try c.decodeIfPresent(String.self, forKey: .detailText) ?? ""
        argumentsText = try c.decodeIfPresent(String.self, forKey: .argumentsText) ?? ""
        timestamp = c.ronde31Date(forKey: .timestamp, default: Date())
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "done"
        chatID = try c.decodeIfPresent(UUID.self, forKey: .chatID)
        chatTitle = try c.decodeIfPresent(String.self, forKey: .chatTitle) ?? ""
        modelName = try c.decodeIfPresent(String.self, forKey: .modelName) ?? ""
        durationMs = c.ronde31OptionalInt(forKey: .durationMs, range: 0...86400000)
    }
}

import Foundation
import JavaScriptCore
import CryptoKit

struct JSEvalResult {
    var output: String
    var logs: [String]
    var isError: Bool
}

/// Mesin JavaScriptCore untuk Custom JS Tools, tool js_eval, dan REPL Terminal mode js>.
final class JSRuntimeEngine {
    static let shared = JSRuntimeEngine()

    // RONDE133_JS_RESTORE_GATE: JS tool/plugin/REPL adalah
    // permukaan eksternal sejajar MCP ronde129/Remote ronde130/
    // Shortcut ronde131/PC ronde132, tetapi sebelumnya tanpa
    // fence: evaluateIsolated/evaluateREPL jalan di tengah
    // restore (termasuk jalur UI tes tool + Terminal REPL yang
    // melewati gate tool agent), http.* bisa POST keluar atas
    // intent dunia lama, dan generasi fs ditangkap SAAT operasi
    // sehingga JS pra-restore yang memanggil fs.write sesudah
    // bump generasi lolos mutate ke workspace hasil restore
    // (fs.read hasil restore lalu http.post = eksfiltrasi).
    // Konteks REPL persisten (variabel/secret) menyeberang swap.
    // Gate = fence + jurnal bundle + artefak staging/rollback/
    // jurnal Drive (gate recovery ronde51, sama ronde132);
    // generasi diikat di pintu evaluate, bukan per operasi.
    static var restoreBlocked133: Bool {
        PersistenceStore.launchRecoveryPending51
    }
    static func restoreCrossed133(generation: Int) -> Bool {
        restoreBlocked133
            || PersistenceStore.currentRestoreGeneration != generation
    }
    static func restoreHeldResult133() -> JSEvalResult {
        JSEvalResult(
            output: "Error: RESTORE_IN_PROGRESS_RONDE133: restore berjalan; eksekusi JS ditahan, kirim ulang sesudah restore selesai.",
            logs: [], isError: true)
    }
    /// RONDE133_JS_RESTORE_GATE: konteks REPL pra-restore
    /// (variabel/secret dunia lama) tidak menyeberang swap.
    func purgeForRestore133() { resetREPL() }

    // Ronde 26: var agar antrean macet (infinite loop) bisa ditinggalkan
    // dan REPL lanjut di antrean+konteks baru.
    private var replQueue = DispatchQueue(label: "com.bayybays.mandyagent.jsrepl")
    private var replContext: JSContext?
    // RONDE54_REPL_ACTIVE_ABANDONED: hitungan worker ditinggalkan yang
    // MASIH jalan (turun saat zombie selesai), bukan kumulatif;
    // replQueue/replContext/replGeneration54 hanya diakses di bawah
    // stuckLock (dulu data race lintas thread).
    private var abandonedREPLWorkers = 0
    private var replGeneration54 = 0
    private let stuckLock = NSLock()
    private var activeStuckWorkers = 0

    private init() {}

    func resetREPL() {
        stuckLock.lock()
        replGeneration54 += 1
        replContext = nil
        let queue = replQueue
        stuckLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            self.stuckLock.lock()
            self.replContext = nil
            self.stuckLock.unlock()
        }
    }

    /// Ronde 26: sesudah timeout REPL, antrean lama mungkin macet di
    /// evaluateScript selamanya; tinggalkan + konteks baru. Cap 2 worker
    /// macet agar infinite loop berulang tidak membocorkan thread.
    private func recoverREPLAfterTimeout() {
        // RONDE54_REPL_ACTIVE_ABANDONED: selalu ganti antrean+konteks
        // (antrean baru murah); cap ditegakkan di evaluateREPL dari
        // hitungan aktif, dan hitungan turun saat zombie selesai.
        stuckLock.lock()
        abandonedREPLWorkers += 1
        replGeneration54 += 1
        replQueue = DispatchQueue(label: "com.bayybays.mandyagent.jsrepl")
        replContext = nil
        stuckLock.unlock()
    }

    private func replZombieFinished54() {
        stuckLock.lock()
        abandonedREPLWorkers = max(0, abandonedREPLWorkers - 1)
        stuckLock.unlock()
    }

    /// Evaluasi kode JS sekali jalan (terisolasi) untuk js_eval atau CustomJSTool.
    func evaluateIsolated(
        code: String,
        argumentsJSON: String? = nil,
        timeoutSeconds: Double = 8,
        outputLimit: Int = 32_000,
        blockPrivateHosts: Bool = true,
        maxFetchKB: Int = 512,
        requireOutput: Bool = false,
        readOnlyBridge: Bool = false,
        permissions: MarketplacePermissionManifest? = nil
    ) async -> JSEvalResult {
        // RONDE133_JS_RESTORE_GATE: tolak terang sebelum slot
        // worker dipakai; generasi diikat di sini untuk bridge
        // fs/http + penahanan hasil in-flight.
        guard !Self.restoreBlocked133 else {
            return Self.restoreHeldResult133()
        }
        let generation133 = PersistenceStore.currentRestoreGeneration
        // RONDE44_JS_SLOT_RESERVATION: reservasi slot atomik sebelum
        // jalan; cap = konkuren+macet total 2, tidak bisa ditembus
        // panggilan konkuren yang belum timeout.
        stuckLock.lock()
        let currentStuck = activeStuckWorkers
        if currentStuck < 2 { activeStuckWorkers += 1 }
        stuckLock.unlock()
        if currentStuck >= 2 {
            return JSEvalResult(
                output: "Error: Terlalu banyak worker JS yang macet karena infinite loop sebelumnya.",
                logs: [],
                isError: true
            )
        }

        let effectiveTimeout = min(max(timeoutSeconds, 1), 30)
        let deadline = Date().addingTimeInterval(effectiveTimeout)

        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var finished = false
            var countedAsStuck = false
            var result: JSEvalResult?
        }
        let box = Box()

        return await withCheckedContinuation { (continuation: CheckedContinuation<JSEvalResult, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let rawRes133 = Self.runInFreshContext(
                    generation133: generation133,
                    code: code,
                    argumentsJSON: argumentsJSON,
                    deadline: deadline,
                    outputLimit: outputLimit,
                    blockPrivateHosts: blockPrivateHosts,
                    maxFetchKB: maxFetchKB,
                    requireOutput: requireOutput,
                    readOnlyBridge: readOnlyBridge,
                    permissions: permissions
                )
                // RONDE133_JS_RESTORE_GATE: hasil/log yang
                // menyeberang swap ditahan, bukan diterima
                // sebagai dunia hasil restore.
                let res = Self.restoreCrossed133(generation: generation133)
                    ? Self.restoreHeldResult133() : rawRes133
                var shouldResume = false
                var wasStuck = false
                box.lock.lock()
                if !box.finished {
                    box.finished = true
                    box.result = res
                    shouldResume = true
                } else {
                    wasStuck = box.countedAsStuck
                }
                box.lock.unlock()

                if wasStuck || shouldResume {
                    // Lepas reservasi RONDE44 (selesai normal maupun
                    // zombie yang akhirnya berhenti).
                    self.stuckLock.lock()
                    self.activeStuckWorkers = max(0, self.activeStuckWorkers - 1)
                    self.stuckLock.unlock()
                }
                if shouldResume {
                    continuation.resume(returning: res)
                }
            }

            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + effectiveTimeout) {
                var timedOutNow = false
                box.lock.lock()
                if !box.finished {
                    box.finished = true
                    box.countedAsStuck = true
                    timedOutNow = true
                }
                box.lock.unlock()

                if timedOutNow {
                    // Slot reservasi RONDE44 tetap terpegang sebagai
                    // hitungan macet sampai worker benar-benar berhenti.
                    continuation.resume(returning: JSEvalResult(
                        output: "Error: Eksekusi JavaScript melewati batas waktu (\(Int(effectiveTimeout)) detik).",
                        logs: [],
                        isError: true
                    ))
                }
            }
        }
    }

    /// Evaluasi pada konteks REPL persisten untuk tab Terminal mode js>.
    func evaluateREPL(
        code: String,
        timeoutSeconds: Double = 8,
        outputLimit: Int = 32_000,
        blockPrivateHosts: Bool = true
    ) async -> JSEvalResult {
        // RONDE133_JS_RESTORE_GATE: REPL Terminal sejajar
        // evaluateIsolated; konteks lama sudah di-purge saat
        // jurnal/reload, pintu ini menahan yang mulai di fence.
        guard !Self.restoreBlocked133 else {
            return Self.restoreHeldResult133()
        }
        let generation133 = PersistenceStore.currentRestoreGeneration
        let effectiveTimeout = min(max(timeoutSeconds, 1), 20)
        let deadline = Date().addingTimeInterval(effectiveTimeout)
        stuckLock.lock()
        let abandoned = abandonedREPLWorkers
        stuckLock.unlock()
        if abandoned > 2 {
            return JSEvalResult(
                output: "Error: Terlalu banyak worker REPL JS macet karena infinite loop sebelumnya; mulai ulang aplikasi.",
                logs: [], isError: true)
        }

        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var finished = false
            var started = false // RONDE44_REPL_STARTED_FLAG
            var workerDone54 = false
            var countedAbandoned54 = false
        }
        let box = Box()
        stuckLock.lock()
        let queue54 = replQueue
        let generation54 = replGeneration54
        stuckLock.unlock()

        return await withCheckedContinuation { (continuation: CheckedContinuation<JSEvalResult, Never>) in
            queue54.async { [weak self] in
                // RONDE44_REPL_STARTED_FLAG: timeout saat masih antre
                // tidak mengeksekusi kode dan tidak menghitung worker
                // macet; hanya yang benar-benar mulai yang di-recover.
                box.lock.lock()
                if box.finished { box.lock.unlock(); return }
                box.started = true
                box.lock.unlock()
                guard let self else {
                    box.lock.lock()
                    let done = box.finished
                    box.finished = true
                    box.lock.unlock()
                    if !done {
                        continuation.resume(returning: JSEvalResult(output: "REPL tidak tersedia.", logs: [], isError: true))
                    }
                    return
                }
                let logCollector = LogCollector(limit: outputLimit, deadline: deadline)
                let ctx: JSContext
                self.stuckLock.lock()
                let existing54 = self.replContext
                self.stuckLock.unlock()
                if let existing = existing54 {
                    ctx = existing
                } else {
                    guard let created = JSContext() else {
                        box.lock.lock()
                        let done = box.finished
                        box.finished = true
                        box.lock.unlock()
                        if !done {
                            continuation.resume(returning: JSEvalResult(
                                output: "JS_CONTEXT_ALLOC_FAILED: konteks JavaScript tidak bisa dibuat.",
                                logs: [], isError: true))
                        }
                        return
                    }
                    Self.installBridge(into: created, collector: logCollector,
                                       generation133: generation133,
                                       blockPrivateHosts: blockPrivateHosts, maxFetchKB: 512)
                    // RONDE54_REPL_ACTIVE_ABANDONED: simpan hanya bila
                    // generasi belum diganti recover/reset.
                    self.stuckLock.lock()
                    if self.replGeneration54 == generation54 {
                        self.replContext = created
                    }
                    self.stuckLock.unlock()
                    ctx = created
                }
                // Perbarui bridge collector dengan deadline baru
                Self.updateCollector(in: ctx, collector: logCollector,
                                     generation133: generation133,
                                     blockPrivateHosts: blockPrivateHosts, maxFetchKB: 512)

                var jsException: String?
                ctx.exceptionHandler = { _, exc in
                    jsException = Self.boundedExceptionText(exc)
                }

                // RONDE133_JS_RESTORE_GATE: antrean pra-restore
                // yang baru jalan di tengah/sesudah swap tidak
                // mengeksekusi kode sama sekali; yang menyeberang
                // saat jalan hasilnya ditahan (bridge fs/http
                // sudah digate generasi terikat).
                let res: JSEvalResult
                if Self.restoreCrossed133(generation: generation133) {
                    res = Self.restoreHeldResult133()
                } else {
                    let val = ctx.evaluateScript(code)
                    let formatted133 = Self.formatOutput(
                        value: val, exception: jsException,
                        logs: logCollector.logs, limit: outputLimit)
                    res = Self.restoreCrossed133(generation: generation133)
                        ? Self.restoreHeldResult133() : formatted133
                }

                box.lock.lock()
                let shouldResume = !box.finished
                let wasCounted54 = box.countedAbandoned54
                box.finished = true
                box.workerDone54 = true
                box.lock.unlock()
                if wasCounted54 { self.replZombieFinished54() }
                if shouldResume {
                    continuation.resume(returning: res)
                }
            }

            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + effectiveTimeout) { [weak self] in
                box.lock.lock()
                let shouldTimeout = !box.finished
                let wasStarted44 = box.started
                box.finished = true
                box.lock.unlock()
                if shouldTimeout {
                    // Ronde 26 + RONDE44: hanya worker yang sudah mulai
                    // yang ditinggalkan; antrean belum mulai tidak
                    // menaikkan abandonedREPLWorkers (anti brick REPL).
                    if wasStarted44 {
                        self?.recoverREPLAfterTimeout()
                        // RONDE54_REPL_ACTIVE_ABANDONED: zombie yang
                        // sudah selesai di sela timeout langsung
                        // dilepas; yang belum ditandai agar completion
                        // worker yang melepas hitungannya.
                        box.lock.lock()
                        let alreadyDone54 = box.workerDone54
                        if !alreadyDone54 { box.countedAbandoned54 = true }
                        box.lock.unlock()
                        if alreadyDone54 { self?.replZombieFinished54() }
                    }
                    continuation.resume(returning: JSEvalResult(
                        output: "Error: Evaluasi JS REPL timeout (\(Int(effectiveTimeout)) detik). Konteks REPL direset.",
                        logs: [],
                        isError: true
                    ))
                }
            }
        }
    }

    // MARK: - Internal JSC Runner & Bridge

    private final class LogCollector {
        var logs: [String] = []
        var totalChars = 0
        var truncated = false
        let limit: Int
        let deadline: Date

        init(limit: Int, deadline: Date) {
            // Ronde 27: console total <=65536 byte, <=200 baris,
            // atau limit pemanggil yang lebih kecil.
            self.limit = min(max(limit, 0), 65_536)
            self.deadline = deadline
        }

        func append(_ line: String) {
            // Baris berlebih dibuang O(1) sesudah cap/flag terpotong.
            guard !truncated, logs.count < 200, totalChars < limit else {
                if !truncated {
                    truncated = true
                    if logs.count < 200 { logs.append("…[TRUNCATED]") }
                }
                return
            }
            let remaining = limit - totalChars
            if line.utf8.count > remaining { truncated = true }
            let clipped = String(line.prefix(max(remaining, 0)))
            logs.append(clipped)
            totalChars += clipped.utf8.count + 1
            if truncated, logs.count < 200 {
                logs.append("…[TRUNCATED]")
            }
        }
    }

    private static func runInFreshContext(
        generation133: Int, // RONDE133_JS_RESTORE_GATE
        code: String,
        argumentsJSON: String?,
        deadline: Date,
        outputLimit: Int,
        blockPrivateHosts: Bool,
        maxFetchKB: Int,
        requireOutput: Bool = false,
        readOnlyBridge: Bool = false,
        permissions: MarketplacePermissionManifest? = nil
    ) -> JSEvalResult {
        guard let ctx = JSContext() else {
            return JSEvalResult(output: "Error: Gagal membuat JSContext.", logs: [], isError: true)
        }
        let collector = LogCollector(limit: outputLimit, deadline: deadline)
        installBridge(into: ctx, collector: collector,
                      generation133: generation133,
                      blockPrivateHosts: blockPrivateHosts, maxFetchKB: maxFetchKB,
                      readOnlyBridge: readOnlyBridge, permissions: permissions)

        var jsException: String?
        ctx.exceptionHandler = { _, exc in
            jsException = Self.boundedExceptionText(exc)
        }

        let cleanCode = JSToolSanitizer.sanitize(code)
        let scriptToRun: String
        if let argsRaw = argumentsJSON {
            // Ronde 30 (C1): argumentsJSON TIDAK pernah diinterpolasi
            // mentah sebagai kode JS (injeksi keluar kurung ke bridge
            // fs/http). Parse di Swift, wajib object, lalu re-serialize
            // kanonik; yang masuk script hanya JSON hasil serializer.
            guard let safeArgs = canonicalArgumentsJSON(argsRaw) else {
                return JSEvalResult(
                    output: "Error: argumen tool JS harus JSON object yang valid.",
                    logs: collector.logs, isError: true)
            }
            // Bila kode mengembalikan fungsi (export default/module.exports),
            // panggil fungsi itu dengan args agar output wajib kembali.
            scriptToRun = """
            (function(args) {
                const __result = (function() {
                \(cleanCode)
                })();
                return (typeof __result === 'function') ? __result(args) : __result;
            })(\(safeArgs))
            """
        } else {
            // Jika kode memakai 'return ...' di level atas, bungkus IIFE; jika ekspresi biasa, jalankan langsung
            if cleanCode.contains("return ") {
                scriptToRun = "(function() {\n\(cleanCode)\n})()"
            } else {
                scriptToRun = cleanCode
            }
        }

        let val = ctx.evaluateScript(scriptToRun)
        let formatted = formatOutput(value: val, exception: jsException, logs: collector.logs, limit: outputLimit)
        if requireOutput && !formatted.isError
            && formatted.output.trimmingCharacters(in: .whitespacesAndNewlines) == "(selesai tanpa output)" {
            return JSEvalResult(
                output: "Error: tool JS selesai TANPA output. Wajib return nilai. Template benar:\n" + JSToolSanitizer.templateExample,
                logs: formatted.logs, isError: true)
        }
        return formatted
    }

    /// Ronde 30 (C1): parse + re-serialize kanonik argumen tool JS.
    /// Kosong = object kosong; bukan object / JSON rusak = nil (error,
    /// script tidak dijalankan). Kunci terurut agar hasil deterministik.
    private static func canonicalArgumentsJSON(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "{}" }
        guard trimmed.utf8.count <= 1_048_576,
              // ronde30: parse lewat CappedJSON (invarian ronde17:
              // parse JSON mentah hanya di JSONDepthGuard, kedalaman
              // argumen ikut ter-cap).
              let obj = try? CappedJSON.parseObject(with: Data(trimmed.utf8)),
              let dict = obj as? [String: Any],
              JSONSerialization.isValidJSONObject(dict),
              let data = try? SafeJSON103.data(
                  withJSONObject: dict, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }

    private static func formatOutput(value: JSValue?, exception: String?, logs: [String], limit: Int) -> JSEvalResult {
        // Ronde 27: budget hasil = min(limit pemanggil, 262144 byte);
        // pemotongan terjadi di dalam JS sebelum materialisasi/bridge.
        let budget = min(max(limit, 0), 262_144)
        let logText = boundedJoinLogs(logs, limit: budget)
        if let exception {
            let excText = String(exception.prefix(min(budget, 8192)))
            let combined = logText.isEmpty ? "JS Error: \(excText)"
                : logText + "\nJS Error: \(excText)"
            return JSEvalResult(output: String(combined.prefix(budget)), logs: logs, isError: true)
        }
        let remaining = max(0, budget - logText.utf8.count - (logText.isEmpty ? 0 : 1))
        let returnText = boundedFormat(value, limit: remaining)
        var parts: [String] = []
        if !logText.isEmpty { parts.append(logText) }
        if !returnText.isEmpty { parts.append(returnText) }
        let finalOut = parts.isEmpty ? "(selesai tanpa output)" : parts.joined(separator: "\n")
        return JSEvalResult(output: String(finalOut.prefix(budget)), logs: logs, isError: false)
    }

    /// Ronde 27: serializer terbatas DI DALAM JS, dipasang sebelum kode
    /// user jalan. String dicek length O(1) lalu di-slice sebelum digabung
    /// atau menyeberang bridge; objek/array ditraversal dengan budget sisa
    /// yang berhenti segera, WeakSet anti-siklus, kedalaman maks 16.
    /// Budget hasil eval/tool 262144 byte, atau limit pemanggil yang lebih kecil.
    static let boundedFormatJS = #"""
    (function () {
      // RONDE45_BOUNDED_FORMAT_CAPTURE: intrinsik ditangkap di closure
      // SEBELUM kode user jalan dan fungsi dipasang non-writable +
      // non-configurable. Sebelumnya globalThis.__baysBoundedFormat /
      // __baysConsoleWrite bisa ditimpa kode user (termasuk REPL
      // persisten antar-eval): formatter palsu mengembalikan string
      // raksasa yang dimaterialisasi utuh di Swift lewat toString(),
      // dan __baysConsoleState palsu (bytes negatif/limit raksasa)
      // menembus cap console. State console kini variabel closure,
      // hanya bisa di-reset lewat __baysConsoleReset.
      if (globalThis.__baysBoundedFormat && globalThis.__baysConsoleWrite
          && globalThis.__baysConsoleReset) return;
      const _Number = Number;
      const _String = String;
      const _Error = Error;
      const _isFinite = Number.isFinite;
      const _floor = Math.floor;
      const _ceil = Math.ceil;
      const _max = Math.max;
      const _min = Math.min;
      const _WeakSet = WeakSet;
      const _wsHas = WeakSet.prototype.has;
      const _wsAdd = WeakSet.prototype.add;
      const _wsDelete = WeakSet.prototype.delete;
      const _stringify = JSON.stringify;
      const _hasOwn = Object.prototype.hasOwnProperty;
      const _isArray = Array.isArray;
      const _define = Object.defineProperty;
      const _slice = String.prototype.slice;
      const _charCodeAt = String.prototype.charCodeAt;
      const _repeat = String.prototype.repeat;
      const _push = Array.prototype.push;
      const _join = Array.prototype.join;
      function boundedFormat(value, maxBytes) {
        let budget = _isFinite(_Number(maxBytes)) ? _floor(_Number(maxBytes)) : 262144;
        if (!(budget > 0)) budget = 0;
        if (budget > 262144) budget = 262144;
        const capBytes = budget;
        const parts = [];
        let truncated = false;
        function byteLen(str) {
          let n = 0;
          for (let i = 0; i < str.length; i++) {
            const c = _charCodeAt.call(str, i);
            if (c < 128) n += 1;
            else if (c < 2048) n += 2;
            else if (c >= 55296 && c <= 56319) { n += 4; i++; }
            else n += 3;
          }
          return n;
        }
        function push(chunk) {
          if (!chunk) return budget > 0;
          if (budget <= 0) { truncated = true; return false; }
          let piece = chunk.length > budget ? _slice.call(chunk, 0, budget) : chunk;
          if (piece.length < chunk.length) truncated = true;
          let bytes = byteLen(piece);
          while (bytes > budget && piece.length > 0) {
            piece = _slice.call(piece, 0, _max(0, piece.length - _ceil((bytes - budget) / 2) - 1));
            truncated = true;
            bytes = byteLen(piece);
          }
          if (piece) _push.call(parts, piece);
          budget -= bytes;
          return budget > 0;
        }
        function writeString(str, quoted) {
          if (str.length > budget) truncated = true;
          const sliced = str.length > budget ? _slice.call(str, 0, _max(0, budget)) : str;
          if (!quoted) return push(sliced);
          let encoded;
          try { encoded = _stringify(sliced); } catch (_) { encoded = '""'; }
          return push(encoded);
        }
        const seen = new _WeakSet();
        function write(v, depth, top) {
          if (budget <= 0) { truncated = true; return; }
          if (depth > 16) { push('"[MaxDepth]"'); return; }
          if (v === null) { push('null'); return; }
          const t = typeof v;
          if (t === 'string') { writeString(v, !top); return; }
          if (t === 'number') { push(_isFinite(v) ? _String(v) : 'null'); return; }
          if (t === 'boolean') { push(v ? 'true' : 'false'); return; }
          if (t === 'bigint') { push(_String(v) + 'n'); return; }
          if (t === 'undefined') { push(top ? '' : 'null'); return; }
          if (t === 'function' || t === 'symbol') { push(top ? '[Function]' : 'null'); return; }
          if (_wsHas.call(seen, v)) { push('"[Circular]"'); return; }
          if (v instanceof _Error) {
            writeString(_String(v.name || 'Error') + ': ' + _String(v.message || ''), !top);
            return;
          }
          let target = v;
          if (typeof v.toJSON === 'function') {
            try { target = v.toJSON(); } catch (_) { push('"[toJSONError]"'); return; }
            if (target !== v) { write(target, depth, top); return; }
          }
          _wsAdd.call(seen, v);
          const indent = _repeat.call('  ', depth + 1);
          const closeIndent = _repeat.call('  ', depth);
          if (_isArray(v)) {
            if (v.length === 0) { push('[]'); _wsDelete.call(seen, v); return; }
            push('[\n');
            for (let i = 0; i < v.length; i++) {
              if (budget <= 0) { truncated = true; break; }
              push(indent);
              let item;
              try { item = v[i]; } catch (_) { push('"[GetterError]"'); item = undefined; }
              if (item !== undefined || budget > 0) write(item, depth + 1, false);
              if (i < v.length - 1) push(',');
              push('\n');
            }
            if (budget > 0) push(closeIndent + ']');
            _wsDelete.call(seen, v);
            return;
          }
          let first = true;
          let opened = false;
          for (const key in v) {
            if (budget <= 0) { truncated = true; break; }
            if (!_hasOwn.call(v, key)) continue;
            let item;
            try { item = v[key]; } catch (_) { item = '[GetterError]'; }
            const it = typeof item;
            if (it === 'undefined' || it === 'function' || it === 'symbol') continue;
            if (!opened) { push('{\n'); opened = true; }
            if (!first) push(',\n');
            first = false;
            push(indent);
            writeString(_String(key), true);
            push(': ');
            write(item, depth + 1, false);
          }
          if (!opened) push('{}');
          else if (budget > 0) push('\n' + closeIndent + '}');
          _wsDelete.call(seen, v);
        }
        try { write(value, 0, true); } catch (_) { truncated = true; }
        let out = _join.call(parts, '');
        if (truncated) out = _slice.call(out, 0, _max(0, capBytes - 14)) + '…[TRUNCATED]';
        return out;
      }
      // Ronde 27: console dicap saat panggilan (total <=65536 byte,
      // <=200 baris). State closure ronde45: tidak bisa dipalsukan
      // lewat globalThis.__baysConsoleState.
      let consoleState = { bytes: 0, lines: 0, truncated: false, limit: 65536, markerSent: false };
      function consoleReset(limit) {
        const lim = _isFinite(_Number(limit)) ? _floor(_Number(limit)) : 65536;
        consoleState = { bytes: 0, lines: 0, truncated: false,
                         limit: _max(0, _min(65536, lim)), markerSent: false };
      }
      function consoleWrite(level, args) {
        const st = consoleState;
        const limit = _max(0, _min(65536, st.limit) - 14);
        if (st.lines >= 200 || st.bytes >= limit) {
          if (!st.markerSent) {
            st.markerSent = true;
            st.truncated = true;
            __native_log(level, '…[TRUNCATED]');
          }
          return;
        }
        let remaining = limit - st.bytes;
        const pieces = [];
        for (let i = 0; i < args.length; i++) {
          if (remaining <= 0) { st.truncated = true; break; }
          const piece = boundedFormat(args[i], remaining);
          _push.call(pieces, piece);
          remaining -= piece.length + 1;
        }
        let line = _join.call(pieces, ' ');
        if (line.length > limit - st.bytes) {
          line = _slice.call(line, 0, _max(0, limit - st.bytes));
          st.truncated = true;
        }
        st.bytes += line.length + 1;
        st.lines += 1;
        __native_log(level, line);
        if (st.truncated && !st.markerSent) {
          st.markerSent = true;
          st.lines = 200;
          __native_log(level, '…[TRUNCATED]');
        }
      }
      try { _define(globalThis, '__baysBoundedFormat',
        { value: boundedFormat, writable: false, configurable: false }); } catch (_) {}
      try { _define(globalThis, '__baysConsoleWrite',
        { value: consoleWrite, writable: false, configurable: false }); } catch (_) {}
      try { _define(globalThis, '__baysConsoleReset',
        { value: consoleReset, writable: false, configurable: false }); } catch (_) {}
    })();
    """#

    /// Format nilai JS lewat __baysBoundedFormat di konteksnya sendiri,
    /// sehingga string/objek raksasa tidak pernah dimaterialisasi utuh
    /// di Swift. Budget = min(limit pemanggil, 262144).
    private static func boundedFormat(_ value: JSValue?, limit: Int) -> String {
        let budget = min(max(limit, 0), 262_144)
        guard let value, !value.isUndefined, !value.isNull else { return "" }
        guard let ctx = value.context else { return "[Object]" }
        if budget == 0 { return "" }
        // RONDE45_BOUNDED_FORMAT_CAPTURE: pasang ulang idempoten
        // (non-writable, panggilan berikut no-op) alih-alih percaya
        // global yang mungkin sudah ditimpa kode user.
        ctx.evaluateScript(boundedFormatJS)
        if let fn = ctx.objectForKeyedSubscript("__baysBoundedFormat"),
           let out = fn.call(withArguments: [value, budget]),
           !out.isUndefined, let text = out.toString() {
            // Pagar terakhir: hasil tidak pernah melewati budget.
            return text.utf8.count > budget ? String(text.prefix(budget)) : text
        }
        // Fallback tanpa toString bebas (custom toString bisa raksasa).
        if value.isNumber || value.isBoolean { return value.toString() ?? "" }
        return "[Object]"
    }

    /// Exception juga terbatas: format di dalam JS, bukan exc.toString()
    /// yang mematerialisasi pesan raksasa utuh.
    private static func boundedExceptionText(_ exc: JSValue?) -> String {
        guard let exc else { return "JavaScript Error" }
        let text = boundedFormat(exc, limit: 8192)
        return text.isEmpty ? "JavaScript Error" : text
    }

    /// Gabung log dengan cap berjalan; log sudah dicap collector,
    /// ini pagar kedua agar join tidak pernah tak terbatas.
    private static func boundedJoinLogs(_ logs: [String], limit: Int) -> String {
        var out = ""
        for line in logs {
            if out.utf8.count >= limit { break }
            let piece = out.isEmpty ? line : "\n" + line
            out += String(piece.prefix(max(0, limit - out.count)))
        }
        return out
    }

    private static func installBridge(into ctx: JSContext, collector: LogCollector,
                                      generation133: Int, // RONDE133_JS_RESTORE_GATE
                                      blockPrivateHosts: Bool, maxFetchKB: Int,
                                      readOnlyBridge: Bool = false,
                                      permissions: MarketplacePermissionManifest? = nil) {
        updateCollector(in: ctx, collector: collector,
                        generation133: generation133,
                        blockPrivateHosts: blockPrivateHosts, maxFetchKB: maxFetchKB,
                        readOnlyBridge: readOnlyBridge, permissions: permissions)

        // Serializer + cap console dipasang sebelum kode user apa pun.
        ctx.evaluateScript(boundedFormatJS)
        let bootstrap = """
        const console = {
            log: (...a) => __baysConsoleWrite("LOG", a),
            info: (...a) => __baysConsoleWrite("INFO", a),
            warn: (...a) => __baysConsoleWrite("WARN", a),
            error: (...a) => __baysConsoleWrite("ERR", a)
        };
        const fs = {
            list: (p) => {
                const r = JSON.parse(__native_fs("list", p == null ? "" : String(p), ""));
                if (!r.ok) throw new Error(r.error);
                const items = r.items;
                // Metadata terpisah, BUKAN elemen string "[TRUNCATED]"
                // di array (bisa dikira nama file sungguhan).
                items.truncated = Boolean(r.truncated);
                return items;
            },
            read: (p) => {
                const r = JSON.parse(__native_fs("read", String(p || ""), ""));
                if (!r.ok) throw new Error(r.error);
                return r.data;
            },
            write: (p, c) => {
                const r = JSON.parse(__native_fs("write", String(p || ""), String(c == null ? "" : c)));
                if (!r.ok) throw new Error(r.error);
                return r.data;
            },
            append: (p, c) => {
                const r = JSON.parse(__native_fs("append", String(p || ""), String(c == null ? "" : c)));
                if (!r.ok) throw new Error(r.error);
                return r.data;
            },
            exists: (p) => {
                const r = JSON.parse(__native_fs("exists", String(p || ""), ""));
                return Boolean(r.exists);
            },
            mkdir: (p) => {
                const r = JSON.parse(__native_fs("mkdir", String(p || ""), ""));
                if (!r.ok) throw new Error(r.error);
                return true;
            },
            remove: (p) => {
                const r = JSON.parse(__native_fs("remove", String(p || ""), ""));
                if (!r.ok) throw new Error(r.error);
                return true;
            }
        };
        const http = {
            request: (method, url, body, headers) => {
                const payload = JSON.stringify({
                    body: body == null ? "" : (typeof body === "string" ? body : JSON.stringify(body)),
                    headers: headers || {}
                });
                const r = JSON.parse(__native_http(String(method || "GET"), String(url || ""), payload));
                if (!r.ok) throw new Error(r.error);
                return { status: r.status, ok: r.status >= 200 && r.status < 300, body: r.body };
            },
            get: (url, headers) => http.request("GET", url, "", headers),
            post: (url, body, headers) => http.request("POST", url, body, headers),
            getJSON: (url, headers) => JSON.parse(http.get(url, headers).body)
        };
        const crypto = {
            sha256: (s) => __native_crypto("sha256", String(s == null ? "" : s)),
            base64Encode: (s) => __native_crypto("b64enc", String(s == null ? "" : s)),
            base64Decode: (s) => __native_crypto("b64dec", String(s == null ? "" : s)),
            uuid: () => __native_crypto("uuid", "")
        };
        """
        ctx.evaluateScript(bootstrap)
    }

    private static func updateCollector(in ctx: JSContext, collector: LogCollector,
                                        generation133: Int, // RONDE133_JS_RESTORE_GATE
                                        blockPrivateHosts: Bool, maxFetchKB: Int,
                                        readOnlyBridge: Bool = false,
                                        permissions: MarketplacePermissionManifest? = nil) {
        // Ronde 27: reset cap console tiap evaluasi; limit mengikuti
        // collector (<=65536) agar REPL persisten tidak bocor antar run.
        ctx.evaluateScript(boundedFormatJS)
        ctx.evaluateScript(
            "__baysConsoleReset(\(collector.limit));") // RONDE45_BOUNDED_FORMAT_CAPTURE
        func checkDeadline() -> Bool {
            if Date() > collector.deadline {
                if let current = JSContext.current() {
                    current.exception = JSValue(newErrorFromMessage: "Timeout exceeded", in: current)
                }
                return false
            }
            return true
        }

        let logBlock: @convention(block) (String, String) -> Void = { level, msg in
            guard checkDeadline() else { return }
            let prefix = level == "LOG" ? "" : "[\(level)] "
            collector.append(prefix + msg)
        }
        ctx.setObject(logBlock, forKeyedSubscript: "__native_log" as NSString)

        let fsBlock: @convention(block) (String, String, String) -> String = { op, path, content in
            // RONDE133_JS_RESTORE_GATE: semua op fs termasuk
            // read/list/exists ditahan di fence/generasi basi;
            // baca setengah-swap bisa dieksfiltrasi http.post.
            if restoreCrossed133(generation: generation133) {
                return jsonEncode(["ok": false, "error":
                    "RESTORE_IN_PROGRESS_RONDE133: restore berjalan; fs.\(op) ditahan, kirim ulang sesudah restore selesai."])
            }
            guard checkDeadline() else { return #"{"ok":false,"error":"Timeout exceeded"}"# }
            // RONDE62_GRANTED_PERMISSIONS: gate di native block, bukan
            // bootstrap saja (kode obfuscated memanggil __native_fs
            // langsung). nil = tool lama/js_eval/REPL, tetap penuh.
            if let permissions, !permissions.filesystemWorkspace {
                return jsonEncode(["ok": false, "error":
                    "PERMISSION_DENIED: tool ini tidak diberi izin filesystem workspace"])
            }
            // Ronde 32 (temuan 8): ronde32-wakegate-readonly-bridge.
            if readOnlyBridge
                && ["write", "append", "mkdir", "remove"].contains(op) {
                return jsonEncode(["ok": false, "error":
                    "WAKEGATE_READ_ONLY: fs.\(op) dilarang di wakeGate"])
            }
            do {
                switch op {
                case "list":
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    let (urls, truncated) = try CappedEnumeration.shallowList(
                        at: url, maxItems: CappedEnumeration.jsListMaxItems)
                    return jsonEncode(["ok": true,
                                       "items": urls.map(\.lastPathComponent).sorted(),
                                       "truncated": truncated])
                case "read":
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    let str = try CappedFile.text(at: url, maxBytes: CappedFile.textMaxBytes)
                    return jsonEncode(["ok": true, "data": str])
                case "write":
                    // Cap byte UTF-8 (bukan String.count): selaras cap baca.
                    guard content.utf8.count <= CappedFile.textMaxBytes else {
                        return jsonEncode(["ok": false, "error":
                            "fs.write melebihi cap \(CappedFile.textMaxBytes / 1024 / 1024)MB, ditolak."])
                    }
                    guard DiskGuard.hasFree(neededBytes: Int64(content.utf8.count)) else {
                        return jsonEncode(["ok": false, "error": "DISK_GUARD: ruang bebas tidak cukup untuk fs.write."])
                    }
                    let generation = generation133 // RONDE133_JS_RESTORE_GATE: generasi terikat pintu evaluate, bukan ditangkap ulang per operasi (RONDE40_WORKSPACE_EPOCH)
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    try WorkspaceFS.mutate(generation: generation) {
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try content.write(to: url, atomically: true, encoding: .utf8)
                    }
                    return jsonEncode(["ok": true, "data": "written \(content.count) chars"])
                case "append":
                    // Append sungguhan via FileHandle (bukan baca-tulis
                    // ulang seluruh file): ukuran existing dari stat,
                    // total existing+content wajib <= cap byte UTF-8.
                    // Penolakan tidak menyentuh file lama sama sekali.
                    let generation = generation133 // RONDE133_JS_RESTORE_GATE: generasi terikat pintu evaluate, bukan ditangkap ulang per operasi (RONDE40_WORKSPACE_EPOCH)
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    // RONDE40_FS_APPEND_GATE: createDirectory+createFile
                    // TIDAK di sini (di luar gate = bisa menciptakan
                    // file di tengah swap restore); keduanya pindah ke
                    // dalam mutate di bawah. Ukuran existing dari stat
                    // saja, file belum ada = 0 tanpa menciptakan apa pun.
                    let existingSize = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
                    guard existingSize + content.utf8.count <= CappedFile.textMaxBytes else {
                        return jsonEncode(["ok": false, "error":
                            "fs.append melebihi cap total \(CappedFile.textMaxBytes / 1024 / 1024)MB, ditolak; file lama utuh."])
                    }
                    guard DiskGuard.hasFree(neededBytes: Int64(content.utf8.count)) else {
                        return jsonEncode(["ok": false, "error": "DISK_GUARD: ruang bebas tidak cukup untuk fs.append; file lama utuh."])
                    }
                    try WorkspaceFS.mutate(generation: generation) {
                        // RONDE40_FS_APPEND_GATE
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        if !FileManager.default.fileExists(atPath: url.path) {
                            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                                throw NSError(domain: "js", code: 500, userInfo: [NSLocalizedDescriptionKey: "fs.append: gagal membuat file."])
                            }
                        }
                        let handle = try FileHandle(forWritingTo: url)
                        defer { try? handle.close() }
                        try handle.seekToEnd()
                        try handle.write(contentsOf: Data(content.utf8))
                    }
                    return jsonEncode(["ok": true, "data": "appended \(content.count) chars"])
                case "exists":
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    let exists = FileManager.default.fileExists(atPath: url.path)
                    return jsonEncode(["ok": true, "exists": exists])
                case "mkdir":
                    let generation = generation133 // RONDE133_JS_RESTORE_GATE: generasi terikat pintu evaluate, bukan ditangkap ulang per operasi (RONDE40_WORKSPACE_EPOCH)
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    try WorkspaceFS.mutate(generation: generation) {
                        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    }
                    return jsonEncode(["ok": true])
                case "remove":
                    let generation = generation133 // RONDE133_JS_RESTORE_GATE: generasi terikat pintu evaluate, bukan ditangkap ulang per operasi (RONDE40_WORKSPACE_EPOCH)
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    if url.path == WorkspaceFS.rootURL.path {
                        return jsonEncode(["ok": false, "error": "Tidak boleh menghapus root workspace."])
                    }
                    try WorkspaceFS.mutate(generation: generation) {
                        try FileManager.default.removeItem(at: url)
                    }
                    return jsonEncode(["ok": true])
                default:
                    return jsonEncode(["ok": false, "error": "Operasi fs tidak dikenal: \(op)"])
                }
            } catch {
                return jsonEncode(["ok": false, "error": error.localizedDescription])
            }
        }
        ctx.setObject(fsBlock, forKeyedSubscript: "__native_fs" as NSString)

        let httpBlock: @convention(block) (String, String, String) -> String = { method, urlStr, payloadJSON in
            // RONDE133_JS_RESTORE_GATE: http.* (termasuk POST
            // mutasi eksternal) tidak mulai di fence/generasi
            // basi atas intent dunia lama.
            if restoreCrossed133(generation: generation133) {
                return jsonEncode(["ok": false, "error":
                    "RESTORE_IN_PROGRESS_RONDE133: restore berjalan; http ditahan, kirim ulang sesudah restore selesai."])
            }
            guard checkDeadline() else { return #"{"ok":false,"error":"Timeout exceeded"}"# }
            // RONDE62_GRANTED_PERMISSIONS
            if let permissions, !permissions.networkHTTP {
                return jsonEncode(["ok": false, "error":
                    "PERMISSION_DENIED: tool ini tidak diberi izin jaringan HTTP"])
            }
            if readOnlyBridge
                && !["GET", "HEAD"].contains(method.uppercased()) {
                return jsonEncode(["ok": false, "error":
                    "WAKEGATE_READ_ONLY: http \(method.uppercased()) dilarang di wakeGate, hanya GET/HEAD"])
            }
            guard let url = URL(string: urlStr),
                  let scheme = url.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
                  url.user == nil, url.password == nil, // RONDE63_JS_USERINFO_BLOCKED
                  let host = url.host else {
                return jsonEncode(["ok": false, "error": "URL http/https tidak valid."])
            }
            if blockPrivateHosts && LocalTools.isPrivateHost(host) {
                return jsonEncode(["ok": false, "error": "Host lokal/private (\(host)) diblokir di pengaturan."])
            }
            // RONDE62_GRANTED_PERMISSIONS: domain deklarasi mempersempit
            // host awal (exact atau subdomain). RONDE63: redirect
            // terkunci same-origin oleh CappedNetwork (lebih ketat
            // dari grant; subdomain lain pun ditolak, 3xx diteruskan).
            // Normalisasi kedua sisi: trailing dot dibuang, entri
            // invalid (skema/port/wildcard) tidak pernah cocok.
            if let permissions, !permissions.networkDomains.isEmpty {
                let host62 = CappedNetwork.normalizedHost60(host) ?? host.lowercased()
                let allowed62 = CappedNetwork.normalizedHost60(host) != nil
                    && permissions.networkDomains.contains { raw62 in
                    guard let dom62 = CappedNetwork.normalizedHost60(raw62) else { return false }
                    return host62 == dom62 || host62.hasSuffix("." + dom62)
                }
                if !allowed62 {
                    return jsonEncode(["ok": false, "error":
                        "PERMISSION_DENIED: domain \(host62) di luar izin tool ini"])
                }
            }
            // RONDE57_JS_DNS_NO_SYNC_PREFLIGHT: preflight sinkron
            // RONDE33_C5 dihapus — getaddrinfo tanpa batas di sini
            // melewati deadline JS (remaining baru dihitung sesudah)
            // dan redundan: CappedNetwork.truncatedData hostPolicy
            // .publicOnly di bawah sudah preflight async timeout
            // 5 dtk sebelum task resume, header belum terkirim.
            let remaining = collector.deadline.timeIntervalSinceNow
            guard remaining > 0.2 else {
                return jsonEncode(["ok": false, "error": "Waktu eksekusi habis sebelum HTTP selesai."])
            }

            var req = URLRequest(url: url)
            req.httpShouldHandleCookies = false // RONDE63_COOKIE_ISOLATION
            req.httpMethod = method.uppercased()
            req.timeoutInterval = min(remaining, 12)

            if let pData = payloadJSON.data(using: .utf8),
               let pObj = try? CappedJSON.parseObject(with: pData) as? [String: Any] {
                if let headers = pObj["headers"] as? [String: Any] {
                    for (k, v) in headers { req.setValue("\(v)", forHTTPHeaderField: k) }
                }
                if let body = pObj["body"] as? String, !body.isEmpty, req.httpMethod != "GET" {
                    req.httpBody = Data(body.utf8)
                    if req.value(forHTTPHeaderField: "Content-Type") == nil {
                        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    }
                }
            }

            let sem = DispatchSemaphore(value: 0)
            var respData = Data()
            var statusCode = 0
            var reqErr: Error?
            // Ronde 12: cap saat menerima (chunk), bukan prefix sesudah
            // unduh utuh; clamp sama seperti fetch tool 8192KB.
            let maxBytes = min(max(maxFetchKB, 32), 8192) * 1024
            let reqCopy = req
            let task = Task.detached(priority: .userInitiated) {
                do {
                    // Ronde 26: http.* JS redirect privat diblokir konteks.
                    let (data, resp) = try await CappedNetwork.truncatedData(for: reqCopy, maxBytes: maxBytes,
                        blockPrivateRedirects: blockPrivateHosts,
                        maxRedirectHops: 3,
                        hostPolicy: blockPrivateHosts ? .publicOnly : .any,
                        isolateCookies: true) // RONDE33_C5_JS_HTTP_DNS_GATE RONDE63_COOKIE_ISOLATION
                    respData = data
                    statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
                } catch {
                    reqErr = error
                }
                sem.signal()
            }

            let waitRes = sem.wait(timeout: .now() + min(remaining, 12))
            if waitRes == .timedOut {
                task.cancel()
                return jsonEncode(["ok": false, "error": "HTTP request timeout."])
            }
            // RONDE133_JS_RESTORE_GATE: request yang sudah
            // terlanjur jalan saat fence mulai tidak bisa
            // dibatalkan dari sini; responsnya ditahan terang
            // agar JS tidak bertindak atasnya di dunia baru.
            if restoreCrossed133(generation: generation133) {
                return jsonEncode(["ok": false, "error":
                    "RESTORE_IN_PROGRESS_RONDE133: restore berjalan; respons http ditahan, periksa ulang sesudah restore selesai."])
            }
            if let reqErr {
                return jsonEncode(["ok": false, "error": reqErr.localizedDescription])
            }
            let bodyStr = String(decoding: respData, as: UTF8.self)
            return jsonEncode(["ok": true, "status": statusCode, "body": bodyStr])
        }
        ctx.setObject(httpBlock, forKeyedSubscript: "__native_http" as NSString)

        let cryptoBlock: @convention(block) (String, String) -> String = { op, input in
            guard checkDeadline() else { return "" }
            switch op {
            case "sha256":
                let digest = SHA256.hash(data: Data(input.utf8))
                return digest.map { String(format: "%02x", $0) }.joined()
            case "b64enc":
                return CappedBase64.encode(Data(input.utf8),
                                           maxInputBytes: CappedBase64.textMaxBytes) ?? ""
            case "b64dec":
                guard let d = CappedBase64.decode(input, maxDecodedBytes: CappedBase64.textMaxBytes)
                else { return "" }
                return String(decoding: d, as: UTF8.self)
            case "uuid":
                return UUID().uuidString.lowercased()
            default:
                return ""
            }
        }
        ctx.setObject(cryptoBlock, forKeyedSubscript: "__native_crypto" as NSString)
    }

    private static func jsonEncode(_ dict: [String: Any]) -> String {
        guard let data = try? SafeJSON103.data(withJSONObject: dict) else {
            return #"{"ok":false,"error":"JSON encode gagal"}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}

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

    // Ronde 26: var agar antrean macet (infinite loop) bisa ditinggalkan
    // dan REPL lanjut di antrean+konteks baru.
    private var replQueue = DispatchQueue(label: "com.bayybays.mandyagent.jsrepl")
    private var replContext: JSContext?
    private var abandonedREPLWorkers = 0
    private let stuckLock = NSLock()
    private var activeStuckWorkers = 0

    private init() {}

    func resetREPL() {
        replQueue.async { [weak self] in
            self?.replContext = nil
        }
    }

    /// Ronde 26: sesudah timeout REPL, antrean lama mungkin macet di
    /// evaluateScript selamanya; tinggalkan + konteks baru. Cap 2 worker
    /// macet agar infinite loop berulang tidak membocorkan thread.
    private func recoverREPLAfterTimeout() {
        stuckLock.lock()
        abandonedREPLWorkers += 1
        let abandoned = abandonedREPLWorkers
        stuckLock.unlock()
        guard abandoned <= 2 else { return }
        replQueue = DispatchQueue(label: "com.bayybays.mandyagent.jsrepl")
        replContext = nil
    }

    /// Evaluasi kode JS sekali jalan (terisolasi) untuk js_eval atau CustomJSTool.
    func evaluateIsolated(
        code: String,
        argumentsJSON: String? = nil,
        timeoutSeconds: Double = 8,
        outputLimit: Int = 32_000,
        blockPrivateHosts: Bool = true,
        maxFetchKB: Int = 512,
        requireOutput: Bool = false
    ) async -> JSEvalResult {
        stuckLock.lock()
        let currentStuck = activeStuckWorkers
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
                let res = Self.runInFreshContext(
                    code: code,
                    argumentsJSON: argumentsJSON,
                    deadline: deadline,
                    outputLimit: outputLimit,
                    blockPrivateHosts: blockPrivateHosts,
                    maxFetchKB: maxFetchKB,
                    requireOutput: requireOutput
                )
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

                if wasStuck {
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
                    self.stuckLock.lock()
                    self.activeStuckWorkers += 1
                    self.stuckLock.unlock()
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
        }
        let box = Box()

        return await withCheckedContinuation { (continuation: CheckedContinuation<JSEvalResult, Never>) in
            replQueue.async { [weak self] in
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
                if let existing = self.replContext {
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
                                       blockPrivateHosts: blockPrivateHosts, maxFetchKB: 512)
                    self.replContext = created
                    ctx = created
                }
                // Perbarui bridge collector dengan deadline baru
                Self.updateCollector(in: ctx, collector: logCollector,
                                     blockPrivateHosts: blockPrivateHosts, maxFetchKB: 512)

                var jsException: String?
                ctx.exceptionHandler = { _, exc in
                    jsException = exc?.toString() ?? "JavaScript Error"
                }

                let val = ctx.evaluateScript(code)
                let res = Self.formatOutput(value: val, exception: jsException,
                                            logs: logCollector.logs, limit: outputLimit)

                box.lock.lock()
                let shouldResume = !box.finished
                box.finished = true
                box.lock.unlock()
                if shouldResume {
                    continuation.resume(returning: res)
                }
            }

            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + effectiveTimeout) { [weak self] in
                box.lock.lock()
                let shouldTimeout = !box.finished
                box.finished = true
                box.lock.unlock()
                if shouldTimeout {
                    // Ronde 26: konteks/antrean macet ditinggalkan agar
                    // panggilan REPL berikutnya tidak antre selamanya.
                    self?.recoverREPLAfterTimeout()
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
        let limit: Int
        let deadline: Date

        init(limit: Int, deadline: Date) {
            self.limit = limit
            self.deadline = deadline
        }

        func append(_ line: String) {
            guard totalChars < limit else { return }
            let clipped = String(line.prefix(max(limit - totalChars, 0)))
            logs.append(clipped)
            totalChars += clipped.count
        }
    }

    private static func runInFreshContext(
        code: String,
        argumentsJSON: String?,
        deadline: Date,
        outputLimit: Int,
        blockPrivateHosts: Bool,
        maxFetchKB: Int,
        requireOutput: Bool = false
    ) -> JSEvalResult {
        guard let ctx = JSContext() else {
            return JSEvalResult(output: "Error: Gagal membuat JSContext.", logs: [], isError: true)
        }
        let collector = LogCollector(limit: outputLimit, deadline: deadline)
        installBridge(into: ctx, collector: collector,
                      blockPrivateHosts: blockPrivateHosts, maxFetchKB: maxFetchKB)

        var jsException: String?
        ctx.exceptionHandler = { _, exc in
            jsException = exc?.toString() ?? "JavaScript Error"
        }

        let cleanCode = JSToolSanitizer.sanitize(code)
        let scriptToRun: String
        if let argsRaw = argumentsJSON {
            let trimmed = argsRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeArgs = trimmed.isEmpty ? "{}" : trimmed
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

    private static func formatOutput(value: JSValue?, exception: String?, logs: [String], limit: Int) -> JSEvalResult {
        if let exception {
            var combined = ""
            if !logs.isEmpty {
                combined += logs.joined(separator: "\n") + "\n"
            }
            combined += "JS Error: \(exception)"
            return JSEvalResult(output: String(combined.prefix(limit)), logs: logs, isError: true)
        }

        var returnText = ""
        if let value, !value.isUndefined && !value.isNull {
            if value.isObject || value.isArray {
                if let jsonVal = value.context.objectForKeyedSubscript("JSON"),
                   let strVal = jsonVal.invokeMethod("stringify", withArguments: [value, NSNull(), 2]),
                   !strVal.isUndefined,
                   let pretty = strVal.toString() {
                    returnText = pretty
                } else {
                    returnText = value.toString() ?? ""
                }
            } else {
                returnText = value.toString() ?? ""
            }
        }

        var parts: [String] = []
        if !logs.isEmpty {
            parts.append(logs.joined(separator: "\n"))
        }
        if !returnText.isEmpty {
            parts.append(returnText)
        }
        let finalOut = parts.isEmpty ? "(selesai tanpa output)" : parts.joined(separator: "\n")
        return JSEvalResult(output: String(finalOut.prefix(limit)), logs: logs, isError: false)
    }

    private static func installBridge(into ctx: JSContext, collector: LogCollector,
                                      blockPrivateHosts: Bool, maxFetchKB: Int) {
        updateCollector(in: ctx, collector: collector,
                        blockPrivateHosts: blockPrivateHosts, maxFetchKB: maxFetchKB)

        let bootstrap = """
        const console = {
            log: (...a) => __native_log("LOG", a.map(x => typeof x === "string" ? x : JSON.stringify(x)).join(" ")),
            info: (...a) => __native_log("INFO", a.map(x => typeof x === "string" ? x : JSON.stringify(x)).join(" ")),
            warn: (...a) => __native_log("WARN", a.map(x => typeof x === "string" ? x : JSON.stringify(x)).join(" ")),
            error: (...a) => __native_log("ERR", a.map(x => typeof x === "string" ? x : JSON.stringify(x)).join(" "))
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
                                        blockPrivateHosts: Bool, maxFetchKB: Int) {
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
            guard checkDeadline() else { return #"{"ok":false,"error":"Timeout exceeded"}"# }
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
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try content.write(to: url, atomically: true, encoding: .utf8)
                    return jsonEncode(["ok": true, "data": "written \(content.count) chars"])
                case "append":
                    // Append sungguhan via FileHandle (bukan baca-tulis
                    // ulang seluruh file): ukuran existing dari stat,
                    // total existing+content wajib <= cap byte UTF-8.
                    // Penolakan tidak menyentuh file lama sama sekali.
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if !FileManager.default.fileExists(atPath: url.path) {
                        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                            return jsonEncode(["ok": false, "error": "fs.append: gagal membuat file."])
                        }
                    }
                    let existingSize = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
                    guard existingSize + content.utf8.count <= CappedFile.textMaxBytes else {
                        return jsonEncode(["ok": false, "error":
                            "fs.append melebihi cap total \(CappedFile.textMaxBytes / 1024 / 1024)MB, ditolak; file lama utuh."])
                    }
                    guard DiskGuard.hasFree(neededBytes: Int64(content.utf8.count)) else {
                        return jsonEncode(["ok": false, "error": "DISK_GUARD: ruang bebas tidak cukup untuk fs.append; file lama utuh."])
                    }
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Data(content.utf8))
                    return jsonEncode(["ok": true, "data": "appended \(content.count) chars"])
                case "exists":
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    let exists = FileManager.default.fileExists(atPath: url.path)
                    return jsonEncode(["ok": true, "exists": exists])
                case "mkdir":
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    return jsonEncode(["ok": true])
                case "remove":
                    let url = try WorkspaceFS.resolveSafeURL(path)
                    if url.path == WorkspaceFS.rootURL.path {
                        return jsonEncode(["ok": false, "error": "Tidak boleh menghapus root workspace."])
                    }
                    try FileManager.default.removeItem(at: url)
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
            guard checkDeadline() else { return #"{"ok":false,"error":"Timeout exceeded"}"# }
            guard let url = URL(string: urlStr),
                  let scheme = url.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
                  let host = url.host else {
                return jsonEncode(["ok": false, "error": "URL http/https tidak valid."])
            }
            if blockPrivateHosts && LocalTools.isPrivateHost(host) {
                return jsonEncode(["ok": false, "error": "Host lokal/private (\(host)) diblokir di pengaturan."])
            }
            let remaining = collector.deadline.timeIntervalSinceNow
            guard remaining > 0.2 else {
                return jsonEncode(["ok": false, "error": "Waktu eksekusi habis sebelum HTTP selesai."])
            }

            var req = URLRequest(url: url)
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
                        maxRedirectHops: 3)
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
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else {
            return #"{"ok":false,"error":"JSON encode gagal"}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}

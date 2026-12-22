import Foundation
import Observation
import CryptoKit

// MARK: - Workspace FileSystem Sandbox (Anti Path Traversal)

enum WorkspaceFS {
    /// RONDE39_WRITE_GATE: mutasi workspace atomik terhadap
    /// acquireRestoreFence (resolve saja tidak cukup: TOCTOU).
    /// Body tidak boleh memanggil saveDataReporting (gate sama).
    /// RONDE40_WORKSPACE_EPOCH: generation wajib ditangkap pemanggil
    /// SEBELUM resolve/scan; diverifikasi di dalam writeGate
    /// sebelum body — resolve pra-restore tidak boleh mendarat di
    /// workspace hasil swap sesudah fence dibuka lagi.
    static func mutate(generation: Int, _ body: () throws -> Void) throws {
        var bodyError: Error?
        let ran = PersistenceStore.withWriteGateIfNotFenced {
            guard generation == PersistenceStore.currentRestoreGeneration else {
                bodyError = NSError(domain: "workspace", code: 409, userInfo: [NSLocalizedDescriptionKey:
                    "RESTORE_EPOCH_RONDE40: generasi \(generation) basi, mutasi workspace dibatalkan; ulangi sesudah restore."])
                return
            }
            do { try body() } catch { bodyError = error }
        }
        if let bodyError { throw bodyError }
        guard ran else {
            throw NSError(domain: "workspace", code: 423, userInfo: [NSLocalizedDescriptionKey:
                "RESTORE_FENCE_RONDE39: restore Drive berjalan, mutasi workspace ditolak sementara."])
        }
    }

    static var rootURL: URL {
        PersistenceStore.agentWorkspace.standardizedFileURL.resolvingSymlinksInPath()
    }

    static func resolveSafeURL(_ rawPath: String, cwd: String = "") throws -> URL {
        // RONDE37_WORKSPACE_FENCE: tool file agent/JS/MCP tidak boleh
        // menulis/menghapus di root yang sedang di-swap restore —
        // dulu sukses palsu lalu hilang/hidup lagi sesudah swap.
        guard !PersistenceStore.isRestoreFenced else {
            throw NSError(domain: "workspace", code: 423, userInfo: [NSLocalizedDescriptionKey:
                "RESTORE_FENCE_RONDE37: restore Drive berjalan, tool file workspace ditolak sementara; coba lagi sesudah restore selesai."])
        }
        let root = rootURL
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)

        let candidate: URL
        if trimmed.isEmpty || trimmed == "." {
            candidate = cwd.isEmpty ? root : root.appendingPathComponent(cwd)
        } else if trimmed == "~" || trimmed == "/" {
            candidate = root
        } else if trimmed.hasPrefix("~/") {
            candidate = root.appendingPathComponent(String(trimmed.dropFirst(2)))
        } else if trimmed.hasPrefix("/") {
            // Di dalam mini-shell sandbox, '/' adalah root workspace, bukan root OS
            candidate = root.appendingPathComponent(String(trimmed.dropFirst()))
        } else {
            let base = cwd.isEmpty ? root : root.appendingPathComponent(cwd)
            candidate = base.appendingPathComponent(trimmed)
        }

        let standardized = candidate.standardizedFileURL
        guard standardized.path == root.path || standardized.path.hasPrefix(root.path + "/") else {
            throw NSError(domain: "workspace", code: 403,
                          userInfo: [NSLocalizedDescriptionKey: "Akses ditolak: path '\(rawPath)' keluar dari workspace sandbox."])
        }
        return try canonicalValidatedURL(standardized, root: root)
    }

    /// Validasi kanonik SETIAP komponen leluhur yang ada, kiri-ke-kanan.
    /// Cek induk langsung saja tidak cukup: `link_luar/subbaru/file` (subbaru
    /// belum ada) lolos bila hanya induk `link_luar/subbaru` yang dicek karena
    /// induk itu belum ada di disk. Di sini komponen `link_luar` yang ada
    /// di-resolve lebih dulu dan ditolak bila targetnya keluar root.
    /// Symlink dangling juga ditangani: tujuan dibaca manual lalu di-walk
    /// ulang dari root (resolvingSymlinksInPath tidak andal untuk dangling).
    static func canonicalValidatedURL(_ standardized: URL, root: URL) throws -> URL {
        let fm = FileManager.default
        func denied() -> NSError {
            NSError(domain: "workspace", code: 403,
                    userInfo: [NSLocalizedDescriptionKey: "Akses ditolak: symlink keluar dari workspace sandbox."])
        }
        guard standardized.path == root.path || standardized.path.hasPrefix(root.path + "/") else {
            throw denied()
        }
        if standardized.path == root.path { return root }
        var pending = standardized.path.dropFirst(root.path.count + 1)
            .split(separator: "/").map(String.init)
        var current = root
        var symlinkHops = 0
        while !pending.isEmpty {
            let component = pending.removeFirst()
            if component == "." { continue }
            if component == ".." { throw denied() }
            let next = current.appendingPathComponent(component)
            if let destination = try? fm.destinationOfSymbolicLink(atPath: next.path) {
                symlinkHops += 1
                guard symlinkHops <= 40 else { throw denied() }
                let destURL = URL(fileURLWithPath: destination,
                                  relativeTo: next.deletingLastPathComponent())
                    .standardizedFileURL
                guard destURL.path == root.path || destURL.path.hasPrefix(root.path + "/") else {
                    throw denied()
                }
                // Walk ulang tujuan dari root: tujuan bisa melewati symlink
                // lain yang keluar, mis. link -> root/link_luar/sub.
                let destComponents = destURL.path == root.path
                    ? [String]()
                    : destURL.path.dropFirst(root.path.count + 1)
                        .split(separator: "/").map(String.init)
                pending = destComponents + pending
                current = root
                continue
            }
            if fm.fileExists(atPath: next.path) {
                let real = next.resolvingSymlinksInPath().standardizedFileURL
                guard real.path == root.path || real.path.hasPrefix(root.path + "/") else {
                    throw denied()
                }
                current = real
            } else {
                // Belum ada: komponen lebih dalam juga belum ada, tetapi
                // tetap di-walk agar leluhur yang ada sudah tervalidasi.
                current = next
            }
        }
        return current
    }

    /// Seperti resolveSafeURL tetapi komponen TERAKHIR dipertahankan apa
    /// adanya (tidak di-resolve symlink-nya): leluhur divalidasi kanonik,
    /// sehingga `rm link` menghapus link-nya, bukan targetnya, dan symlink
    /// dangling tetap bisa dihapus. Target link yang keluar root tidak
    /// pernah disentuh karena operasi bekerja pada link itu sendiri.
    static func resolveSafeURLPreservingLastComponent(_ rawPath: String, cwd: String = "") throws -> URL {
        let resolved = try resolveSafeURL(rawPath, cwd: cwd)
        let root = rootURL
        // Bangun ulang path leksikal dari rawPath untuk mengambil nama akhir asli.
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        var rel = trimmed
        if rel.hasPrefix("~/") { rel = String(rel.dropFirst(2)) }
        else if rel.hasPrefix("/") { rel = String(rel.dropFirst()) }
        let base = cwd.isEmpty ? root : try resolveSafeURL(cwd)
        let lexical = (rel.isEmpty || rel == "." ? base : base.appendingPathComponent(rel)).standardizedFileURL
        guard lexical.path != root.path else { return resolved }
        let parent = lexical.deletingLastPathComponent()
        let parentResolved = try canonicalValidatedURL(parent, root: root)
        return parentResolved.appendingPathComponent(lexical.lastPathComponent)
    }

    /// True bila URL (mis. hasil enumerasi rekursif) kanoniknya di dalam root.
    /// Entri symlink yang targetnya keluar root mengembalikan false.
    static func isCanonicalInsideRoot(_ url: URL) -> Bool {
        let root = rootURL
        let standardized = url.standardizedFileURL
        // Enumerator bisa memberi path lewat symlink induk di dalam root;
        // samakan dulu prefiks leksikalnya terhadap root ter-resolve.
        guard standardized.path == root.path || standardized.path.hasPrefix(root.path + "/") else {
            return false
        }
        return (try? canonicalValidatedURL(standardized, root: root)) != nil
    }

    static func isSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    static func relativeDisplayPath(for url: URL) -> String {
        let rootPath = rootURL.path
        let targetPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        if targetPath == rootPath { return "" }
        if targetPath.hasPrefix(rootPath + "/") {
            return String(targetPath.dropFirst(rootPath.count + 1))
        }
        return url.lastPathComponent
    }
}

// MARK: - Mini-Shell Engine (Terminal Lokal iOS Sandbox)

struct TerminalEntry: Identifiable, Equatable {
    let id = UUID()
    let timestamp = Date()
    let prompt: String
    let command: String
    let output: String
    let isError: Bool
    let mode: String // "shell" | "js"
}

@Observable
@MainActor
final class MiniShellEngine {
    /// Cap output shell/tool (ronde 11): cegah OOM dari cat/grep file raksasa.
    nonisolated static let maxOutputBytes = 256 * 1024

    nonisolated static func cappedOutput(_ text: String) -> String {
        let bytes = Array(text.utf8)
        guard bytes.count > maxOutputBytes else { return text }
        return String(decoding: bytes.prefix(maxOutputBytes), as: UTF8.self)
            + "\n[...output dipotong pada \(maxOutputBytes / 1024)KB...]"
    }

    /// Baca teks maks maxBytes byte via FileHandle (tidak memuat file utuh).
    nonisolated static func cappedReadText(at url: URL, maxBytes: Int) throws -> (String, Bool) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let cap = max(0, maxBytes)
        var data = Data()
        while data.count <= cap {
            let chunk = try handle.read(upToCount: min(64 * 1024, cap + 1 - data.count)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        let truncated = data.count > cap
        if truncated { data = data.prefix(cap) }
        return (String(decoding: data, as: UTF8.self), truncated)
    }

    var cwd: String = "" // relatif terhadap WorkspaceFS.rootURL
    var envVars: [String: String] = [
        "USER": "bayu",
        "HOME": "/",
        "SHELL": "bayybays-sh",
    ]
    var history: [String] = []
    var entries: [TerminalEntry] = []
    var isRunning = false
    var isJSMode = false

    // RONDE136_SHELL_RESTORE_GATE: mutasi file workspace sudah
    // ter-fence+epoch ronde39/40 dan JS ronde133, tetapi pintu
    // shell sendiri belum: terminal manual bisa jalan di tengah
    // restore (curl/agent ask/ekspor env/baca setengah-swap),
    // rantai segmen/pipeline berikutnya jalan sesudah fence
    // mulai di tengah baris, hasil in-flight yang menyeberang
    // swap ditulis ke entri+activity+Terminal Agent dunia baru,
    // dan state in-memory (cwd/envVars berisi secret hasil
    // export/history/entri output lama/mode JS) menyeberang
    // swap. Gate = fence + jurnal bundle + artefak staging/
    // rollback/jurnal Drive (gate recovery ronde51, sama
    // ronde135); generasi diikat di pintu runUserCommand/
    // executeForTool/executeLine.
    static var restoreBlocked136: Bool {
        PersistenceStore.launchRecoveryPending51
    }
    static func restoreCrossed136(generation: Int) -> Bool {
        restoreBlocked136
            || PersistenceStore.currentRestoreGeneration != generation
    }
    static let restoreHeldText136 =
        "RESTORE_IN_PROGRESS_RONDE136: restore berjalan; perintah shell ditahan, kirim ulang sesudah restore selesai."
    /// RONDE136_SHELL_RESTORE_GATE: state sesi shell dunia lama
    /// dibuang. isRunning SENGAJA dipertahankan: perintah
    /// in-flight yang menyeberang tidak boleh membuka pintu
    /// perintah paralel; penyelesaiannya ditahan ikatan
    /// generasi dan ia sendiri yang mematikan isRunning.
    func purgeForRestore136() {
        cwd = ""
        envVars = ["USER": "bayu", "HOME": "/", "SHELL": "bayybays-sh"]
        history.removeAll()
        isJSMode = false
        entries = [TerminalEntry(
            prompt: "system", command: "",
            output: "\u{001B}[32mbays.Ai Local Terminal v3.0\u{001B}[0m — Sandbox: Files > bays > AgentWorkspace\nKetik \u{001B}[36mhelp\u{001B}[0m untuk daftar perintah, atau \u{001B}[33mjs\u{001B}[0m untuk masuk mode JavaScript REPL.",
            isError: false, mode: "shell")]
    }

    /// Handler untuk perintah `agent ask "..."` dari terminal
    var agentAskHandler: ((String) async -> String)?
    var blockPrivateHostsProvider: (() -> Bool)?
    var onCommandLogged: ((TerminalEntry) -> Void)?
    /// Output shell agent mentah (ANSI utuh) untuk Terminal Agent realtime.
    var onToolExecution: ((_ command: String, _ rawOutput: String, _ isError: Bool) -> Void)?

    var promptLabel: String {
        if isJSMode { return "js>" }
        return cwd.isEmpty ? "workspace$" : "workspace/\(cwd)$"
    }

    /// Ronde 20: mode intent headless (Shortcuts tanpa buka app).
    /// agent/curl/js diblokir di semua segmen sebelum eksekusi apa
    /// pun, agar tidak melewati ToolPolicyGate/Sentinel.
    let headlessIntentMode: Bool

    init(headlessIntentMode: Bool = false) {
        self.headlessIntentMode = headlessIntentMode
        entries.append(TerminalEntry(
            prompt: "system",
            command: "",
            output: "\u{001B}[32mbays.Ai Local Terminal v3.0\u{001B}[0m — Sandbox: Files > bays > AgentWorkspace\nKetik \u{001B}[36mhelp\u{001B}[0m untuk daftar perintah, atau \u{001B}[33mjs\u{001B}[0m untuk masuk mode JavaScript REPL.",
            isError: false,
            mode: "shell"
        ))
    }

    func clearScreen() {
        entries.removeAll()
    }

    func runUserCommand(_ rawLine: String) async {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // RONDE136_SHELL_RESTORE_GATE: ditolak sebelum history
        // (perintah tertahan bisa berisi secret, tidak direkam)
        // dan tanpa onCommandLogged/activity. clear + keluar
        // mode JS adalah operasi lokal murni: tetap bebas.
        let localOnly136 = trimmed == "clear"
            || (isJSMode && (trimmed == ".exit"
                             || trimmed == "exit"
                             || trimmed == "shell"))
        if Self.restoreBlocked136 && !localOnly136 {
            appendEntry54(TerminalEntry(
                prompt: isJSMode ? "js>" : promptLabel,
                command: trimmed,
                output: Self.restoreHeldText136,
                isError: true, mode: isJSMode ? "js" : "shell"))
            return
        }
        let generation136 = PersistenceStore.currentRestoreGeneration
        if history.last != trimmed {
            history.append(trimmed)
            if history.count > 100 { history.removeFirst(history.count - 100) }
        }

        if isJSMode {
            // Ronde 29 (C7): REPL JS tidak pernah jalan headless.
            if headlessIntentMode {
                isJSMode = false
                appendEntry54(TerminalEntry(prompt: "js>", command: trimmed,
                                             output: "JS_BLOCKED_IN_HEADLESS_INTENT",
                                             isError: true, mode: "js"))
                return
            }
            if trimmed == ".exit" || trimmed == "exit" || trimmed == "shell" {
                isJSMode = false
                appendEntry54(TerminalEntry(prompt: "js>", command: trimmed,
                                             output: "Kembali ke mode mini-shell.", isError: false, mode: "js"))
                return
            }
            if trimmed == ".reset" {
                JSRuntimeEngine.shared.resetREPL()
                appendEntry54(TerminalEntry(prompt: "js>", command: trimmed,
                                             output: "JS REPL direset.", isError: false, mode: "js"))
                return
            }
            if trimmed == "clear" {
                clearScreen()
                return
            }
            isRunning = true
            let blockPriv = blockPrivateHostsProvider?() ?? true
            let res = await JSRuntimeEngine.shared.evaluateREPL(code: trimmed, blockPrivateHosts: blockPriv)
            isRunning = false
            // RONDE136_SHELL_RESTORE_GATE: hasil dunia lama yang
            // menyeberang swap tidak ditampilkan/dicatat activity.
            if Self.restoreCrossed136(generation: generation136) {
                appendEntry54(TerminalEntry(
                    prompt: "js>", command: trimmed,
                    output: Self.restoreHeldText136,
                    isError: true, mode: "js"))
                return
            }
            let entry = TerminalEntry(prompt: "js>", command: trimmed,
                                      output: res.output, isError: res.isError, mode: "js")
            appendEntry54(entry)
            onCommandLogged?(entry)
            return
        }

        if trimmed == "js" {
            if headlessIntentMode {
                appendEntry54(TerminalEntry(prompt: promptLabel, command: trimmed,
                                             output: "JS_BLOCKED_IN_HEADLESS_INTENT",
                                             isError: true, mode: "shell"))
                return
            }
            isJSMode = true
            appendEntry54(TerminalEntry(
                prompt: promptLabel,
                command: trimmed,
                output: "\u{001B}[33mMasuk ke JavaScriptCore REPL.\u{001B}[0m Tersedia: fs.*, http.*, crypto.*, console.log.\nKetik \u{001B}[36m.exit\u{001B}[0m untuk kembali ke shell, \u{001B}[36m.reset\u{001B}[0m untuk reset state.",
                isError: false,
                mode: "shell"
            ))
            return
        }

        let currentPrompt = promptLabel
        isRunning = true
        let (out, isErr, didClear) = await executeLine(trimmed)
        isRunning = false
        // RONDE136_SHELL_RESTORE_GATE: sejajar jalur REPL di atas.
        if !didClear,
           Self.restoreCrossed136(generation: generation136) {
            appendEntry54(TerminalEntry(
                prompt: currentPrompt, command: trimmed,
                output: Self.restoreHeldText136,
                isError: true, mode: "shell"))
            return
        }
        if didClear {
            clearScreen()
        } else {
            let entry = TerminalEntry(prompt: currentPrompt, command: trimmed,
                                      output: out, isError: isErr, mode: "shell")
            appendEntry54(entry)
            onCommandLogged?(entry)
        }
    }

    /// Perintah terlarang mode headless + kode penolakannya.
    /// Ronde 29 (C7): dievaluasi pada argv[0] basename lowercase
    /// sesudah tokenizer membuka kutip/escape tiap segmen, jadi
    /// "curl", 'js', c"u"rl, \curl, dan /usr/bin/curl semua
    /// tertolak sama seperti curl/js/agent polos.
    nonisolated static func headlessBlockedCode(in line: String) -> String? {
        // Pisah segmen pada ; && || | & newline dan pembuka subshell/
        // substitusi di luar kutip; escape backslash dihormati agar
        // \; tidak memisah segmen dan \curl tetap satu token.
        var segments: [String] = []
        var cur = ""
        var inSingle = false
        var inDouble = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\\" && !inSingle, i + 1 < chars.count {
                cur.append(c); cur.append(chars[i + 1]); i += 2; continue
            }
            if c == "'" && !inDouble { inSingle.toggle(); cur.append(c); i += 1; continue }
            if c == "\"" && !inSingle { inDouble.toggle(); cur.append(c); i += 1; continue }
            if !inSingle && !inDouble {
                if c == ";" || c == "|" || c == "&" || c == "\n" || c == "`" {
                    if (c == "|" || c == "&") && i + 1 < chars.count && chars[i + 1] == c { i += 1 }
                    segments.append(cur); cur = ""; i += 1; continue
                }
                if c == "(" {
                    segments.append(cur); cur = ""; i += 1; continue
                }
            }
            cur.append(c); i += 1
        }
        segments.append(cur)
        for seg in segments {
            // Tokenizer membuka kutip/unescape: "curl" -> curl,
            // c"u"rl -> curl, \curl -> curl.
            var tokens = tokenize(seg)
            // Lewati penugasan env di depan (FOO=bar curl ...) dan
            // sisa pembuka substitusi ($ di depan segmen $(...)).
            while let first = tokens.first,
                  first == "$" || first.range(
                      of: #"^[A-Za-z_][A-Za-z0-9_]*="#,
                      options: .regularExpression) != nil {
                tokens.removeFirst()
            }
            guard let argv0 = tokens.first else { continue }
            let base = (argv0 as NSString).lastPathComponent.lowercased()
            switch base {
            case "agent": return "UNSUPPORTED_IN_HEADLESS_INTENT"
            case "curl": return "NETWORK_BLOCKED_IN_HEADLESS_INTENT"
            case "js": return "JS_BLOCKED_IN_HEADLESS_INTENT"
            default: continue
            }
        }
        return nil
    }

    /// Ronde 29 (C7) guard sink: handler curl/js/agent sendiri
    /// menolak mode headless, bukan hanya gerbang executeForTool —
    /// jalur executeLine/expandEnvVars tidak bisa melewatinya.
    private func headlessSinkBlock(for command: String) -> (String, Bool)? {
        guard headlessIntentMode else { return nil }
        switch (command as NSString).lastPathComponent.lowercased() {
        case "curl": return ("NETWORK_BLOCKED_IN_HEADLESS_INTENT", true)
        case "js": return ("JS_BLOCKED_IN_HEADLESS_INTENT", true)
        case "agent": return ("UNSUPPORTED_IN_HEADLESS_INTENT", true)
        default: return nil
        }
    }

    /// Dipakai oleh tool agent `shell_exec` maupun automation.
    func executeForTool(_ commandLine: String) async -> (String, Bool) {
        // RONDE136_SHELL_RESTORE_GATE: pertahanan di pintu shell
        // sendiri; gate hulu (125/129/131/135) bisa dilewati
        // fence yang mulai sesudah cek hulu.
        guard !Self.restoreBlocked136 else {
            return (Self.restoreHeldText136, true)
        }
        let generation136 = PersistenceStore.currentRestoreGeneration
        if headlessIntentMode,
           let code = Self.headlessBlockedCode(in: commandLine) {
            onToolExecution?(commandLine, code, true)
            return (code, true)
        }
        let (out, isErr, _) = await executeLine(commandLine)
        // RONDE136_SHELL_RESTORE_GATE: output menyeberang swap
        // ditahan utuh, bukan diteruskan ke pemanggil/terminal.
        guard !Self.restoreCrossed136(generation: generation136) else {
            return (Self.restoreHeldText136, true)
        }
        onToolExecution?(commandLine, out, isErr)
        return (Self.stripANSI(out), isErr)
    }

    // MARK: - Parser Chaining (&&, ;), Pipe (|), Redirect (>, >>)

    private struct ChainSegment {
        let raw: String
        let onlyIfPrevSucceeded: Bool
    }

    /// RONDE54_TERMINAL_ENTRIES_CAP: entri terminal maks 200 terakhir.
    private func appendEntry54(_ entry: TerminalEntry) {
        entries.append(entry)
        if entries.count > 200 {
            entries.removeFirst(entries.count - 200)
        }
    }

    private func executeLine(_ line: String) async -> (String, Bool, Bool) {
        let generation136 = PersistenceStore.currentRestoreGeneration
        let segments = Self.splitChains(line)
        var outputs: [String] = []
        var outputsBytes54 = 0
        var lastFailed = false
        var didClear = false

        for seg in segments {
            if seg.onlyIfPrevSucceeded && lastFailed {
                break
            }
            let trimmed = seg.raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed == "clear" {
                didClear = true
                outputs.removeAll()
                outputsBytes54 = 0
                lastFailed = false
                continue
            }
            // RONDE136_SHELL_RESTORE_GATE: fence bisa mulai saat
            // segmen sebelumnya di-await (curl/agent); sisa rantai
            // ditahan, bukan jalan di tengah swap.
            if Self.restoreCrossed136(generation: generation136) {
                outputs.append(Self.restoreHeldText136)
                lastFailed = true
                break
            }
            let (segOut, segErr) = await executePipelineAndRedirect(trimmed)
            if !segOut.isEmpty {
                // RONDE54_SHELL_TOTAL_CAP: akumulasi segmen berantai
                // dicap maxOutputBytes total, bukan per segmen.
                let remaining54 = Self.maxOutputBytes - outputsBytes54
                if remaining54 <= 0 {
                    outputs.append("[...output dipotong pada \(Self.maxOutputBytes / 1024)KB total RONDE54_SHELL_TOTAL_CAP...]")
                    lastFailed = segErr
                    break
                }
                if segOut.utf8.count > remaining54 {
                    outputs.append(String(
                        decoding: Array(segOut.utf8.prefix(remaining54)),
                        as: UTF8.self)
                        + "\n[...output dipotong pada \(Self.maxOutputBytes / 1024)KB total RONDE54_SHELL_TOTAL_CAP...]")
                    lastFailed = segErr
                    break
                }
                outputs.append(segOut)
                outputsBytes54 += segOut.utf8.count + 1
            }
            lastFailed = segErr
        }

        return (outputs.joined(separator: "\n"), lastFailed, didClear && outputs.isEmpty)
    }

    private func executePipelineAndRedirect(_ segment: String) async -> (String, Bool) {
        let generation136 = PersistenceStore.currentRestoreGeneration
        let (pipelinePart, redirectTarget, appendRedirect) = Self.extractRedirect(segment)
        let pipeStages = Self.splitUnquoted(pipelinePart, separator: "|")
        var currentStdin = ""
        var isErr = false

        for (idx, stageRaw) in pipeStages.enumerated() {
            let expanded = expandEnvVars(stageRaw.trimmingCharacters(in: .whitespacesAndNewlines))
            let tokens = Self.tokenize(expanded)
            guard !tokens.isEmpty else { continue }
            // RONDE136_SHELL_RESTORE_GATE: sejajar rantai segmen;
            // stage berikutnya tidak mulai di fence/generasi basi.
            if Self.restoreCrossed136(generation: generation136) {
                return (Self.restoreHeldText136, true)
            }
            let (out, err) = await runSingleCommand(tokens: tokens, stdin: idx == 0 ? nil : currentStdin)
            currentStdin = out
            if err {
                isErr = true
                break
            }
        }

        if !isErr, let target = redirectTarget {
            do {
                let cleanOut = Self.stripANSI(currentStdin)
                let generation = PersistenceStore.currentRestoreGeneration // RONDE40_WORKSPACE_EPOCH
                let url = try WorkspaceFS.resolveSafeURL(target, cwd: cwd)
                // RONDE39_WRITE_GATE: seluruh mutasi redirect di gate.
                try WorkspaceFS.mutate(generation: generation) {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Ronde 16: redirect ber-cap total 8MB + DiskGuard;
                // >> append sungguhan via FileHandle (bukan baca-tulis
                // ulang), penolakan tidak menyentuh file lama.
                if appendRedirect {
                    if !FileManager.default.fileExists(atPath: url.path) {
                        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                            throw NSError(domain: "workspace", code: 500, userInfo: [NSLocalizedDescriptionKey: "gagal membuat file target"])
                        }
                    }
                    let existingSize = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
                    var sep = ""
                    if existingSize > 0, let reader = try? FileHandle(forReadingFrom: url) {
                        defer { try? reader.close() }
                        try? reader.seek(toOffset: UInt64(existingSize - 1))
                        let last = (try? reader.read(upToCount: 1)) ?? Data()
                        if last != Data([0x0A]) { sep = "\n" }
                    }
                    guard existingSize + sep.utf8.count + cleanOut.utf8.count <= DiskGuard.redirectMaxBytes else {
                        throw NSError(domain: "workspace", code: 413, userInfo: [NSLocalizedDescriptionKey: ">> melebihi cap total 8MB, ditolak; file lama utuh."])
                    }
                    try DiskGuard.requireFree(neededBytes: Int64(sep.utf8.count + cleanOut.utf8.count))
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Data((sep + cleanOut).utf8))
                } else {
                    guard cleanOut.utf8.count <= DiskGuard.redirectMaxBytes else {
                        throw NSError(domain: "workspace", code: 413, userInfo: [NSLocalizedDescriptionKey: "> melebihi cap 8MB, ditolak; file lama utuh."])
                    }
                    try DiskGuard.requireFree(neededBytes: Int64(cleanOut.utf8.count))
                    try cleanOut.write(to: url, atomically: true, encoding: .utf8)
                }
                }
                return ("", false)
            } catch {
                return ("Error redirect: \(error.localizedDescription)", true)
            }
        }

        // RONDE54_SHELL_TOTAL_CAP: output akhir tanpa redirect dicap
        // (head/diff/base64/jq yang bypass cappedOutput ikut tertutup);
        // jalur redirect tetap cap 8MB-nya sendiri di atas.
        return (Self.cappedOutput(currentStdin), isErr)
    }

    private func expandEnvVars(_ input: String) -> String {
        var result = input
        for (k, v) in envVars {
            result = result.replacingOccurrences(of: "${\(k)}", with: v)
            result = result.replacingOccurrences(of: "$\(k)", with: v)
        }
        return result
    }

    private static func splitChains(_ input: String) -> [ChainSegment] {
        var res: [ChainSegment] = []
        var cur = ""
        var inSingle = false
        var inDouble = false
        var onlyIfOK = false
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "'" && !inDouble { inSingle.toggle(); cur.append(c); i += 1; continue }
            if c == "\"" && !inSingle { inDouble.toggle(); cur.append(c); i += 1; continue }
            if !inSingle && !inDouble {
                if c == ";" {
                    res.append(ChainSegment(raw: cur, onlyIfPrevSucceeded: onlyIfOK))
                    cur = ""
                    onlyIfOK = false
                    i += 1
                    continue
                }
                if c == "&" && i + 1 < chars.count && chars[i + 1] == "&" {
                    res.append(ChainSegment(raw: cur, onlyIfPrevSucceeded: onlyIfOK))
                    cur = ""
                    onlyIfOK = true
                    i += 2
                    continue
                }
            }
            cur.append(c)
            i += 1
        }
        if !cur.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            res.append(ChainSegment(raw: cur, onlyIfPrevSucceeded: onlyIfOK))
        }
        return res
    }

    private static func splitUnquoted(_ input: String, separator: Character) -> [String] {
        var parts: [String] = []
        var cur = ""
        var inSingle = false
        var inDouble = false
        for c in input {
            if c == "'" && !inDouble { inSingle.toggle(); cur.append(c); continue }
            if c == "\"" && !inSingle { inDouble.toggle(); cur.append(c); continue }
            if !inSingle && !inDouble && c == separator {
                parts.append(cur)
                cur = ""
                continue
            }
            cur.append(c)
        }
        parts.append(cur)
        return parts
    }

    private static func extractRedirect(_ input: String) -> (String, String?, Bool) {
        var inSingle = false
        var inDouble = false
        let chars = Array(input)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "'" && !inDouble { inSingle.toggle(); i += 1; continue }
            if c == "\"" && !inSingle { inDouble.toggle(); i += 1; continue }
            if !inSingle && !inDouble && c == ">" {
                let isAppend = (i + 1 < chars.count && chars[i + 1] == ">")
                let left = String(chars[..<i])
                let rightStart = isAppend ? (i + 2) : (i + 1)
                let rightRaw = rightStart < chars.count ? String(chars[rightStart...]) : ""
                let targetTokens = tokenize(rightRaw)
                return (left, targetTokens.first, isAppend)
            }
            i += 1
        }
        return (input, nil, false)
    }

    nonisolated static func tokenize(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false

        for ch in input {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                continue
            }
            if ch.isWhitespace && !inSingle && !inDouble {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    // MARK: - Implementasi Perintah

    private func runSingleCommand(tokens: [String], stdin: String?) async -> (String, Bool) {
        let cmd = tokens[0]
        if let blocked = headlessSinkBlock(for: cmd) { return blocked }
        let args = Array(tokens.dropFirst())
        let fm = FileManager.default

        do {
            switch cmd {
            case "help":
                return (Self.helpText, false)

            case "pwd":
                return ("/" + cwd, false)

            case "whoami":
                return ("bayu (iOS Sandbox Workspace)", false)

            case "uname":
                return ("Darwin-iOS-Sandbox arm64 BAYYBAYS-v2", false)

            case "date":
                let df = DateFormatter()
                df.locale = Locale(identifier: "id_ID")
                df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss ZZZZ"
                return (df.string(from: Date()), false)

            case "env":
                return (envVars.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: "\n"), false)

            case "export":
                for a in args {
                    if let eq = a.firstIndex(of: "=") {
                        let k = String(a[..<eq]).trimmingCharacters(in: .whitespaces)
                        let v = String(a[a.index(after: eq)...])
                        if !k.isEmpty { envVars[k] = v }
                    }
                }
                return ("", false)

            case "echo":
                return (args.joined(separator: " "), false)

            case "cd":
                let target = args.first ?? ""
                let url = try WorkspaceFS.resolveSafeURL(target, cwd: cwd)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                    return ("cd: direktori tidak ditemukan: \(target)", true)
                }
                cwd = WorkspaceFS.relativeDisplayPath(for: url)
                return ("", false)

            case "ls":
                let showAll = args.contains { $0.hasPrefix("-") && $0.contains("a") }
                let showLong = args.contains { $0.hasPrefix("-") && $0.contains("l") }
                let pathArg = args.first { !$0.hasPrefix("-") } ?? "."
                let url = try WorkspaceFS.resolveSafeURL(pathArg, cwd: cwd)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                    return ("ls: tidak ditemukan: \(pathArg)", true)
                }
                if !isDir.boolValue {
                    return (url.lastPathComponent, false)
                }
                let (listed, listTruncated) = try CappedEnumeration.shallowList(
                    at: url, maxItems: CappedEnumeration.shellListMaxItems)
                var items = listed
                if !showAll {
                    items.removeAll { $0.lastPathComponent.hasPrefix(".") }
                }
                items.sort { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
                if items.isEmpty { return ("(kosong)", false) }

                let df = DateFormatter()
                df.dateFormat = "dd-MMM HH:mm"
                let lines = items.map { item -> String in
                    let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                    let dirFlag = vals?.isDirectory ?? false
                    let nameDisplay = dirFlag
                        ? "\u{001B}[36m\(item.lastPathComponent)/\u{001B}[0m"
                        : item.lastPathComponent
                    if showLong {
                        let size = vals?.fileSize ?? 0
                        let mtime = vals?.contentModificationDate.map { df.string(from: $0) } ?? "—"
                        let typeChar = dirFlag ? "d" : "-"
                        return String(format: "%@rw-r--r-- %8d  %@  %@", typeChar, size, mtime, nameDisplay)
                    }
                    return nameDisplay
                }
                var out = lines.joined(separator: showLong ? "\n" : "  ")
                if listTruncated {
                    out += "\n[TRUNCATED: ls dibatasi \(CappedEnumeration.shellListMaxItems) item pertama]"
                }
                return (Self.cappedOutput(out), false)

            case "tree":
                let pathArg = args.first { !$0.hasPrefix("-") } ?? "."
                let url = try WorkspaceFS.resolveSafeURL(pathArg, cwd: cwd)
                var out: [String] = ["\u{001B}[36m\(pathArg)\u{001B}[0m"]
                var treeTruncated = false
                Self.buildTree(at: url, prefix: "", lines: &out, depth: 0, maxDepth: 4,
                               truncated: &treeTruncated)
                if treeTruncated {
                    out.append("[TRUNCATED: tree dibatasi \(CappedEnumeration.treeMaxLines) baris / \(CappedEnumeration.treeMaxEntriesPerDir) entri per direktori]")
                }
                return (Self.cappedOutput(out.joined(separator: "\n")), false)

            case "cat":
                let files = args.filter { !$0.hasPrefix("-") }
                if files.isEmpty {
                    return (Self.cappedOutput(stdin ?? ""), false)
                }
                var chunks: [String] = []
                var totalBytes = 0
                var truncated = false
                for f in files {
                    let url = try WorkspaceFS.resolveSafeURL(f, cwd: cwd)
                    let remaining = Self.maxOutputBytes - totalBytes
                    if remaining <= 0 { truncated = true; break }
                    let (text, wasTruncated) = try Self.cappedReadText(at: url, maxBytes: remaining)
                    chunks.append(text)
                    totalBytes += text.utf8.count
                    if wasTruncated { truncated = true; break }
                }
                var out = chunks.joined(separator: "\n")
                if truncated { out += "\n[...output dipotong pada \(Self.maxOutputBytes / 1024)KB...]" }
                return (out, false)

            case "head", "tail":
                var count = 10
                var fileArgs: [String] = []
                var idx = 0
                while idx < args.count {
                    if args[idx] == "-n", idx + 1 < args.count, let n = Int(args[idx + 1]) {
                        count = max(n, 1)
                        idx += 2
                    } else if args[idx].hasPrefix("-"), let n = Int(args[idx].dropFirst()) {
                        count = max(n, 1)
                        idx += 1
                    } else {
                        fileArgs.append(args[idx])
                        idx += 1
                    }
                }
                let text: String
                if let first = fileArgs.first {
                    let url = try WorkspaceFS.resolveSafeURL(first, cwd: cwd)
                    text = try CappedFile.text(at: url, maxBytes: CappedFile.textMaxBytes)
                } else {
                    text = stdin ?? ""
                }
                let lines = text.components(separatedBy: "\n")
                let slice = cmd == "head" ? Array(lines.prefix(count)) : Array(lines.suffix(count))
                return (slice.joined(separator: "\n"), false)

            case "wc":
                let flags = args.filter { $0.hasPrefix("-") }.joined()
                let fileArgs = args.filter { !$0.hasPrefix("-") }
                let text: String
                if let f = fileArgs.first {
                    let url = try WorkspaceFS.resolveSafeURL(f, cwd: cwd)
                    text = try CappedFile.text(at: url, maxBytes: CappedFile.textMaxBytes)
                } else {
                    text = stdin ?? ""
                }
                let clean = Self.stripANSI(text)
                let lines = clean.isEmpty ? 0 : clean.components(separatedBy: "\n").count
                let words = clean.split(whereSeparator: \.isWhitespace).count
                let bytes = clean.utf8.count
                if flags.contains("l") && !flags.contains("w") && !flags.contains("c") { return ("\(lines)", false) }
                if flags.contains("w") && !flags.contains("l") && !flags.contains("c") { return ("\(words)", false) }
                if flags.contains("c") && !flags.contains("l") && !flags.contains("w") { return ("\(bytes)", false) }
                return ("\(lines) baris, \(words) kata, \(bytes) byte", false)

            case "touch":
                guard args.first != nil else { return ("touch: butuh nama file", true) }
                let generation = PersistenceStore.currentRestoreGeneration // RONDE40_WORKSPACE_EPOCH
                try WorkspaceFS.mutate(generation: generation) {
                    for f in args {
                        let url = try WorkspaceFS.resolveSafeURL(f, cwd: cwd)
                        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        if !fm.fileExists(atPath: url.path) {
                            try "".write(to: url, atomically: true, encoding: .utf8)
                        }
                    }
                }
                return ("", false)

            case "mkdir":
                let dirs = args.filter { !$0.hasPrefix("-") }
                guard !dirs.isEmpty else { return ("mkdir: butuh nama direktori", true) }
                let generation = PersistenceStore.currentRestoreGeneration // RONDE40_WORKSPACE_EPOCH
                try WorkspaceFS.mutate(generation: generation) {
                    for d in dirs {
                        let url = try WorkspaceFS.resolveSafeURL(d, cwd: cwd)
                        try fm.createDirectory(at: url, withIntermediateDirectories: true)
                    }
                }
                return ("", false)

            case "rm":
                let targets = args.filter { !$0.hasPrefix("-") }
                guard !targets.isEmpty else { return ("rm: butuh path target", true) }
                let recursive = args.contains { $0.hasPrefix("-") && ($0.contains("r") || $0.contains("R")) }
                let force = args.contains { $0.hasPrefix("-") && $0.contains("f") }
                let generation = PersistenceStore.currentRestoreGeneration // RONDE40_WORKSPACE_EPOCH: sebelum scan target
                let cwdURL = try WorkspaceFS.resolveSafeURL(cwd.isEmpty ? "." : cwd)
                // Validasi SEMUA target dulu; tidak ada yang terhapus bila
                // satu target saja tidak valid.
                var validated: [URL] = []
                for t in targets {
                    var normalized = t
                    while normalized.count > 1 && normalized.hasSuffix("/") { normalized.removeLast() }
                    if ["", ".", "..", "/", "~"].contains(normalized) {
                        return ("rm: dilarang menghapus '\(t)'", true)
                    }
                    let url = try WorkspaceFS.resolveSafeURLPreservingLastComponent(t, cwd: cwd)
                    if url.path == WorkspaceFS.rootURL.path || url.path == cwdURL.path {
                        return ("rm: dilarang menghapus root/direktori kerja workspace", true)
                    }
                    if fm.fileExists(atPath: url.path) || WorkspaceFS.isSymlink(url) {
                        var isDir: ObjCBool = false
                        _ = fm.fileExists(atPath: url.path, isDirectory: &isDir)
                        if isDir.boolValue && !recursive && !WorkspaceFS.isSymlink(url) {
                            return ("rm: '\(t)' adalah direktori (pakai rm -r)", true)
                        }
                        if !validated.contains(where: { $0.path == url.path }) {
                            validated.append(url)
                        }
                    } else if !force {
                        return ("rm: tidak ditemukan: \(t)", true)
                    }
                }
                // Terdalam dulu agar target di dalam target lain tidak error.
                try WorkspaceFS.mutate(generation: generation) {
                    for url in validated.sorted(by: { $0.path.count > $1.path.count }) {
                        if fm.fileExists(atPath: url.path) || WorkspaceFS.isSymlink(url) {
                            try fm.removeItem(at: url)
                        }
                    }
                }
                return ("", false)

            case "cp", "mv":
                let paths = args.filter { !$0.hasPrefix("-") }
                guard paths.count >= 2 else { return ("\(cmd): butuh sumber dan tujuan", true) }
                let generation = PersistenceStore.currentRestoreGeneration // RONDE40_WORKSPACE_EPOCH: sebelum resolve/scan cp-mv
                let src = try WorkspaceFS.resolveSafeURLPreservingLastComponent(paths[0], cwd: cwd)
                guard fm.fileExists(atPath: src.path) || WorkspaceFS.isSymlink(src) else {
                    return ("\(cmd): sumber tidak ditemukan: \(paths[0])", true)
                }
                var dst = try WorkspaceFS.resolveSafeURL(paths[1], cwd: cwd)
                var dstIsDir: ObjCBool = false
                if fm.fileExists(atPath: dst.path, isDirectory: &dstIsDir), dstIsDir.boolValue {
                    dst = try WorkspaceFS.canonicalValidatedURL(
                        dst.appendingPathComponent(src.lastPathComponent).standardizedFileURL,
                        root: WorkspaceFS.rootURL)
                }
                if src.path == dst.path {
                    return ("\(cmd): sumber dan tujuan sama, tidak ada yang diubah", true)
                }
                var srcIsDir: ObjCBool = false
                _ = fm.fileExists(atPath: src.path, isDirectory: &srcIsDir)
                if srcIsDir.boolValue && dst.path.hasPrefix(src.path + "/") {
                    return ("\(cmd): tidak bisa menyalin direktori ke dalam dirinya sendiri", true)
                }
                // Ronde 16: cp wajib pra-cek ukuran/jumlah/symlink +
                // DiskGuard sebelum byte pertama disalin. mv sesama
                // workspace (satu volume) tidak menambah pemakaian disk.
                if cmd == "cp" {
                    if WorkspaceFS.isSymlink(src) {
                        return ("cp: sumber symlink ditolak demi keamanan sandbox", true)
                    }
                    var totalBytes: Int64 = 0
                    var fileCount = 0
                    if srcIsDir.boolValue {
                        guard let enumerator = fm.enumerator(
                            at: src,
                            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey],
                            options: []) else {
                            return ("cp: gagal memindai direktori sumber", true)
                        }
                        for case let item as URL in enumerator {
                            let vals = try? item.resourceValues(
                                forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                            if vals?.isSymbolicLink == true {
                                return ("cp: pohon sumber mengandung symlink, ditolak demi keamanan sandbox", true)
                            }
                            if vals?.isRegularFile == true {
                                fileCount += 1
                                totalBytes += Int64(vals?.fileSize ?? 0)
                                if fileCount > DiskGuard.copyMaxFiles
                                    || totalBytes > DiskGuard.copyMaxBytes {
                                    return ("cp: melebihi cap 256MB/2000 file, ditolak sebelum menyalin", true)
                                }
                            }
                        }
                    } else {
                        fileCount = 1
                        totalBytes = Int64((try? src.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                        if totalBytes > DiskGuard.copyMaxBytes {
                            return ("cp: file melebihi cap 256MB, ditolak sebelum menyalin", true)
                        }
                    }
                    try DiskGuard.requireFree(neededBytes: totalBytes)
                }
                // RONDE39_WRITE_GATE: mutasi cp/mv final di gate;
                // return di dalam closure hanya keluar dari closure.
                var movedDirectly = false
                try WorkspaceFS.mutate(generation: generation) {
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                if cmd == "mv" && !fm.fileExists(atPath: dst.path) {
                    try fm.moveItem(at: src, to: dst)
                    movedDirectly = true
                    return
                }
                // Jangan hapus dst sebelum salinan siap: salin/pindah ke temp
                // di direktori yang sama, lalu replace atomik-ish.
                let temp = dst.deletingLastPathComponent()
                    .appendingPathComponent(".bays-tmp-\(UUID().uuidString)")
                do {
                    if cmd == "cp" {
                        try fm.copyItem(at: src, to: temp)
                    } else {
                        try fm.moveItem(at: src, to: temp)
                    }
                    if fm.fileExists(atPath: dst.path) {
                        _ = try fm.replaceItemAt(dst, withItemAt: temp)
                    } else {
                        try fm.moveItem(at: temp, to: dst)
                    }
                } catch {
                    // Pulihkan mv bila temp masih ada dan src sudah kosong.
                    if cmd == "mv" && fm.fileExists(atPath: temp.path) && !fm.fileExists(atPath: src.path) {
                        try? fm.moveItem(at: temp, to: src)
                    } else {
                        try? fm.removeItem(at: temp)
                    }
                    throw error
                }
                }
                _ = movedDirectly
                return ("", false)

            case "stat":
                guard let target = args.first else { return ("stat: butuh nama file", true) }
                let url = try WorkspaceFS.resolveSafeURL(target, cwd: cwd)
                let attrs = try fm.attributesOfItem(atPath: url.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let type = (attrs[.type] as? FileAttributeType) == .typeDirectory ? "directory" : "file"
                let mod = (attrs[.modificationDate] as? Date)?.formatted() ?? "—"
                return ("File: \(target)\nTipe: \(type)\nUkuran: \(size) byte\nUbah: \(mod)", false)

            case "diff":
                let files = args.filter { !$0.hasPrefix("-") }
                guard files.count >= 2 else { return ("diff: butuh 2 nama file", true) }
                let a = try CappedFile.text(at: WorkspaceFS.resolveSafeURL(files[0], cwd: cwd), maxBytes: CappedFile.textMaxBytes)
                    .components(separatedBy: "\n")
                let b = try CappedFile.text(at: WorkspaceFS.resolveSafeURL(files[1], cwd: cwd), maxBytes: CappedFile.textMaxBytes)
                    .components(separatedBy: "\n")
                if a == b { return ("(identik)", false) }
                var out: [String] = ["--- \(files[0])", "+++ \(files[1])"]
                let maxLen = max(a.count, b.count)
                for i in 0..<maxLen {
                    let la = i < a.count ? a[i] : nil
                    let lb = i < b.count ? b[i] : nil
                    if la != lb {
                        if let la { out.append("\u{001B}[31m- [\(i + 1)] \(la)\u{001B}[0m") }
                        if let lb { out.append("\u{001B}[32m+ [\(i + 1)] \(lb)\u{001B}[0m") }
                    }
                }
                return (out.prefix(200).joined(separator: "\n"), false)

            case "grep":
                let ignoreCase = args.contains { $0.hasPrefix("-") && $0.contains("i") }
                let showLineNum = args.contains { $0.hasPrefix("-") && $0.contains("n") }
                let recursive = args.contains { $0.hasPrefix("-") && $0.contains("r") }
                let nonFlags = args.filter { !$0.hasPrefix("-") }
                guard let pattern = nonFlags.first else { return ("grep: butuh pola pencarian", true) }
                // Ronde 30 (C8): grep sinkron di MainActor — pola
                // katastrofik (nested quantifier mis. (a+)+) ditolak,
                // baris yang dimatch dibatasi 4096 char, dan ada
                // deadline total yang dicek antar baris/file agar UI
                // tidak membeku. Satu match per baris tetap terbatas
                // oleh cap baris + penolakan pola di atas.
                let nestedQuantifier = try? NSRegularExpression(
                    pattern: #"\([^)]*[+*][^)]*\)\s*(?:[+*]|\{\d)"#)
                let patternRange = NSRange(pattern.startIndex..<pattern.endIndex, in: pattern)
                if pattern.count > 512
                    || nestedQuantifier?.firstMatch(in: pattern, range: patternRange) != nil {
                    return ("GREP_PATTERN_TOO_COMPLEX: pola grep terlalu kompleks (nested quantifier / terlalu panjang). Sederhanakan pola.", true)
                }
                let regexOpts: NSRegularExpression.Options = ignoreCase ? [.caseInsensitive] : []
                let regex = try NSRegularExpression(pattern: pattern, options: regexOpts)
                let grepDeadline = Date().addingTimeInterval(5)
                var grepTimedOut = false

                func matchLines(in text: String, prefix: String = "") -> [String] {
                    let clean = Self.stripANSI(text)
                    var hits: [String] = []
                    for (idx, line) in clean.components(separatedBy: "\n").enumerated() {
                        if idx % 256 == 0, Date() > grepDeadline {
                            grepTimedOut = true
                            break
                        }
                        let clipped = line.count > 4096 ? String(line.prefix(4096)) : line
                        let range = NSRange(clipped.startIndex..<clipped.endIndex, in: clipped)
                        if regex.firstMatch(in: clipped, range: range) != nil {
                            let ln = showLineNum ? "\(idx + 1):" : ""
                            let pf = prefix.isEmpty ? "" : "\(prefix):"
                            let suffix = clipped.count < line.count ? "…[baris dipotong 4096 char]" : ""
                            hits.append("\(pf)\(ln)\(clipped)\(suffix)")
                        }
                    }
                    return hits
                }

                let paths = Array(nonFlags.dropFirst())
                if paths.isEmpty {
                    var hits = matchLines(in: stdin ?? "")
                    if grepTimedOut { hits.append("[...grep berhenti: deadline 5 detik...]") }
                    return (Self.cappedOutput(hits.joined(separator: "\n")), false)
                }
                var allHits: [String] = []
                var hitsBytes = 0
                var truncated = false
                var filesScanned = 0
                for p in paths {
                    if truncated || grepTimedOut { break }
                    if Date() > grepDeadline { grepTimedOut = true; break }
                    let url = try WorkspaceFS.resolveSafeURL(p, cwd: cwd)
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        guard recursive else { continue }
                        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
                            for case let fileURL as URL in enumerator {
                                // Lewati symlink keluar root & jangan turuni
                                // direktori symlink (siklus/duplikat).
                                if !WorkspaceFS.isCanonicalInsideRoot(fileURL) {
                                    enumerator.skipDescendants()
                                    continue
                                }
                                if WorkspaceFS.isSymlink(fileURL) {
                                    // Symlink ke direktori: jangan dituruni
                                    // (siklus). Symlink ke file di dalam root
                                    // tetap dibaca di bawah.
                                    var linkIsDir: ObjCBool = false
                                    if fm.fileExists(atPath: fileURL.path, isDirectory: &linkIsDir),
                                       linkIsDir.boolValue {
                                        enumerator.skipDescendants()
                                        continue
                                    }
                                }
                                let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
                                guard vals?.isRegularFile == true || WorkspaceFS.isSymlink(fileURL) else { continue }
                                filesScanned += 1
                                if filesScanned > CappedEnumeration.grepMaxFilesScanned {
                                    truncated = true; break
                                }
                                if let (content, _) = try? Self.cappedReadText(at: fileURL, maxBytes: Self.maxOutputBytes),
                                   !content.contains("\0") {  // skip binary
                                    let rel = WorkspaceFS.relativeDisplayPath(for: fileURL)
                                    for hit in matchLines(in: content, prefix: rel) {
                                        hitsBytes += hit.utf8.count + 1
                                        if hitsBytes > Self.maxOutputBytes
                                            || allHits.count >= CappedEnumeration.grepMaxHits {
                                            truncated = true; break
                                        }
                                        allHits.append(hit)
                                    }
                                }
                                if truncated { break }
                            }
                        }
                    } else if let (content, _) = try? Self.cappedReadText(at: url, maxBytes: Self.maxOutputBytes) {
                        for hit in matchLines(in: content, prefix: paths.count > 1 ? p : "") {
                            hitsBytes += hit.utf8.count + 1
                            if hitsBytes > Self.maxOutputBytes { truncated = true; break }
                            allHits.append(hit)
                        }
                    }
                }
                var out = allHits.joined(separator: "\n")
                if truncated { out += "\n[...output dipotong pada \(Self.maxOutputBytes / 1024)KB...]" }
                if grepTimedOut { out += "\n[...grep berhenti: deadline 5 detik...]" }
                return (out, false)

            case "find":
                let nonFlags = args.filter { !$0.hasPrefix("-") }
                var startPath = "."
                var nameFilter: String? = nil
                var i = 0
                while i < args.count {
                    if args[i] == "-name", i + 1 < args.count {
                        nameFilter = args[i + 1].replacingOccurrences(of: "*", with: "")
                        i += 2
                    } else {
                        if !args[i].hasPrefix("-") && startPath == "." { startPath = args[i] }
                        i += 1
                    }
                }
                if nameFilter == nil, nonFlags.count >= 2 { nameFilter = nonFlags[1] }
                let startURL = try WorkspaceFS.resolveSafeURL(startPath, cwd: cwd)
                var results: [String] = []
                var scanned = 0
                var findTruncated = false
                if let enumerator = fm.enumerator(at: startURL,
                        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                    for case let itemURL as URL in enumerator {
                        // Jangan turuni direktori symlink (siklus/keluar root).
                        if WorkspaceFS.isSymlink(itemURL) {
                            var linkIsDir: ObjCBool = false
                            if fm.fileExists(atPath: itemURL.path, isDirectory: &linkIsDir),
                               linkIsDir.boolValue {
                                enumerator.skipDescendants()
                            }
                        }
                        scanned += 1
                        if scanned > CappedEnumeration.findMaxScanned {
                            findTruncated = true; break
                        }
                        let rel = WorkspaceFS.relativeDisplayPath(for: itemURL)
                        if let nf = nameFilter, !nf.isEmpty {
                            if itemURL.lastPathComponent.localizedCaseInsensitiveContains(nf) {
                                results.append(rel)
                            }
                        } else {
                            results.append(rel)
                        }
                        if results.count >= CappedEnumeration.findMaxResults {
                            findTruncated = true; break
                        }
                    }
                }
                var out = results.sorted().joined(separator: "\n")
                if findTruncated {
                    out += "\n[TRUNCATED: find dibatasi \(CappedEnumeration.findMaxResults) hasil / \(CappedEnumeration.findMaxScanned) entri dipindai; hasil parsial, bukan urutan global]"
                }
                return (Self.cappedOutput(out), false)

            case "base64":
                let decodeMode = args.contains("-d") || args.contains("--decode") || args.contains("decode")
                let payloadArgs = args.filter { $0 != "-d" && $0 != "--decode" && $0 != "decode" && $0 != "encode" }
                let input = payloadArgs.isEmpty ? (stdin ?? "") : payloadArgs.joined(separator: " ")
                if decodeMode {
                    if input.utf8.count > CappedBase64.rawInputMax(maxDecodedBytes: CappedBase64.textMaxBytes) {
                        return ("base64: input melebihi cap \(CappedBase64.textMaxBytes / 1024 / 1024)MB hasil decode, ditolak", true)
                    }
                    guard let d = CappedBase64.decode(input, maxDecodedBytes: CappedBase64.textMaxBytes) else {
                        return ("base64: input bukan base64 valid", true)
                    }
                    return (Self.cappedOutput(String(decoding: d, as: UTF8.self)), false)
                } else {
                    guard let encoded = CappedBase64.encode(
                        Data(input.utf8), maxInputBytes: CappedBase64.textMaxBytes) else {
                        return ("base64: input melebihi cap \(CappedBase64.textMaxBytes / 1024 / 1024)MB, ditolak", true)
                    }
                    return (encoded, false)
                }

            case "sha256":
                if let first = args.first,
                   let fileURL = try? WorkspaceFS.resolveSafeURL(first, cwd: cwd),
                   fm.fileExists(atPath: fileURL.path) {
                    // Streaming per chunk (ronde 14): file besar tidak dimuat utuh.
                    return (try CappedFile.sha256Hex(at: fileURL), false)
                }
                let str = args.isEmpty ? (stdin ?? "") : args.joined(separator: " ")
                let digest = SHA256.hash(data: Data(str.utf8))
                return (digest.map { String(format: "%02x", $0) }.joined(), false)

            case "jq":
                let query = args.first ?? "."
                let rawJSON: String
                if args.count >= 2 {
                    let url = try WorkspaceFS.resolveSafeURL(args[1], cwd: cwd)
                    rawJSON = try CappedFile.text(at: url, maxBytes: CappedFile.textMaxBytes)
                } else {
                    rawJSON = stdin ?? ""
                }
                return Self.evalSimpleJQ(query: query, jsonText: Self.stripANSI(rawJSON))

            case "curl":
                if let blocked = headlessSinkBlock(for: "curl") { return blocked }
                return await runCurl(args: args)

            case "js":
                if let blocked = headlessSinkBlock(for: "js") { return blocked }
                let code = args.joined(separator: " ")
                guard !code.isEmpty else {
                    return ("Gunakan: js \"1 + 2\" atau ketik 'js' saja untuk masuk REPL.", false)
                }
                let blockPriv = blockPrivateHostsProvider?() ?? true
                let res = await JSRuntimeEngine.shared.evaluateIsolated(code: code, blockPrivateHosts: blockPriv)
                return (res.output, res.isError)

            case "agent":
                if let blocked = headlessSinkBlock(for: "agent") { return blocked }
                guard let sub = args.first else {
                    return ("Gunakan: agent ask \"pertanyaanmu\"", true)
                }
                if sub == "ask" {
                    let prompt = Array(args.dropFirst()).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !prompt.isEmpty else { return ("agent ask: pertanyaan kosong", true) }
                    guard let handler = agentAskHandler else {
                        return ("Handler agent belum terhubung.", true)
                    }
                    // RONDE136_SHELL_RESTORE_GATE: agent ask tidak
                    // mulai di fence (gate headless ronde125 tetap
                    // pertahanan kedua di handler).
                    guard !Self.restoreBlocked136 else {
                        return (Self.restoreHeldText136, true)
                    }
                    let reply = await handler(prompt)
                    return (reply, false)
                }
                return ("Sub-perintah agent tidak dikenal: \(sub). Gunakan: agent ask \"...\"", true)

            default:
                return ("Perintah tidak dikenal: '\(cmd)'. Ketik 'help' untuk daftar perintah sandbox.", true)
            }
        } catch {
            return ("Error: \(error.localizedDescription)", true)
        }
    }

    // MARK: - Helpers (tree, curl, jq, ANSI)

    private static func buildTree(at dir: URL, prefix: String, lines: inout [String],
                                  depth: Int, maxDepth: Int, truncated: inout Bool) {
        guard depth < maxDepth else { return }
        guard let (listed, dirTruncated) = try? CappedEnumeration.shallowList(
                at: dir, maxItems: CappedEnumeration.treeMaxEntriesPerDir) else { return }
        if dirTruncated { truncated = true }
        let items = listed
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
        for (idx, item) in items.enumerated() {
            if lines.count >= CappedEnumeration.treeMaxLines {
                truncated = true
                return
            }
            let isLast = idx == items.count - 1
            let branch = isLast ? "└── " : "├── "
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let label = isDir ? "\u{001B}[36m\(item.lastPathComponent)/\u{001B}[0m" : item.lastPathComponent
            lines.append(prefix + branch + label)
            if isDir {
                buildTree(at: item, prefix: prefix + (isLast ? "    " : "│   "),
                          lines: &lines, depth: depth + 1, maxDepth: maxDepth,
                          truncated: &truncated)
            }
        }
    }

    private func runCurl(args: [String]) async -> (String, Bool) {
        if let blocked = headlessSinkBlock(for: "curl") { return blocked }
        // RONDE136_SHELL_RESTORE_GATE: request jaringan (bisa
        // membawa env/header dunia lama) tidak mulai di fence.
        guard !Self.restoreBlocked136 else {
            return (Self.restoreHeldText136, true)
        }
        var method = "GET"
        var headers: [String: String] = [:]
        var body: String? = nil
        var includeHeaders = false
        var urlString: String? = nil

        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "-X", "--request":
                if i + 1 < args.count { method = args[i + 1].uppercased(); i += 2; continue }
            case "-H", "--header":
                if i + 1 < args.count {
                    let h = args[i + 1]
                    if let colon = h.firstIndex(of: ":") {
                        let k = String(h[..<colon]).trimmingCharacters(in: .whitespaces)
                        let v = String(h[h.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                        headers[k] = v
                    }
                    i += 2; continue
                }
            case "-d", "--data", "--data-raw":
                if i + 1 < args.count {
                    body = args[i + 1]
                    if method == "GET" { method = "POST" }
                    i += 2; continue
                }
            case "-i":
                includeHeaders = true
            case "-s", "-L", "-sL", "-Ls":
                break
            default:
                if !a.hasPrefix("-") && urlString == nil {
                    urlString = a
                }
            }
            i += 1
        }

        guard var rawURL = urlString else {
            return ("curl: URL belum diberikan. Contoh: curl -i https://api.github.com/zen", true)
        }
        if !rawURL.lowercased().hasPrefix("http://") && !rawURL.lowercased().hasPrefix("https://") {
            rawURL = "https://" + rawURL
        }
        guard let url = URL(string: rawURL), let host = url.host else {
            return ("curl: URL tidak valid: \(rawURL)", true)
        }
        // RONDE57_CURL_DNS_ASYNC: kebijakan dibaca sekali (dulu 3x,
        // bisa berubah di tengah) dan preflight DNS async timeout
        // 5 dtk; getaddrinfo sinkron di MainActor (MiniShellEngine)
        // tanpa batas sudah dihapus.
        let blockPrivate57 = blockPrivateHostsProvider?() ?? true
        if blockPrivate57 && LocalTools.isPrivateHost(host) {
            return ("curl: host lokal/private (\(host)) diblokir oleh pengaturan keamanan web.", true)
        }
        // RONDE59_CURL_DNS_SINGLE_GATE: preflight dihapus; gate
        // .publicOnly fetchLimited di bawah satu-satunya DNS, error
        // bays.dns di-map ke string lama di catch.

        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 20
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.httpBody = Data(body.utf8)
            if req.value(forHTTPHeaderField: "Content-Type") == nil {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
        }

        do {
            // Ronde 20: redirect 302 ke host privat ikut diblokir,
            // bukan hanya host awal.
            let (data, status) = try await LocalTools.fetchLimited(
                req: req, maxKB: 512,
                blockPrivateRedirects: blockPrivate57,
                maxRedirectHops: 3,
                hostPolicy: blockPrivate57 ? .publicOnly : .any) // RONDE33_C6_CURL_DNS_AND_HOP_CAP + RONDE57_CURL_DNS_ASYNC
            let text = String(decoding: data, as: UTF8.self)
            if includeHeaders {
                return ("HTTP \(status)\n\n\(text)", false)
            }
            return (text, false)
        } catch {
            // RONDE59_CURL_DNS_SINGLE_GATE: string persis perilaku lama.
            if blockPrivate57, (error as NSError).domain == "bays.dns" {
                return ("curl: DNS_SSRF_BLOCKED host \(host) tidak ter-resolve murni publik.", true)
            }
            return ("curl error: \(error.localizedDescription)", true)
        }
    }

    private static func evalSimpleJQ(query: String, jsonText: String) -> (String, Bool) {
        guard let data = jsonText.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let root = try? CappedJSON.parseObject(with: data, options: [.fragmentsAllowed]) else {
            return ("jq: input bukan JSON valid", true)
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q == "keys" {
            if let dict = root as? [String: Any] {
                let keys = dict.keys.sorted()
                let d = (try? SafeJSON103.data(withJSONObject: keys, options: [.prettyPrinted])) ?? Data()
                return (String(decoding: d, as: UTF8.self), false)
            }
            return ("jq: keys butuh JSON object", true)
        }
        if q == "length" {
            if let arr = root as? [Any] { return ("\(arr.count)", false) }
            if let dict = root as? [String: Any] { return ("\(dict.count)", false) }
            if let str = root as? String { return ("\(str.count)", false) }
            return ("0", false)
        }

        var current: Any = root
        if q != "." && !q.isEmpty {
            let cleanPath = q.hasPrefix(".") ? String(q.dropFirst()) : q
            let segments = cleanPath.split(separator: ".")
            for seg in segments {
                let s = String(seg)
                if let bracketStart = s.firstIndex(of: "["),
                   let bracketEnd = s.firstIndex(of: "]"),
                   bracketStart < bracketEnd {
                    let keyPart = String(s[..<bracketStart])
                    let idxPart = String(s[s.index(after: bracketStart)..<bracketEnd])
                    if !keyPart.isEmpty {
                        guard let dict = current as? [String: Any], let next = dict[keyPart] else {
                            return ("null", false)
                        }
                        current = next
                    }
                    guard let idx = Int(idxPart), let arr = current as? [Any], arr.indices.contains(idx) else {
                        return ("null", false)
                    }
                    current = arr[idx]
                } else {
                    guard let dict = current as? [String: Any], let next = dict[s] else {
                        return ("null", false)
                    }
                    current = next
                }
            }
        }

        if let str = current as? String {
            return (str, false)
        }
        if let num = current as? NSNumber {
            return ("\(num)", false)
        }
        if JSONSerialization.isValidJSONObject(current),
           let outData = try? SafeJSON103.data(withJSONObject: current, options: [.prettyPrinted, .sortedKeys]) {
            return (String(decoding: outData, as: UTF8.self), false)
        }
        return ("\(current)", false)
    }

    // Murni (String -> String, tanpa state): nonisolated agar aman dipanggil
    // dari konteks nonisolated seperti Event.plainText (error compile CI #1).
    nonisolated static func stripANSI(_ s: String) -> String {
        s.replacingOccurrences(of: #"\u{001B}\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
    }

    private static let helpText = """
    \u{001B}[32mPerintah Mini-Shell Workspace:\u{001B}[0m
      File    : pwd, cd, ls [-la], tree, cat, head [-n N], tail [-n N],
                touch, mkdir, cp, mv, rm, stat, diff, wc, grep [-inr], find
      Operator: pipe (|), redirect (> dan >>), berantai (&& dan ;)
      Data    : echo, jq (.path / keys / length), base64 [-d], sha256
      Jaringan: curl [-X METHOD] [-H "K: V"] [-d BODY] [-i] <url>
      Runtime : js "<kode>"   atau ketik 'js' untuk masuk mode JS REPL
      Agent   : agent ask "<pertanyaan>"
      Sistem  : date, whoami, uname, env, export KEY=VAL, clear, help
    """
}

import Foundation
import Observation
import CryptoKit

// MARK: - Workspace FileSystem Sandbox (Anti Path Traversal)

enum WorkspaceFS {
    static var rootURL: URL {
        PersistenceStore.agentWorkspace.standardizedFileURL.resolvingSymlinksInPath()
    }

    static func resolveSafeURL(_ rawPath: String, cwd: String = "") throws -> URL {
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

        // Cek juga resolusi symlink bila target atau induknya sudah ada di disk
        let fm = FileManager.default
        if fm.fileExists(atPath: standardized.path) {
            let real = standardized.resolvingSymlinksInPath()
            guard real.path == root.path || real.path.hasPrefix(root.path + "/") else {
                throw NSError(domain: "workspace", code: 403,
                              userInfo: [NSLocalizedDescriptionKey: "Akses ditolak: symlink keluar dari workspace sandbox."])
            }
            return real
        } else {
            let parent = standardized.deletingLastPathComponent()
            if fm.fileExists(atPath: parent.path) {
                let realParent = parent.resolvingSymlinksInPath()
                guard realParent.path == root.path || realParent.path.hasPrefix(root.path + "/") else {
                    throw NSError(domain: "workspace", code: 403,
                                  userInfo: [NSLocalizedDescriptionKey: "Akses ditolak: direktori induk keluar dari workspace sandbox."])
                }
            }
        }
        return standardized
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

    init() {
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
        if history.last != trimmed {
            history.append(trimmed)
            if history.count > 100 { history.removeFirst(history.count - 100) }
        }

        if isJSMode {
            if trimmed == ".exit" || trimmed == "exit" || trimmed == "shell" {
                isJSMode = false
                entries.append(TerminalEntry(prompt: "js>", command: trimmed,
                                             output: "Kembali ke mode mini-shell.", isError: false, mode: "js"))
                return
            }
            if trimmed == ".reset" {
                JSRuntimeEngine.shared.resetREPL()
                entries.append(TerminalEntry(prompt: "js>", command: trimmed,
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
            let entry = TerminalEntry(prompt: "js>", command: trimmed,
                                      output: res.output, isError: res.isError, mode: "js")
            entries.append(entry)
            onCommandLogged?(entry)
            return
        }

        if trimmed == "js" {
            isJSMode = true
            entries.append(TerminalEntry(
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
        if didClear {
            clearScreen()
        } else {
            let entry = TerminalEntry(prompt: currentPrompt, command: trimmed,
                                      output: out, isError: isErr, mode: "shell")
            entries.append(entry)
            onCommandLogged?(entry)
        }
    }

    /// Dipakai oleh tool agent `shell_exec` maupun automation.
    func executeForTool(_ commandLine: String) async -> (String, Bool) {
        let (out, isErr, _) = await executeLine(commandLine)
        onToolExecution?(commandLine, out, isErr)
        return (Self.stripANSI(out), isErr)
    }

    // MARK: - Parser Chaining (&&, ;), Pipe (|), Redirect (>, >>)

    private struct ChainSegment {
        let raw: String
        let onlyIfPrevSucceeded: Bool
    }

    private func executeLine(_ line: String) async -> (String, Bool, Bool) {
        let segments = Self.splitChains(line)
        var outputs: [String] = []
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
                lastFailed = false
                continue
            }
            let (segOut, segErr) = await executePipelineAndRedirect(trimmed)
            if !segOut.isEmpty { outputs.append(segOut) }
            lastFailed = segErr
        }

        return (outputs.joined(separator: "\n"), lastFailed, didClear && outputs.isEmpty)
    }

    private func executePipelineAndRedirect(_ segment: String) async -> (String, Bool) {
        let (pipelinePart, redirectTarget, appendRedirect) = Self.extractRedirect(segment)
        let pipeStages = Self.splitUnquoted(pipelinePart, separator: "|")
        var currentStdin = ""
        var isErr = false

        for (idx, stageRaw) in pipeStages.enumerated() {
            let expanded = expandEnvVars(stageRaw.trimmingCharacters(in: .whitespacesAndNewlines))
            let tokens = Self.tokenize(expanded)
            guard !tokens.isEmpty else { continue }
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
                let url = try WorkspaceFS.resolveSafeURL(target, cwd: cwd)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if appendRedirect && FileManager.default.fileExists(atPath: url.path) {
                    let prev = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    let sep = (prev.isEmpty || prev.hasSuffix("\n")) ? "" : "\n"
                    try (prev + sep + cleanOut).write(to: url, atomically: true, encoding: .utf8)
                } else {
                    try cleanOut.write(to: url, atomically: true, encoding: .utf8)
                }
                return ("", false)
            } catch {
                return ("Error redirect: \(error.localizedDescription)", true)
            }
        }

        return (currentStdin, isErr)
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

    static func tokenize(_ input: String) -> [String] {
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
                var items = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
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
                return (lines.joined(separator: showLong ? "\n" : "  "), false)

            case "tree":
                let pathArg = args.first { !$0.hasPrefix("-") } ?? "."
                let url = try WorkspaceFS.resolveSafeURL(pathArg, cwd: cwd)
                var out: [String] = ["\u{001B}[36m\(pathArg)\u{001B}[0m"]
                Self.buildTree(at: url, prefix: "", lines: &out, depth: 0, maxDepth: 4)
                return (out.joined(separator: "\n"), false)

            case "cat":
                let files = args.filter { !$0.hasPrefix("-") }
                if files.isEmpty {
                    return (stdin ?? "", false)
                }
                var chunks: [String] = []
                for f in files {
                    let url = try WorkspaceFS.resolveSafeURL(f, cwd: cwd)
                    chunks.append(try String(contentsOf: url, encoding: .utf8))
                }
                return (chunks.joined(separator: "\n"), false)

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
                    text = try String(contentsOf: url, encoding: .utf8)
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
                    text = try String(contentsOf: url, encoding: .utf8)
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
                guard let first = args.first else { return ("touch: butuh nama file", true) }
                for f in args {
                    let url = try WorkspaceFS.resolveSafeURL(f, cwd: cwd)
                    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if !fm.fileExists(atPath: url.path) {
                        try "".write(to: url, atomically: true, encoding: .utf8)
                    }
                }
                return ("", false)

            case "mkdir":
                let dirs = args.filter { !$0.hasPrefix("-") }
                guard !dirs.isEmpty else { return ("mkdir: butuh nama direktori", true) }
                for d in dirs {
                    let url = try WorkspaceFS.resolveSafeURL(d, cwd: cwd)
                    try fm.createDirectory(at: url, withIntermediateDirectories: true)
                }
                return ("", false)

            case "rm":
                let targets = args.filter { !$0.hasPrefix("-") }
                guard !targets.isEmpty else { return ("rm: butuh path target", true) }
                for t in targets {
                    let url = try WorkspaceFS.resolveSafeURL(t, cwd: cwd)
                    if url.path == WorkspaceFS.rootURL.path {
                        return ("rm: dilarang menghapus root workspace", true)
                    }
                    if fm.fileExists(atPath: url.path) {
                        try fm.removeItem(at: url)
                    } else if !args.contains(where: { $0.contains("f") }) {
                        return ("rm: tidak ditemukan: \(t)", true)
                    }
                }
                return ("", false)

            case "cp", "mv":
                let paths = args.filter { !$0.hasPrefix("-") }
                guard paths.count >= 2 else { return ("\(cmd): butuh sumber dan tujuan", true) }
                let src = try WorkspaceFS.resolveSafeURL(paths[0], cwd: cwd)
                var dst = try WorkspaceFS.resolveSafeURL(paths[1], cwd: cwd)
                var dstIsDir: ObjCBool = false
                if fm.fileExists(atPath: dst.path, isDirectory: &dstIsDir), dstIsDir.boolValue {
                    dst = dst.appendingPathComponent(src.lastPathComponent)
                }
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dst.path) {
                    try fm.removeItem(at: dst)
                }
                if cmd == "cp" {
                    try fm.copyItem(at: src, to: dst)
                } else {
                    try fm.moveItem(at: src, to: dst)
                }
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
                let a = try String(contentsOf: WorkspaceFS.resolveSafeURL(files[0], cwd: cwd), encoding: .utf8)
                    .components(separatedBy: "\n")
                let b = try String(contentsOf: WorkspaceFS.resolveSafeURL(files[1], cwd: cwd), encoding: .utf8)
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
                let regexOpts: NSRegularExpression.Options = ignoreCase ? [.caseInsensitive] : []
                let regex = try NSRegularExpression(pattern: pattern, options: regexOpts)

                func matchLines(in text: String, prefix: String = "") -> [String] {
                    let clean = Self.stripANSI(text)
                    var hits: [String] = []
                    for (idx, line) in clean.components(separatedBy: "\n").enumerated() {
                        let range = NSRange(line.startIndex..<line.endIndex, in: line)
                        if regex.firstMatch(in: line, range: range) != nil {
                            let ln = showLineNum ? "\(idx + 1):" : ""
                            let pf = prefix.isEmpty ? "" : "\(prefix):"
                            hits.append("\(pf)\(ln)\(line)")
                        }
                    }
                    return hits
                }

                let paths = Array(nonFlags.dropFirst())
                if paths.isEmpty {
                    let hits = matchLines(in: stdin ?? "")
                    return (hits.joined(separator: "\n"), false)
                }
                var allHits: [String] = []
                for p in paths {
                    let url = try WorkspaceFS.resolveSafeURL(p, cwd: cwd)
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        guard recursive else { continue }
                        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) {
                            for case let fileURL as URL in enumerator {
                                if let content = try? String(contentsOf: fileURL, encoding: .utf8) {
                                    let rel = WorkspaceFS.relativeDisplayPath(for: fileURL)
                                    allHits.append(contentsOf: matchLines(in: content, prefix: rel))
                                }
                            }
                        }
                    } else if let content = try? String(contentsOf: url, encoding: .utf8) {
                        allHits.append(contentsOf: matchLines(in: content, prefix: paths.count > 1 ? p : ""))
                    }
                }
                return (allHits.joined(separator: "\n"), false)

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
                if let enumerator = fm.enumerator(at: startURL, includingPropertiesForKeys: nil) {
                    for case let itemURL as URL in enumerator {
                        let rel = WorkspaceFS.relativeDisplayPath(for: itemURL)
                        if let nf = nameFilter, !nf.isEmpty {
                            if itemURL.lastPathComponent.localizedCaseInsensitiveContains(nf) {
                                results.append(rel)
                            }
                        } else {
                            results.append(rel)
                        }
                    }
                }
                return (results.sorted().joined(separator: "\n"), false)

            case "base64":
                let decodeMode = args.contains("-d") || args.contains("--decode") || args.contains("decode")
                let payloadArgs = args.filter { $0 != "-d" && $0 != "--decode" && $0 != "decode" && $0 != "encode" }
                let input = payloadArgs.isEmpty ? (stdin ?? "") : payloadArgs.joined(separator: " ")
                if decodeMode {
                    guard let d = Data(base64Encoded: input.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                        return ("base64: input bukan base64 valid", true)
                    }
                    return (String(decoding: d, as: UTF8.self), false)
                } else {
                    return (Data(input.utf8).base64EncodedString(), false)
                }

            case "sha256":
                let input: Data
                if let first = args.first,
                   let fileURL = try? WorkspaceFS.resolveSafeURL(first, cwd: cwd),
                   fm.fileExists(atPath: fileURL.path),
                   let fileData = try? Data(contentsOf: fileURL) {
                    input = fileData
                } else {
                    let str = args.isEmpty ? (stdin ?? "") : args.joined(separator: " ")
                    input = Data(str.utf8)
                }
                let digest = SHA256.hash(data: input)
                return (digest.map { String(format: "%02x", $0) }.joined(), false)

            case "jq":
                let query = args.first ?? "."
                let rawJSON: String
                if args.count >= 2 {
                    let url = try WorkspaceFS.resolveSafeURL(args[1], cwd: cwd)
                    rawJSON = try String(contentsOf: url, encoding: .utf8)
                } else {
                    rawJSON = stdin ?? ""
                }
                return Self.evalSimpleJQ(query: query, jsonText: Self.stripANSI(rawJSON))

            case "curl":
                return await runCurl(args: args)

            case "js":
                let code = args.joined(separator: " ")
                guard !code.isEmpty else {
                    return ("Gunakan: js \"1 + 2\" atau ketik 'js' saja untuk masuk REPL.", false)
                }
                let blockPriv = blockPrivateHostsProvider?() ?? true
                let res = await JSRuntimeEngine.shared.evaluateIsolated(code: code, blockPrivateHosts: blockPriv)
                return (res.output, res.isError)

            case "agent":
                guard let sub = args.first else {
                    return ("Gunakan: agent ask \"pertanyaanmu\"", true)
                }
                if sub == "ask" {
                    let prompt = Array(args.dropFirst()).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !prompt.isEmpty else { return ("agent ask: pertanyaan kosong", true) }
                    guard let handler = agentAskHandler else {
                        return ("Handler agent belum terhubung.", true)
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

    private static func buildTree(at dir: URL, prefix: String, lines: inout [String], depth: Int, maxDepth: Int) {
        guard depth < maxDepth else { return }
        let fm = FileManager.default
        guard let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey]))?
            .filter({ !$0.lastPathComponent.hasPrefix(".") })
            .sorted(by: { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }) else { return }
        for (idx, item) in items.enumerated() {
            let isLast = idx == items.count - 1
            let branch = isLast ? "└── " : "├── "
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let label = isDir ? "\u{001B}[36m\(item.lastPathComponent)/\u{001B}[0m" : item.lastPathComponent
            lines.append(prefix + branch + label)
            if isDir {
                buildTree(at: item, prefix: prefix + (isLast ? "    " : "│   "),
                          lines: &lines, depth: depth + 1, maxDepth: maxDepth)
            }
        }
    }

    private func runCurl(args: [String]) async -> (String, Bool) {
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
        if (blockPrivateHostsProvider?() ?? true) && LocalTools.isPrivateHost(host) {
            return ("curl: host lokal/private (\(host)) diblokir oleh pengaturan keamanan web.", true)
        }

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
            let (data, status) = try await LocalTools.fetchLimited(req: req, maxKB: 512)
            let text = String(decoding: data, as: UTF8.self)
            if includeHeaders {
                return ("HTTP \(status)\n\n\(text)", false)
            }
            return (text, false)
        } catch {
            return ("curl error: \(error.localizedDescription)", true)
        }
    }

    private static func evalSimpleJQ(query: String, jsonText: String) -> (String, Bool) {
        guard let data = jsonText.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return ("jq: input bukan JSON valid", true)
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q == "keys" {
            if let dict = root as? [String: Any] {
                let keys = dict.keys.sorted()
                let d = (try? JSONSerialization.data(withJSONObject: keys, options: [.prettyPrinted])) ?? Data()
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
           let outData = try? JSONSerialization.data(withJSONObject: current, options: [.prettyPrinted, .sortedKeys]) {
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

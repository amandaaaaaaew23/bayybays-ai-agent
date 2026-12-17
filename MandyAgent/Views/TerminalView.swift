import SwiftUI
import UIKit

// MARK: - Tab Terminal Lokal (Mini-Shell Workspace Sandbox + JavaScriptCore REPL)

typealias LocalTerminalView = TerminalView

struct TerminalView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.baysBottomBarInset) private var bottomBarInset
    @State private var commandInput = ""
    @State private var historyCursor: Int = -1
    @FocusState private var inputFocused: Bool

    private var shell: MiniShellEngine { store.shell }

    private let quickChips: [(label: String, cmd: String)] = [
        ("ls -la", "ls -la"),
        ("tree", "tree"),
        ("pwd", "pwd"),
        ("help", "help"),
        ("JS REPL", "js"),
        ("sha256", "echo \"bays.Ai\" | sha256"),
        ("Tanya AI", "agent ask \"Ringkas isi workspace ini\""),
        ("clear", "clear"),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Header status mode & direktori
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(shell.isRunning ? Color.yellow : (shell.isJSMode ? Color.orange : Color.green))
                            .frame(width: 8, height: 8)
                        Text(shell.isJSMode ? "JavaScriptCore REPL" : "Workspace Sandbox")
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    Text(shell.isJSMode ? "fs • http • crypto" : "/\(shell.cwd)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(Color(white: 0.65))
                        .lineLimit(1)
                    Spacer()
                    Button {
                        Task {
                            await shell.runUserCommand(shell.isJSMode ? ".exit" : "js")
                        }
                    } label: {
                        Text(shell.isJSMode ? "Mode Shell" : "Mode JS")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.14), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    Button {
                        let allText = shell.entries.map {
                            ($0.command.isEmpty ? "" : "\($0.prompt) \($0.command)\n") + MiniShellEngine.stripANSI($0.output)
                        }.joined(separator: "\n\n")
                        UIPasteboard.general.string = allText
                        store.haptic()
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption)
                            .foregroundStyle(Color(white: 0.8))
                    }
                    Button {
                        shell.clearScreen()
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(Color(white: 0.8))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(red: 0.08, green: 0.10, blue: 0.14))

                // Output terminal monospace dengan warna ANSI dasar
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(shell.entries) { entry in
                                VStack(alignment: .leading, spacing: 3) {
                                    if !entry.command.isEmpty {
                                        HStack(spacing: 6) {
                                            Text(entry.prompt)
                                                .foregroundStyle(entry.mode == "js" ? Color.yellow : Color.green)
                                            Text(entry.command)
                                                .foregroundStyle(.white)
                                        }
                                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    }
                                    if !entry.output.isEmpty {
                                        Text(Self.renderANSIText(entry.output, defaultError: entry.isError))
                                            .font(.system(size: 12.5, design: .monospaced))
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .id(entry.id)
                            }
                            if shell.isRunning {
                                HStack(spacing: 8) {
                                    ProgressView().tint(.green).controlSize(.small)
                                    Text("Menjalankan…")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(Color(white: 0.7))
                                }
                            }
                            Color.clear.frame(height: 2).id("term-bottom")
                        }
                        .padding(12)
                        .background(
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { inputFocused = false }
                        )
                    }
                    .background(Color(red: 0.04, green: 0.05, blue: 0.08))
                    .onTapGesture {
                        inputFocused = false
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: shell.entries.count) { _, _ in
                        proxy.scrollTo("term-bottom", anchor: .bottom)
                    }
                }

                // Quick chips + tombol riwayat perintah
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            navigateHistory(up: true)
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.caption.bold())
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Color.white.opacity(0.12), in: Capsule())
                        }
                        Button {
                            navigateHistory(up: false)
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.caption.bold())
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Color.white.opacity(0.12), in: Capsule())
                        }
                        ForEach(quickChips, id: \.label) { chip in
                            Button {
                                commandInput = chip.cmd
                                executeInput()
                            } label: {
                                Text(chip.label)
                                    .font(.caption.monospaced())
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.white.opacity(0.10), in: Capsule())
                            }
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                }
                .background(Color(red: 0.07, green: 0.09, blue: 0.13))

                // Baris input perintah
                HStack(spacing: 8) {
                    Text(shell.promptLabel)
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(shell.isJSMode ? Color.yellow : Color.green)

                    TextField(shell.isJSMode ? "Ketik ekspresi JavaScript…" : "Ketik perintah shell (help)…",
                              text: $commandInput)
                        .font(.system(size: 14, design: .monospaced))
                        .foregroundStyle(.white)
                        .autocapitalization(.none)
                        .autocorrectionDisabled()
                        .focused($inputFocused)
                        .submitLabel(.send)
                        .onSubmit { executeInput() }

                    if inputFocused {
                        Button {
                            inputFocused = false
                        } label: {
                            Image(systemName: "keyboard.chevron.compact.down")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color(white: 0.85))
                                .frame(width: 38, height: 38)
                        }
                        .accessibilityLabel("Tutup keyboard")
                    }

                    Button {
                        executeInput()
                    } label: {
                        Image(systemName: "return")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 38, height: 38)
                            .background(Color.green, in: RoundedRectangle(cornerRadius: 9))
                    }
                    .disabled(commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || shell.isRunning)
                    .accessibilityLabel("Jalankan perintah")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color(red: 0.09, green: 0.11, blue: 0.16))

                if bottomBarInset > 0 {
                    Color(red: 0.04, green: 0.05, blue: 0.08)
                        .frame(height: bottomBarInset)
                        .allowsHitTesting(false)
                }
            }
            .navigationTitle("Terminal Lokal")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func executeInput() {
        let cmd = commandInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty, !shell.isRunning else { return }
        commandInput = ""
        historyCursor = -1
        Task {
            await shell.runUserCommand(cmd)
        }
    }

    private func navigateHistory(up: Bool) {
        let hist = shell.history
        guard !hist.isEmpty else { return }
        if up {
            if historyCursor < 0 {
                historyCursor = hist.count - 1
            } else if historyCursor > 0 {
                historyCursor -= 1
            }
            commandInput = hist[historyCursor]
        } else {
            if historyCursor >= 0 && historyCursor < hist.count - 1 {
                historyCursor += 1
                commandInput = hist[historyCursor]
            } else {
                historyCursor = -1
                commandInput = ""
            }
        }
    }

    static func renderANSI(_ raw: String, defaultError: Bool) -> AttributedString {
        renderANSIText(raw, defaultError: defaultError)
    }

    /// Konversi kode warna ANSI dasar (\u{001B}[31m..36m) menjadi AttributedString berwarna.
    static func renderANSIText(_ raw: String, defaultError: Bool) -> AttributedString {
        let baseColor: Color = defaultError ? Color(red: 1.0, green: 0.45, blue: 0.45) : Color(white: 0.90)
        guard raw.contains("\u{001B}[") else {
            var plain = AttributedString(raw)
            plain.foregroundColor = baseColor
            return plain
        }

        var result = AttributedString()
        var currentColor: Color = baseColor
        let parts = raw.components(separatedBy: "\u{001B}[")

        for (idx, part) in parts.enumerated() {
            if idx == 0 {
                if !part.isEmpty {
                    var seg = AttributedString(part)
                    seg.foregroundColor = currentColor
                    result.append(seg)
                }
                continue
            }
            if let mIdx = part.firstIndex(of: "m") {
                let code = String(part[..<mIdx])
                let text = String(part[part.index(after: mIdx)...])
                switch code {
                case "31", "1;31": currentColor = Color(red: 1.0, green: 0.42, blue: 0.42)
                case "32", "1;32": currentColor = Color(red: 0.35, green: 0.92, blue: 0.52)
                case "33", "1;33": currentColor = Color(red: 0.98, green: 0.84, blue: 0.32)
                case "34", "1;34": currentColor = Color(red: 0.45, green: 0.72, blue: 1.0)
                case "35", "1;35": currentColor = Color(red: 0.85, green: 0.55, blue: 1.0)
                case "36", "1;36": currentColor = Color(red: 0.35, green: 0.90, blue: 0.96)
                case "0", "": currentColor = baseColor
                default: break
                }
                if !text.isEmpty {
                    var seg = AttributedString(text)
                    seg.foregroundColor = currentColor
                    result.append(seg)
                }
            } else {
                var seg = AttributedString(part)
                seg.foregroundColor = currentColor
                result.append(seg)
            }
        }
        return result
    }
}

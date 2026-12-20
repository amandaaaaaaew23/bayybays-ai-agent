import SwiftUI
import UIKit
import UniformTypeIdentifiers
// ronde33-clipboard-secret-expiry: teks berpola secret disalin dengan
// kadaluarsa 120 detik + localOnly; teks bersih salin biasa.
private enum Ronde33ClipboardTerminal {
    static func copy(_ text: String) {
        let looksSecret = text.count > 500_000
            || PrivacyGate.redactForDiagnosticExport(text) != text
            || text.range(of: #"(?i)(api[_-]?key|access[_-]?token|auth[_-]?token|password|passwd|private[_-]?key|BEGIN [A-Z ]*PRIVATE KEY|sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|Bearer\s+\S+)"#,
                          options: .regularExpression) != nil
        if looksSecret {
            UIPasteboard.general.setItems(
                [[UTType.plainText.identifier: text]],
                options: [.expirationDate: Date().addingTimeInterval(120),
                          .localOnly: true])
        } else {
            UIPasteboard.general.string = text
        }
    }
}


// MARK: - Tab Terminal Agent Realtime + Mini-Shell Manual

typealias LocalTerminalView = TerminalView


/// Tab Terminal utama: stream realtime aktivitas AI agent.
/// Mode manual tetap tersedia untuk mini-shell/JS REPL, tetapi default
/// yang dibuka adalah terminal agent agar user melihat bays bekerja live.
struct TerminalView: View {
    @Environment(AppStore.self) private var store
    @State private var mode: Mode = .agent

    private enum Mode: String, CaseIterable, Identifiable {
        case agent = "Agent Live"
        case manual = "Manual"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Terminal Agent")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(store.agentTerminal.isRunning
                         ? "bays sedang bekerja — stream realtime"
                         : "Perintah, sub-agen, output, dan status agent")
                        .font(.caption2)
                        .foregroundStyle(Color(white: 0.68))
                        .lineLimit(1)
                }
                Spacer()
                Picker("Mode terminal", selection: $mode) {
                    ForEach(Mode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 190)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(red: 0.07, green: 0.09, blue: 0.13))

            if mode == .agent {
                AgentTerminalView()
            } else {
                ManualTerminalView()
            }
        }
        .background(Color(red: 0.04, green: 0.05, blue: 0.08))
    }
}

private struct AgentTerminalView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.baysBottomBarInset) private var bottomBarInset

    private var terminal: AgentTerminalStore { store.agentTerminal }

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            stream
            footer
            if bottomBarInset > 0 {
                Color(red: 0.04, green: 0.05, blue: 0.08)
                    .frame(height: bottomBarInset)
                    .allowsHitTesting(false)
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 9) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 7) {
                    Circle()
                        .fill(terminal.isPaused ? Color.orange
                              : (terminal.isRunning ? Color.green : Color(white: 0.45)))
                        .frame(width: 9, height: 9)
                        .opacity(terminal.isRunning && !terminal.isPaused
                                 && Int(context.date.timeIntervalSince1970) % 2 == 0 ? 0.45 : 1)
                    Text(terminal.isPaused ? "DIJEDA" : (terminal.isRunning ? "LIVE" : "SIAP"))
                        .font(.caption.monospaced().weight(.bold))
                        .foregroundStyle(.white)
                    if let active = terminal.activeOperations.last {
                        Text("\(active.actor) · \(active.label) · \(elapsed(since: active.startedAt, now: context.date))")
                            .font(.caption2.monospaced())
                            .foregroundStyle(Color(white: 0.72))
                            .lineLimit(1)
                    }
                }
            }
            Spacer()
            if terminal.bufferedCount > 0 {
                Text("+\(terminal.bufferedCount) buffer")
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(.orange)
            }
            controlButton(
                title: terminal.isPaused ? "Lanjut" : "Pause",
                icon: terminal.isPaused ? "play.fill" : "pause.fill"
            ) {
                terminal.togglePaused()
                store.haptic()
            }
            controlButton(title: "Copy", icon: "doc.on.doc") {
                Ronde33ClipboardTerminal.copy(terminal.copyText()) // ronde33-clipboard-secret-expiry
                store.haptic()
            }
            controlButton(title: "Clear", icon: "trash") {
                terminal.clear()
                store.haptic()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(red: 0.08, green: 0.10, blue: 0.14))
    }

    private var stream: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
                    if terminal.visibleEvents.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("$ menunggu tugas agent…")
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.green)
                            Text("Kirim tugas dari Chat. Di sini akan tampil perintah tool, sub-agen yang jalan, output, durasi, dan status sukses/gagal secara realtime.")
                                .font(.caption)
                                .foregroundStyle(Color(white: 0.68))
                        }
                        .padding(.vertical, 8)
                    }
                    ForEach(terminal.visibleEvents) { event in
                        HStack(alignment: .top, spacing: 8) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(color(for: event.kind))
                                .frame(width: 3)
                            Text(ManualTerminalView.renderANSIText(
                                event.text,
                                defaultError: event.kind == .failure))
                                .font(.system(size: 12.5, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id(event.id)
                    }
                    if terminal.isRunning && !terminal.isPaused {
                        HStack(spacing: 8) {
                            ProgressView().tint(.green).controlSize(.small)
                            Text("agent bekerja… output berikutnya tampil otomatis")
                                .font(.caption.monospaced())
                                .foregroundStyle(Color(white: 0.72))
                        }
                        .padding(.top, 2)
                    }
                    Color.clear.frame(height: 2).id("agent-terminal-bottom")
                }
                .padding(12)
            }
            .background(Color(red: 0.025, green: 0.035, blue: 0.06))
            .onAppear {
                proxy.scrollTo("agent-terminal-bottom", anchor: .bottom)
            }
            .onChange(of: terminal.visibleEvents.count) { _, _ in
                guard !terminal.isPaused else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo("agent-terminal-bottom", anchor: .bottom)
                }
            }
            .onChange(of: terminal.isPaused) { _, paused in
                guard !paused else { return }
                proxy.scrollTo("agent-terminal-bottom", anchor: .bottom)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: terminal.isRunning ? "bolt.horizontal.circle.fill" : "checkmark.circle")
                .foregroundStyle(terminal.isRunning ? Color.green : Color(white: 0.55))
            Text(terminal.lastStatus)
                .font(.caption.monospaced())
                .foregroundStyle(Color(white: 0.82))
                .lineLimit(2)
            Spacer()
            Text("\(terminal.totalRecorded) event")
                .font(.caption2.monospaced())
                .foregroundStyle(Color(white: 0.55))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(red: 0.07, green: 0.09, blue: 0.13))
    }

    private func controlButton(title: String, icon: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.12), in: Capsule())
                .foregroundStyle(.white)
        }
        .accessibilityLabel(title)
    }

    private func elapsed(since start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds < 60 { return "\(seconds)d" }
        return "\(seconds / 60)m \(seconds % 60)d"
    }

    private func color(for kind: AgentTerminalStore.Event.Kind) -> Color {
        switch kind {
        case .agent: return .cyan
        case .subagent: return .purple
        case .command: return .green
        case .output: return Color(white: 0.38)
        case .status: return .yellow
        case .success: return .green
        case .failure: return .red
        case .system: return .blue
        }
    }
}

struct ManualTerminalView: View {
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
                        Ronde33ClipboardTerminal.copy(allText) // ronde33-clipboard-secret-expiry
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
            .navigationTitle("Terminal Manual")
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
                let rawCode = String(part[..<mIdx])
                let code = rawCode.split(separator: ";").last.map(String.init) ?? rawCode
                let text = String(part[part.index(after: mIdx)...])
                switch code {
                case "31": currentColor = Color(red: 1.0, green: 0.42, blue: 0.42)
                case "32": currentColor = Color(red: 0.35, green: 0.92, blue: 0.52)
                case "33": currentColor = Color(red: 0.98, green: 0.84, blue: 0.32)
                case "34": currentColor = Color(red: 0.45, green: 0.72, blue: 1.0)
                case "35": currentColor = Color(red: 0.85, green: 0.55, blue: 1.0)
                case "36": currentColor = Color(red: 0.35, green: 0.90, blue: 0.96)
                case "0", "", "1": currentColor = code == "1" ? Color.white : baseColor
                case "2": currentColor = Color(white: 0.52)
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

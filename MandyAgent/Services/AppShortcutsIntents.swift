import Foundation
import AppIntents

struct AskBayybaysIntent: AppIntent {
    static var title: LocalizedStringResource = "Tanya bays.Ai"
    static var description = IntentDescription("Buka bays.Ai dan isi pertanyaan ke kolom chat.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Pertanyaan")
    var prompt: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            UserDefaults.standard.set(clean, forKey: "bayybays_pending_shortcut_prompt")
            NotificationCenter.default.post(name: .mandyShortcutPrompt, object: clean)
        }
        return .result(dialog: "Membuka bays.Ai…")
    }
}

struct RunWorkspaceShellIntent: AppIntent {
    static var title: LocalizedStringResource = "Jalankan Perintah Shell Workspace"
    static var description = IntentDescription("Jalankan perintah mini-shell di sandbox workspace bays.Ai tanpa keluar dari Pintasan.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Perintah Shell")
    var command: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let engine = MiniShellEngine()
        let (output, _) = await engine.executeForTool(command)
        let summary = output.isEmpty ? "(selesai)" : String(output.prefix(240))
        return .result(value: output, dialog: "\(summary)")
    }
}

struct BayybaysAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskBayybaysIntent(),
            phrases: [
                "Tanya \(.applicationName)",
                "Chat dengan \(.applicationName)",
            ],
            shortTitle: "Tanya bays.Ai",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: RunWorkspaceShellIntent(),
            phrases: [
                "Jalankan shell di \(.applicationName)",
            ],
            shortTitle: "Shell Workspace",
            systemImageName: "terminal"
        )
    }
}

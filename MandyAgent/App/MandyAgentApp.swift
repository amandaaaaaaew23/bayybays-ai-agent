import SwiftUI

@main
struct MandyAgentApp: App {
    @State private var store = AppStore()
    @State private var speech = SpeechService()

    var body: some Scene {
        WindowGroup {
            RootSplitView()
                .environment(store)
                .environment(speech)
                .preferredColorScheme(store.colorScheme)
                .task {
                    let speechRef = speech
                    store.onReplyFinished = { text, lang, rate, msgID in
                        speechRef.speak(text, language: lang, rate: rate, messageID: msgID)
                    }
                    if store.settings.advanced.sideloadReminder {
                        await store.syncSideloadReminder()
                    }
                }
                .onOpenURL { url in
                    // mandyagent://chat?q=halo — isi ke draft composer tanpa auto-send
                    guard url.scheme?.lowercased() == "mandyagent",
                          url.host?.lowercased() == "chat",
                          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                          let query = components.queryItems?.first(where: { $0.name == "q" })?.value,
                          !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    store.newChat()
                    store.composerDraft = query
                }
        }
    }
}

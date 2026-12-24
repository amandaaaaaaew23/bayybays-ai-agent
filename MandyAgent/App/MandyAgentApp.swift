import SwiftUI

@main
struct MandyAgentApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: AppStore

    init() {
        // AppStore dibuat di init agar handler BG wake siap walau iOS
        // membangunkan app di latar tanpa merender View; weak agar
        // tidak ada retain cycle (ronde 7: dulu closure kosong).
        // RONDE38_BUNDLE_JOURNAL: recovery restore bundle terputus
        // WAJIB sebelum AppStore/sub-service memuat state dari disk.
        let bundleRecoveryBanner =
            PersistenceStore.recoverBundleJournalOnLaunch()
        let appStore = AppStore()
        if let bundleRecoveryBanner {
            appStore.errorBanner = bundleRecoveryBanner
        }
        _store = State(initialValue: appStore)
        // RONDE37_LA_ORPHAN_RECONCILE: sebelum UI/agent bisa start().
        appStore.liveActivity.reconcileOrphansOnLaunch()
        BackgroundKeepAliveService.registerBackgroundTasks { [weak appStore] kind in
            guard let appStore else { return false }
            return await appStore.performBackgroundWake(kind: kind)
        }
        BackgroundKeepAliveService.scheduleBackgroundTasks()
    }
    @State private var speech = SpeechService()

    var body: some Scene {
        WindowGroup {
            rootContent
        }
    }

    // Ronde168 fix compile: rootContent dipecah jadi
    // base + lifecycle + grup sheet terpisah bertipe
    // AnyView agar type-checker tidak timeout pada satu
    // ekspresi raksasa. Perilaku/modifier tidak berubah.
    private var rootContent: some View {
        AnyView(withApprovalSheet(
            withSheetsB(withSheetsA(withLifecycle(baseContent)))))
    }

    @ViewBuilder
    private var baseContent: some View {
            ZStack {
                RootSplitView()
                    .environment(store)
                    .environment(speech)
                    .preferredColorScheme(store.colorScheme)

                if store.mcpServer.showOLEDDimmer {
                    ZStack {
                        Color.black.ignoresSafeArea()
                        VStack(spacing: 10) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.title)
                                .foregroundStyle(.white.opacity(0.25))
                            Text("bays.Ai MCP Server Aktif (Mode Hemat OLED)")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.30))
                            Text("Ketuk dua kali layar untuk kembali")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.20))
                        }
                    }
                    .onTapGesture(count: 2) {
                        store.mcpServer.showOLEDDimmer = false
                    }
                }
            }
    }

    private func withLifecycle<V: View>(_ content: V) -> AnyView {
        AnyView(
            content
            // RONDE96_EFFECTIVE_APPEARANCE: skema efektif di akar agar
            // sheet yang dipresent dari sini ikut tema, bukan sistem.
            .preferredColorScheme(store.colorScheme)
            .task {
                let speechRef = speech
                store.onReplyFinished = { text, lang, rate, msgID in
                    speechRef.speak(text, language: lang, rate: rate, messageID: msgID)
                }
                // RONDE36_C3_VOICECALL_PREEMPT
                // RONDE128_SPEECH_RESTORE_GATE
                store.onRestoreSpeechPurge128 = {
                    speechRef.purgeForRestore128()
                }
                AudioSessionArbiter.shared.voiceCallPreemptHandler = {
                    speechRef.stopDictation()
                    speechRef.stopSpeaking()
                }
                consumePendingShortcutPrompt()
                // Ronde 28 (C4): onLaunch automation hanya sesudah
                // foreground pertama + protected data tersedia.
                store.automation.handleSceneBecameActive()
                if store.settings.advanced.sideloadReminder {
                    await store.syncSideloadReminder()
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    // RONDE105_BG_TASK_GENERATION
                    store.rearmBackgroundTaskIfGenerating105()
                    store.automation.handleSceneBecameActive()
                    store.mcpServer.handleSceneBecameActive()
                    consumePendingShortcutPrompt()
                    Task { await store.flushOfflineOutbox(); await store.googleBackup.checkAutoBackup(store: store) }
                } else if newPhase == .inactive {
                    store.flushStateToDisk()
                } else if newPhase == .background {
                    // RONDE105_BG_TASK_GENERATION
                    store.rearmBackgroundTaskIfGenerating105()
                    store.mcpServer.handleSceneDidEnterBackground()
                    if !store.isGenerating { store.browser.pauseBackgroundMedia(includeActiveTab: true) }
                    store.background.handleSceneDidEnterBackground()
                    store.flushStateToDisk()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .mandyShortcutPrompt)) { _ in
                // Ronde 20: objek notifikasi tidak dipercaya; ambil
                // atomik dari ShortcutPromptStore (cap + hapus kunci).
                consumePendingShortcutPrompt()
            }
            .onReceive(NotificationCenter.default.publisher(for: .mandyOpenBrowser)) { note in
                // RONDE131_SHORTCUT_RESTORE_GATE: pintu eksternal
                // tidak memuat URL ke sesi browser pra-restore.
                guard !store.isRestoreActivityBlocked125 else { return }
                let target = note.object as? String
                store.openBrowser(url: target)
            }
            .onOpenURL { url in
                store.handleIncomingURL(url)
            }
        )
    }

    private func withSheetsA<V: View>(_ content: V) -> AnyView {
        AnyView(
            content
            .sheet(isPresented: Binding(
                get: { store.showModelSelectorSheet },
                set: { store.showModelSelectorSheet = $0 }
            )) {
                ModelSelectorSheet()
                    .environment(store)
                    .environment(speech)
                    .preferredColorScheme(store.colorScheme)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: Binding(
                get: { store.showBrowserSheet },
                set: { store.showBrowserSheet = $0 }
            )) {
                BrowserView()
                    .environment(store)
                    .environment(speech)
                    .preferredColorScheme(store.colorScheme)
            }
            .sheet(isPresented: Binding(
                get: { store.showVoiceCallSheet },
                set: { store.showVoiceCallSheet = $0 }
            ), onDismiss: {
                // Ronde 9 (V4): dismiss programatik pun mengakhiri panggilan.
                if store.voiceCall.isCallActive { store.voiceCall.endCall() }
            }) {
                VoiceCallView()
                    .environment(store)
                    .environment(speech)
                    .preferredColorScheme(store.colorScheme)
                    // Swipe tidak boleh menutup sheet saat mic/TTS aktif;
                    // user wajib Akhiri/Tutup secara sengaja.
                    .interactiveDismissDisabled(store.voiceCall.isCallActive)
            }
            .sheet(isPresented: Binding(
                get: { store.showMemorySheet },
                set: { store.showMemorySheet = $0 }
            )) {
                MemoryView()
                    .environment(store)
                    .environment(speech)
                    .preferredColorScheme(store.colorScheme)
            }
            .sheet(isPresented: Binding(
                get: { store.showJobsSheet },
                set: { store.showJobsSheet = $0 }
            )) {
                JobsView()
                    .environment(store)
                    .environment(speech)
                    .preferredColorScheme(store.colorScheme)
            }
        )
    }

    private func withSheetsB<V: View>(_ content: V) -> AnyView {
        AnyView(
            content
            .sheet(isPresented: Binding(
                get: { store.showMarketplaceSheet },
                set: { store.showMarketplaceSheet = $0 }
            )) {
                MarketplaceView()
                    .environment(store)
                    .environment(speech)
                    .preferredColorScheme(store.colorScheme)
            }
            .sheet(isPresented: Binding(
                get: { store.showEvaluationSheet },
                set: { store.showEvaluationSheet = $0 }
            )) {
                EvaluationView()
                    .environment(store)
                    .environment(speech)
                    .preferredColorScheme(store.colorScheme)
            }
            .sheet(isPresented: Binding(
                get: { store.showChatModeSheet },
                set: { store.showChatModeSheet = $0 }
            )) {
                ChatModeOptionsSheet()
                    .environment(store)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: Binding(
                get: { store.showActivitySheet },
                set: { store.showActivitySheet = $0 }
            )) {
                ActivityView()
                    .environment(store)
                    .environment(speech)
                    .preferredColorScheme(store.colorScheme)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: Binding(
                get: { store.showWebsiteLocalAISheet },
                set: { store.showWebsiteLocalAISheet = $0 }
            )) {
                WebsiteLocalAIView()
                    .environment(store)
                    .preferredColorScheme(store.colorScheme)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
        )
    }

    private func withApprovalSheet<V: View>(_ content: V) -> AnyView {
        AnyView(
            content
            .sheet(item: Binding(
                get: { store.mcpServer.pendingApproval },
                set: { _ in } // penolakan swipe terikat id via onDisappear
            )) { approval in
                MCPApprovalSheet(approval: approval)
                    .environment(store)
                    .onDisappear {
                        // Ronde 28 (B4): dismiss hanya menolak request
                        // yang dirender sheet ini, bukan penggantinya.
                        store.mcpServer.resolvePendingApproval(false, requestID: approval.id)
                    }
            }
        )
    }

    @State private var lastShortcutConsumeAt: Date?

    private func consumePendingShortcutPrompt() {
        // RONDE131_SHORTCUT_RESTORE_GATE: jangan buat chat/draft/
        // pindah tab di tengah restore; prompt antre pra-restore
        // dibuang, bukan menyeberang swap.
        if ShortcutPromptStore.restoreBlocked131 {
            ShortcutPromptStore.purgeForRestore131()
            return
        }
        // Cooldown 1 dtk antar konsumsi Shortcut (ronde 20): dalam
        // cooldown kunci TIDAK diambil, prompt sah berikutnya tetap
        // antre untuk konsumsi berikutnya, bukan hilang.
        if let last = lastShortcutConsumeAt,
           Date().timeIntervalSince(last) < 1 {
            return
        }
        guard let pending = ShortcutPromptStore.take() else { return }
        lastShortcutConsumeAt = Date()
        store.selectedTab = .chat
        // Pakai ulang chat aktif hanya bila benar-benar kosong DAN
        // draft kosong; draft ketikan user tidak boleh tertimpa.
        let reuse = store.activeChat.messages.isEmpty
            && store.composerDraft
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !reuse { store.newChat() }
        store.composerDraft = pending // tanpa auto-send
    }
}

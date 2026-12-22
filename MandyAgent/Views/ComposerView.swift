import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers

struct ComposerView: View {
    @Environment(AppStore.self) private var store
    @Environment(SpeechService.self) private var speech
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.baysBottomBarInset) private var bottomBarInset
    @ScaledMetric(relativeTo: .body) private var dynamicScale: CGFloat = 1.0

    @State private var text = ""
    @State private var dictationBaseText = ""
    @State private var attachments: [Attachment] = []
    // ronde31-attachment-chatbind: lampiran terikat chat pemiliknya.
    @State private var attachmentsChatKey: String?
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showCameraPicker = false
    @State private var showFilePicker = false
    @State private var isSyncingDraftFromStore = false
    @FocusState private var focused: Bool

    private var theme: ThemeConfig { store.settings.theme }

    private enum PrimaryActionState: Equatable {
        case stop
        case send
        case mic(recording: Bool)
    }

    private var primaryState: PrimaryActionState {
        if canSend { return .send }
        if store.isGenerating { return .stop }
        if speech.isRecording { return .mic(recording: true) }
        if canSend { return .send }
        return .mic(recording: false)
    }

    var body: some View {
        let isDocked = (theme.composerStyle == "docked") && (bottomBarInset == 0)
        let radius = CGFloat(theme.composerCornerRadius)
        let scaledFontSize = min(max(theme.fontSize * Double(min(max(dynamicScale, 0.85), 1.35)), 13), 26)
        let currentChat = store.activeChat
        let activeSkillsList = store.activeSkills(for: currentChat)
        let hasActiveModeBadges = (currentChat.privacyLevel != .publicMode) || currentChat.teamModeEnabled || !activeSkillsList.isEmpty

        VStack(alignment: .leading, spacing: 6) {
            if !store.queuedSteeringMessages.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 12, weight: .semibold))
                    Text("\(store.queuedSteeringMessages.count) arahan antre — agent menyesuaikan")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Button("Batalkan") { store.cancelQueuedSteering() }
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Color.primary.opacity(0.08), in: Capsule())
            }
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(attachments) { att in
                            attachmentPreview(att)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                }
            }

            if hasActiveModeBadges {
                HStack(spacing: 6) {
                    if currentChat.privacyLevel != .publicMode {
                        compactModeBadge(
                            title: currentChat.privacyLevel.shortBadge,
                            icon: currentChat.privacyLevel.icon,
                            tint: currentChat.privacyLevel == .secret ? .red : .primary
                        )
                    }
                    if currentChat.teamModeEnabled {
                        compactModeBadge(title: "Tim Agent", icon: "person.3.fill", tint: .primary)
                    }
                    if !activeSkillsList.isEmpty {
                        compactModeBadge(title: "\(activeSkillsList.count) Skill", icon: "sparkles", tint: .primary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.top, 4)
            }

            HStack(alignment: .bottom, spacing: 4) {
                Menu {
                    Button {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            showCameraPicker = true
                        } else {
                            store.errorBanner = "Kamera tidak tersedia di perangkat ini."
                        }
                    } label: {
                        Label("Kamera", systemImage: "camera")
                    }
                    Button { showPhotoPicker = true } label: {
                        Label("Galeri Foto", systemImage: "photo")
                    }
                    Button { showFilePicker = true } label: {
                        Label("File Teks / Kode", systemImage: "doc")
                    }
                    Button {
                        Task { await pasteFromClipboard() }
                    } label: {
                        Label("Tempel Clipboard", systemImage: "doc.on.clipboard")
                    }

                    Divider()

                    Button {
                        store.showActivitySheet = true
                    } label: {
                        Label("Aktivitas & Penalaran", systemImage: "waveform.path.ecg")
                    }
                    Button {
                        store.showChatModeSheet = true
                    } label: {
                        Label("Mode, Persona & Skills…", systemImage: "slider.horizontal.3")
                    }
                    Button {
                        store.showVoiceCallSheet = true
                    } label: {
                        Label("Panggilan Suara 2-Arah", systemImage: "phone.fill")
                    }
                    Button {
                        store.openBrowser()
                    } label: {
                        Label("Buka Browser", systemImage: "globe")
                    }
                    Button {
                        store.showMemorySheet = true
                    } label: {
                        Label("Memori (\(store.memoriesV3.count))", systemImage: "brain.head.profile")
                    }

                    Divider()

                    Menu("Persona: \(store.displayPersonaName(for: currentChat))") {
                        ForEach(store.settings.personas) { p in
                            Button {
                                store.selectPersona(p.id)
                            } label: {
                                Label("\(p.emoji) \(p.name)",
                                      systemImage: p.id == store.persona(for: currentChat).id ? "checkmark" : "person")
                            }
                        }
                    }

                    Menu("Privasi: \(store.currentChatPrivacy.shortBadge)") {
                        ForEach(PrivacyLevel.allCases) { lvl in
                            Button {
                                store.setCurrentChatPrivacy(lvl)
                            } label: {
                                Label(lvl.label, systemImage: store.currentChatPrivacy == lvl ? "checkmark" : lvl.icon)
                            }
                        }
                    }

                    Button {
                        store.toggleCurrentChatTeamMode()
                    } label: {
                        Label(store.currentChatTeamMode ? "Matikan Tim Agent" : "Aktifkan Tim Agent",
                              systemImage: store.currentChatTeamMode ? "checkmark.circle.fill" : "person.3")
                    }

                    Menu(activeSkillsList.isEmpty ? "Skills" : "Skills (\(activeSkillsList.count) aktif)") {
                        ForEach(store.settings.skills) { sk in
                            let on = activeSkillsList.contains(where: { $0.id == sk.id })
                            Button {
                                store.toggleSkillForCurrentChat(sk.id)
                            } label: {
                                Label("\(sk.emoji) \(sk.name)", systemImage: on ? "checkmark" : "circle")
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 26))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.primary.opacity(0.75))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Tambah lampiran atau atur mode chat")

                TextField(speech.isRecording ? "Mendengarkan…" : "Tanya \(store.displayPersonaName())…",
                          text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .font(.system(size: scaledFontSize, design: theme.fontDesign))
                    .focused($focused)
                    .submitLabel(store.settings.sendOnReturn ? .send : .return)
                    .onSubmit {
                        if store.settings.sendOnReturn && canSend {
                            send()
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 10)

                // Tombol mic sekunder hanya muncul saat sudah ada ketikan agar user tetap bisa lanjut dikte
                if canSend && !speech.isRecording {
                    Button {
                        toggleDictation()
                    } label: {
                        Image(systemName: "mic")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 38, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Lanjutkan dengan dikte suara")
                }

                // State Machine 1 Slot Utama (Stop / Kirim / Mic) — Target Sentuh 44x44pt
                Button {
                    switch primaryState {
                    case .stop:
                        store.stopGeneration()
                    case .send:
                        send()
                    case .mic:
                        toggleDictation()
                    }
                } label: {
                    ZStack {
                        switch primaryState {
                        case .stop:
                            Circle()
                                .fill(Color.red)
                                .frame(width: 34, height: 34)
                            Image(systemName: "stop.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                        case .send:
                            Circle()
                                .fill(store.accentColor)
                                .frame(width: 34, height: 34)
                            Image(systemName: "arrow.up")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(store.accentForegroundColor)
                        case .mic(let recording):
                            Circle()
                                .fill(recording ? Color.red : Color.primary.opacity(0.08))
                                .frame(width: 34, height: 34)
                            Image(systemName: recording ? "waveform" : "mic.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(recording ? .white : .primary)
                                .symbolEffect(.pulse, isActive: recording)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .animation(.snappy(duration: 0.2), value: primaryState)
                .accessibilityLabel(primaryAccessibilityLabel)
            }

            // Shortcut Cmd+Return untuk keyboard fisik eksternal
            Button("") {
                if canSend {
                    send()
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, isDocked ? 6 : 4)
        .background {
            if theme.useCustomColors {
                RoundedRectangle(cornerRadius: isDocked ? 0 : radius, style: .continuous)
                    .fill(ColorHex.color(theme.surfaceHex))
            } else {
                RoundedRectangle(cornerRadius: isDocked ? 0 : radius, style: .continuous)
                    .fill(.ultraThinMaterial)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: isDocked ? 0 : radius, style: .continuous)
                .stroke(Color.primary.opacity(0.09), lineWidth: isDocked ? 0.5 : 0.9)
        )
        .shadow(color: .black.opacity((isDocked || colorScheme == .dark) ? 0 : 0.06), radius: 10, x: 0, y: 3)
        .frame(maxWidth: 760)
        .padding(.horizontal, isDocked ? 0 : 12)
        .padding(.top, 4)
        .padding(.bottom, isDocked ? 0 : 4)
        // ronde31-attachment-cap: maks 10 lampiran per pesan.
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems,
                      maxSelectionCount: max(1, 10 - attachments.count),
                      matching: .images)
        .onChange(of: photoItems) { _, items in
            Task { await loadPhotos(items) }
        }
        .fullScreenCover(isPresented: $showCameraPicker) {
            CameraImagePicker { captured in
                Task { await appendUIImage(captured, prefix: "kamera") }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFilePicker,
                      allowedContentTypes: [.text, .plainText, .json, .sourceCode, .commaSeparatedText],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { loadFiles(urls) }
        }
        .onChange(of: speech.transcript) { _, newValue in
            // RONDE128_SPEECH_RESTORE_GATE: transkrip pra-restore
            // tidak ditulis ke composer/draft selama restore.
            if speech.isRecording && !newValue.isEmpty
                && !SpeechService.restoreBlocked128 {
                let needsSpace = !dictationBaseText.isEmpty
                    && !dictationBaseText.hasSuffix(" ")
                    && !dictationBaseText.hasSuffix("\n")
                text = dictationBaseText + (needsSpace ? " " : "") + newValue
            }
        }
        .onChange(of: text) { oldValue, newValue in
            if !isSyncingDraftFromStore {
                store.updateCurrentDraftText(newValue)
            }
            if store.settings.sendOnReturn, !speech.isRecording,
               newValue.hasSuffix("\n"), newValue.count == oldValue.count + 1 {
                text = String(newValue.dropLast())
                if canSend && !store.isGenerating {
                    send()
                }
            }
        }
        // RONDE128_SPEECH_RESTORE_GATE: restore bisa mempertahankan
        // selectedChatID yang sama sehingga activeDraftKey tidak
        // berubah; tanpa ini teks composer + lampiran pra-restore
        // menyeberang dan ketikan berikutnya menimpa draft hasil
        // restore. Epoch naik di kedua jalur (Drive + bundle,
        // termasuk rollback bundle: draft lama dimuat ulang).
        .onChange(of: store.restoreEpoch) { _, _ in
            dictationBaseText = ""
            attachments = []
            photoItems = []
            attachmentsChatKey = nil
            loadPersistedDraftForActiveChat()
        }
        .onChange(of: store.activeDraftKey) { _, newKey in
            if attachmentsChatKey != nil && attachmentsChatKey != newKey {
                attachments = []
                photoItems = []
                attachmentsChatKey = nil
            }
            loadPersistedDraftForActiveChat()
        }
        .onChange(of: store.requestComposerFocusCounter) { _, _ in
            focused = true
        }
        .onAppear {
            loadPersistedDraftForActiveChat()
            consumeComposerDraft()
        }
        .onChange(of: store.composerDraft) { _, _ in
            consumeComposerDraft()
        }
    }

    private var primaryAccessibilityLabel: String {
        switch primaryState {
        case .stop: return "Hentikan jawaban AI"
        case .send: return "Kirim pesan"
        case .mic(let rec): return rec ? "Hentikan dikte suara" : "Mulai dikte suara"
        }
    }

    private func compactModeBadge(title: String, icon: String, tint: Color) -> some View {
        Button {
            store.showChatModeSheet = true
            store.hapticSelection()
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func toggleDictation() {
        Task {
            // RONDE46_DICTATION_PENDING_CANCEL: tap kedua saat start
            // menunggu izin = batal, bukan start pesaing.
            if speech.isRecording || speech.isStartingDictation {
                speech.stopDictation()
                store.hapticSelection()
            } else {
                dictationBaseText = text
                let ok = await speech.startDictation(language: store.settings.dictationLanguage,
                                                     privacyLevel: store.currentChatPrivacy)
                if !ok {
                    store.errorBanner = speech.dictationStatusText.isEmpty
                        ? "Izin mikrofon atau pengenalan suara belum aktif. Buka Pengaturan iOS > bays.Ai."
                        : speech.dictationStatusText
                } else {
                    store.hapticSelection()
                }
            }
        }
    }

    private func loadPersistedDraftForActiveChat() {
        let saved = store.currentDraftText()
        guard saved != text else { return }
        isSyncingDraftFromStore = true
        text = saved
        isSyncingDraftFromStore = false
    }

    @ViewBuilder
    private func attachmentPreview(_ att: Attachment) -> some View {
        if att.hasImagePayload {
            ZStack(alignment: .topTrailing) {
                Base64ImageView(
                    id: att.id,
                    mediaFileName: att.mediaFileName,
                    base64: att.imageBase64,
                    squareSize: 56,
                    maxBubbleDimension: nil,
                    cornerRadius: 12
                )
                Button {
                    attachments.removeAll { $0.id == att.id }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.65))
                        .frame(width: 28, height: 28)
                }
                .offset(x: 6, y: -6)
            }
            .padding(.top, 4)
            .padding(.trailing, 4)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                Text(att.fileName).lineLimit(1).font(.caption)
                Button {
                    attachments.removeAll { $0.id == att.id }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 24, height: 24)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(theme.useCustomColors
                        ? ColorHex.color(theme.surfaceHex)
                        : Color(uiColor: .secondarySystemGroupedBackground),
                        in: Capsule())
        }
    }

    private func consumeComposerDraft() {
        guard !store.composerDraft.isEmpty else { return }
        text = store.composerDraft
        store.updateCurrentDraftText(text)
        store.composerDraft = ""
        focused = true
    }

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }

    private func send() {
        if speech.isRecording {
            speech.stopDictation()
        }
        dictationBaseText = ""
        let toSend = text
        let filesToSend = (attachmentsChatKey == nil
                           || attachmentsChatKey == store.activeDraftKey)
            ? attachments : []
        isSyncingDraftFromStore = true
        text = ""
        isSyncingDraftFromStore = false
        store.updateCurrentDraftText("")
        attachments = []
        attachmentsChatKey = nil
        photoItems = []
        focused = false
        store.send(text: toSend, attachments: filesToSend)
    }

    private func pasteFromClipboard() async {
        var didPaste = false
        if let image = UIPasteboard.general.image {
            await appendUIImage(image, prefix: "clipboard")
            didPaste = true
        }
        if let clip = UIPasteboard.general.string, !clip.isEmpty {
            // Ronde 19 (Carbon): cap paste teks 256KB UTF-8 batas
            // scalar agar TextEditor tidak membeku; penanda terlihat.
            let capped = PersistenceStore.capUTF8(clip, maxBytes: 262_144)
            if capped.utf8.count < clip.utf8.count {
                store.showToast("Teks tempelan dipotong ke 256KB", icon: "scissors", isError: true)
            }
            text += (text.isEmpty ? "" : "\n") + capped
            didPaste = true
        }
        if didPaste { store.hapticSuccess() }
    }

    /// Append hanya bila chat pemilik masih aktif dan cap belum penuh.
    private func appendAttachment(_ att: Attachment, for chatKey: String) {
        guard store.activeDraftKey == chatKey, attachments.count < 10 else { return }
        attachmentsChatKey = chatKey
        attachments.append(att)
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        let chatKey = store.activeDraftKey
        for item in items.prefix(max(0, 10 - attachments.count)) {
            guard store.activeDraftKey == chatKey else { break }
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            if let jpegData = await Self.resizeToJPEGDataInBackground(data, maxDimension: 1568) {
                guard store.activeDraftKey == chatKey, attachments.count < 10 else { break }
                // RONDE37_ATTACHMENT_VERIFY
                guard let saved = PersistenceStore.saveChatAttachmentImage(jpegData) else { continue }
                appendAttachment(Attachment(
                    kind: "image",
                    fileName: "foto-\(attachments.count + 1).jpg",
                    mediaFileName: saved.fileName,
                    pixelWidth: saved.width > 0 ? saved.width : nil,
                    pixelHeight: saved.height > 0 ? saved.height : nil
                ), for: chatKey)
            }
        }
        if store.activeDraftKey == chatKey { photoItems = [] }
    }

    private func appendUIImage(_ image: UIImage, prefix: String) async {
        let chatKey = store.activeDraftKey
        guard attachments.count < 10 else {
            store.showToast("Maks 10 lampiran per pesan", icon: "paperclip", isError: true)
            return
        }
        if let jpegData = await Self.resizeImageToJPEGDataInBackground(image, maxDimension: 1568) {
            guard store.activeDraftKey == chatKey, attachments.count < 10 else { return }
            // RONDE37_ATTACHMENT_VERIFY
            guard let saved = PersistenceStore.saveChatAttachmentImage(jpegData) else { return }
            appendAttachment(Attachment(
                kind: "image",
                fileName: "\(prefix)-\(attachments.count + 1).jpg",
                mediaFileName: saved.fileName,
                pixelWidth: saved.width > 0 ? saved.width : nil,
                pixelHeight: saved.height > 0 ? saved.height : nil
            ), for: chatKey)
        }
    }

    nonisolated private static func resizeToJPEGDataInBackground(_ data: Data, maxDimension: CGFloat) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            // Ronde 16: downsample di ImageIO sebelum bitmap penuh ada;
            // cap input 32MB menolak ProRAW/HEIC raksasa sebelum decode.
            guard let image = CappedImage.decode(data, maxPixelSize: Int(maxDimension),
                                                 maxInputBytes: CappedImage.inputMaxBytes) else { return nil }
            return Self.encodeResizedJPEGSync(image, maxDimension: maxDimension)
        }.value
    }

    nonisolated private static func resizeImageToJPEGDataInBackground(_ image: UIImage, maxDimension: CGFloat) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            Self.encodeResizedJPEGSync(image, maxDimension: maxDimension)
        }.value
    }

    nonisolated private static func encodeResizedJPEGSync(_ image: UIImage, maxDimension: CGFloat) -> Data? {
        let size = image.size
        let longest = max(size.width, size.height)
        let finalImage: UIImage
        if longest > maxDimension && longest > 0 {
            let scale = maxDimension / longest
            let newSize = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1.0
            let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
            finalImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: newSize))
            }
        } else {
            finalImage = image
        }
        return finalImage.jpegData(compressionQuality: 0.74)
    }

    private func loadFiles(_ urls: [URL]) {
        let chatKey = store.activeDraftKey
        for url in urls.prefix(max(0, 10 - attachments.count)) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let content = try? CappedFile.text(at: url, maxBytes: CappedFile.attachmentTextMaxBytes) {
                appendAttachment(Attachment(kind: "text", fileName: url.lastPathComponent,
                                              textContent: String(content.prefix(200_000))),
                                 for: chatKey)
            }
        }
    }
}

/// Komponen thumbnail foto nyata dari file Media/<sha256>.jpg atau fallback base64 via ImageThumbnailCache (NSCache 45 MB + ImageIO).
struct Base64ImageView: View {
    let id: UUID
    var mediaFileName: String? = nil
    var base64: String? = nil
    let squareSize: CGFloat?
    let maxBubbleDimension: CGFloat?
    let cornerRadius: CGFloat
    @State private var uiImage: UIImage?

    var body: some View {
        let targetPts = squareSize ?? (maxBubbleDimension ?? 200)
        Group {
            if let uiImage {
                if let side = squareSize {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                } else {
                    let maxDim = maxBubbleDimension ?? 200
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: maxDim, maxHeight: maxDim)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                        )
                }
            } else {
                let fallbackSide = squareSize ?? 80
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: fallbackSide, height: fallbackSide)
                    .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
        }
        .task(id: id) {
            if uiImage == nil {
                let mRef = mediaFileName
                let rawB64 = base64
                let maxPx = Int(targetPts * 2.5)
                let decoded = await Task.detached(priority: .utility) { () -> UIImage? in
                    ImageThumbnailCache.thumbnail(mediaFileName: mRef, base64Fallback: rawB64, maxPixelSize: maxPx)
                }.value
                uiImage = decoded
            }
        }
    }
}

/// Pembungkus UIImagePickerController untuk kamera iPhone.
private struct CameraImagePicker: UIViewControllerRepresentable {
    let onPicked: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPicked: onPicked, dismiss: dismiss)
    }

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onPicked: (UIImage) -> Void
        let dismiss: DismissAction

        init(onPicked: @escaping (UIImage) -> Void, dismiss: DismissAction) {
            self.onPicked = onPicked
            self.dismiss = dismiss
        }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage {
                onPicked(img)
            }
            dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            dismiss()
        }
    }
}

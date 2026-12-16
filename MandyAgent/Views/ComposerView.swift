import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers

struct ComposerView: View {
    @Environment(AppStore.self) private var store
    @Environment(SpeechService.self) private var speech
    @State private var text = ""
    @State private var dictationBaseText = ""
    @State private var attachments: [Attachment] = []
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showCameraPicker = false
    @State private var showFilePicker = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(attachments) { att in
                            attachmentPreview(att)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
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
                        Label("Galeri foto", systemImage: "photo")
                    }
                    Button { showFilePicker = true } label: {
                        Label("File teks", systemImage: "doc")
                    }
                    Button {
                        Task { await pasteFromClipboard() }
                    } label: {
                        Label("Tempel clipboard (teks/gambar)", systemImage: "doc.on.clipboard")
                    }
                    Divider()
                    Button {
                        NotificationCenter.default.post(
                            name: .mandyOpenBrowser,
                            object: store.settings.advanced.browserHomepage)
                    } label: {
                        Label("Buka browser", systemImage: "globe")
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                }

                TextField(speech.isRecording ? "Mendengarkan…" : "Tulis pesan ke \(store.persona(for: store.selectedChat).name)…",
                          text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .submitLabel(store.settings.sendOnReturn ? .send : .return)
                    .onSubmit {
                        if store.settings.sendOnReturn && canSend && !store.isGenerating {
                            send()
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)

                Button {
                    Task {
                        if speech.isRecording {
                            speech.stopDictation()
                        } else {
                            dictationBaseText = text
                            let ok = await speech.startDictation(language: store.settings.dictationLanguage)
                            if !ok {
                                store.errorBanner = "Izin mic / speech ditolak. Aktifkan di Pengaturan iOS > Mandy Agent."
                            }
                        }
                    }
                } label: {
                    Image(systemName: speech.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(speech.isRecording ? .red : .secondary)
                        .symbolEffect(.pulse, isActive: speech.isRecording)
                }

                if store.isGenerating {
                    Button { store.stopGeneration() } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.red, in: Circle())
                    }
                } else {
                    Button { send() } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(canSend ? store.accentColor : Color.secondary.opacity(0.35), in: Circle())
                    }
                    .disabled(!canSend)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.primary.opacity(0.09), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 12, x: 0, y: 4)
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, matching: .images)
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
            if speech.isRecording && !newValue.isEmpty {
                let needsSpace = !dictationBaseText.isEmpty
                    && !dictationBaseText.hasSuffix(" ")
                    && !dictationBaseText.hasSuffix("\n")
                text = dictationBaseText + (needsSpace ? " " : "") + newValue
            }
        }
        .onChange(of: text) { oldValue, newValue in
            if store.settings.sendOnReturn, !speech.isRecording,
               newValue.hasSuffix("\n"), newValue.count == oldValue.count + 1 {
                text = String(newValue.dropLast())
                if canSend && !store.isGenerating {
                    send()
                }
            }
        }
        .onAppear {
            consumeComposerDraft()
        }
        .onChange(of: store.composerDraft) { _, _ in
            consumeComposerDraft()
        }
    }

    @ViewBuilder
    private func attachmentPreview(_ att: Attachment) -> some View {
        if att.kind == "image", let b64 = att.imageBase64 {
            ZStack(alignment: .topTrailing) {
                Base64ImageView(id: att.id, base64: b64, squareSize: 56, maxBubbleDimension: nil, cornerRadius: 12)
                Button {
                    attachments.removeAll { $0.id == att.id }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.65))
                }
                .offset(x: 5, y: -5)
            }
            .padding(.top, 4)
            .padding(.trailing, 4)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                Text(att.fileName).lineLimit(1).font(.caption)
                Button {
                    attachments.removeAll { $0.id == att.id }
                } label: { Image(systemName: "xmark.circle.fill") }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.primary.opacity(0.07), in: Capsule())
        }
    }

    private func consumeComposerDraft() {
        guard !store.composerDraft.isEmpty else { return }
        text = store.composerDraft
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
        let filesToSend = attachments
        text = ""
        attachments = []
        photoItems = []
        store.send(text: toSend, attachments: filesToSend)
    }

    private func pasteFromClipboard() async {
        var didPaste = false
        if let image = UIPasteboard.general.image {
            await appendUIImage(image, prefix: "clipboard")
            didPaste = true
        }
        if let clip = UIPasteboard.general.string, !clip.isEmpty {
            text += (text.isEmpty ? "" : "\n") + clip
            didPaste = true
        }
        if didPaste { store.haptic() }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            if let b64 = await Self.resizeAndEncodeDataInBackground(data, maxDimension: 1568) {
                attachments.append(Attachment(kind: "image",
                                              fileName: "foto-\(attachments.count + 1).jpg",
                                              imageBase64: b64))
            }
        }
        photoItems = []
    }

    private func appendUIImage(_ image: UIImage, prefix: String) async {
        if let b64 = await Self.resizeAndEncodeImageInBackground(image, maxDimension: 1568) {
            attachments.append(Attachment(kind: "image",
                                          fileName: "\(prefix)-\(attachments.count + 1).jpg",
                                          imageBase64: b64))
        }
    }

    nonisolated private static func resizeAndEncodeDataInBackground(_ data: Data, maxDimension: CGFloat) async -> String? {
        await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: data) else { return nil }
            return Self.encodeResizedSync(image, maxDimension: maxDimension)
        }.value
    }

    nonisolated private static func resizeAndEncodeImageInBackground(_ image: UIImage, maxDimension: CGFloat) async -> String? {
        await Task.detached(priority: .userInitiated) {
            Self.encodeResizedSync(image, maxDimension: maxDimension)
        }.value
    }

    nonisolated private static func encodeResizedSync(_ image: UIImage, maxDimension: CGFloat) -> String? {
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
        return finalImage.jpegData(compressionQuality: 0.72)?.base64EncodedString()
    }

    private func loadFiles(_ urls: [URL]) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let content = try? String(contentsOf: url, encoding: .utf8) {
                attachments.append(Attachment(kind: "text", fileName: url.lastPathComponent,
                                              textContent: String(content.prefix(200_000))))
            }
        }
    }
}

/// Komponen thumbnail foto nyata dari base64 (dipakai di Composer 56x56 dan Bubble User ~200pt).
struct Base64ImageView: View {
    let id: UUID
    let base64: String
    let squareSize: CGFloat?
    let maxBubbleDimension: CGFloat?
    let cornerRadius: CGFloat
    @State private var uiImage: UIImage?

    var body: some View {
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
                let raw = base64
                let decoded = await Task.detached(priority: .utility) { () -> UIImage? in
                    guard let data = Data(base64Encoded: raw) else { return nil }
                    return UIImage(data: data)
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

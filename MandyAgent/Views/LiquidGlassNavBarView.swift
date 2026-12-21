import SwiftUI
import Observation
import UIKit
import UniformTypeIdentifiers
// ronde33-clipboard-secret-expiry: teks berpola secret disalin dengan
// kadaluarsa 120 detik + localOnly; teks bersih salin biasa.
private enum Ronde33ClipboardNav {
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


// MARK: - 1. Keyboard Helper & Observer Ringan

enum KeyboardHelper {
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

@Observable
@MainActor
final class KeyboardStateObserver {
    var isVisible: Bool = false
    private var showToken: NSObjectProtocol?
    private var hideToken: NSObjectProtocol?

    init() {
        showToken = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillShowNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isVisible = true
            }
        }
        hideToken = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isVisible = false
            }
        }
    }
}

// MARK: - Safe Area Inset Nav Bar Global (Menembus NavigationSplitView & NavigationStack)

private struct BaysBottomBarInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var baysBottomBarInset: CGFloat {
        get { self[BaysBottomBarInsetKey.self] }
        set { self[BaysBottomBarInsetKey.self] = newValue }
    }
}

private struct BaysScrollBottomInsetModifier: ViewModifier {
    @Environment(\.baysBottomBarInset) private var bottomBarInset
    let extra: CGFloat

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if bottomBarInset + extra > 0 {
                Color.clear
                    .frame(height: bottomBarInset + extra)
                    .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    /// Beri ruang bawah pada List/Form/ScrollView agar item terakhir tidak tertutup kapsul Nav Bar.
    func baysScrollBottomInset(_ extra: CGFloat = 0) -> some View {
        modifier(BaysScrollBottomInsetModifier(extra: extra))
    }
}

// MARK: - 2. Kapsul Nav Bar Bawah iOS 27++ Liquid Glass (4 Tab Custom Penuh)

struct LiquidGlassNavBar: View {
    @Binding var selectedTab: AppTabKind
    let config: NavBarConfig
    var theme: ThemeConfig = ThemeConfig()
    var isGeneratingChat: Bool = false
    var isPCOnline: Bool = false
    var onSelectTab: ((AppTabKind) -> Void)? = nil

    @Namespace private var navNamespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let tabs: [AppTabKind] = AppTabKind.primaryFourTabs

    /// Warna nav mengikuti tema aktif; warna custom user (selain default lama) tetap dihormati.
    private var activeHex: String {
        let raw = config.activeColorHex.uppercased() == "#0A84FF" ? theme.accentHex : config.activeColorHex
        // RONDE96: aksen putih di kapsul terang (atau hitam di kapsul
        // gelap) membuat pil terpilih hilang; ganti warna terbaca.
        let capsuleDark = ColorHex.relativeLuminance(capsuleHex) <= 0.179
        if !capsuleDark && ColorHex.relativeLuminance(raw) > 0.80 { return "#2563EB" }
        if capsuleDark && ColorHex.relativeLuminance(raw) < 0.02 { return "#FFFFFF" }
        return raw
    }
    /// RONDE96: opacity tint bawaan 0,20 kalah oleh ultraThinMaterial
    /// terang sehingga kapsul putih di atas chat hitam. Kapsul bawaan
    /// diberi lantai opacity; warna kapsul custom user dihormati apa adanya.
    private var effectiveCapsuleOpacity: Double {
        config.capsuleColorHex.uppercased() == "#141824"
            ? max(config.capsuleOpacity, 0.72) : config.capsuleOpacity
    }
    private var capsuleHex: String {
        config.capsuleColorHex.uppercased() == "#141824" ? (theme.useCustomColors ? theme.surfaceHex : (colorScheme == .dark ? "#17172B" : "#FFFFFF")) : config.capsuleColorHex
    }
    private var activeColor: Color { ColorHex.color(activeHex) }
    private var activeForeground: Color {
        ColorHex.readableTextColor(on: activeHex, preferredHex: theme.textHex, autoContrast: true)
    }
    private var inactiveForeground: Color {
        ColorHex.readableTextColor(on: capsuleHex, preferredHex: theme.mutedTextHex, autoContrast: theme.autoContrastText)
    }

    private var navAnimation: Animation? {
        if reduceMotion || config.indicatorAnimation == "none" { return nil }
        switch config.indicatorAnimation {
        case "snappy":
            return .spring(response: 0.22, dampingFraction: 0.84)
        case "fade":
            return .easeInOut(duration: 0.18)
        default:
            return .spring(response: 0.30, dampingFraction: 0.77)
        }
    }

    var body: some View {
        let radius = CGFloat(config.cornerRadius)
        let barHeight = CGFloat(config.height)
        let innerRadius = max(radius - 4, 8)

        HStack(spacing: 4) {
            ForEach(tabs) { tab in
                let isSelected = (selectedTab == tab)
                Button {
                    if selectedTab != tab {
                        if config.hapticsEnabled {
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                        if let anim = navAnimation {
                            withAnimation(anim) {
                                selectedTab = tab
                            }
                        } else {
                            selectedTab = tab
                        }
                    } else if config.hapticsEnabled {
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.55)
                    }
                    onSelectTab?(tab)
                } label: {
                    ZStack {
                        if isSelected {
                            RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                                .fill(activeColor)
                                .overlay(
                                    RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                                        .stroke(Color.white.opacity(0.24), lineWidth: 0.7)
                                )
                                .shadow(color: activeColor.opacity(colorScheme == .dark ? 0.32 : 0.24),
                                        radius: 6, x: 0, y: 2)
                                .matchedGeometryEffect(id: "baysActiveNavPill", in: navNamespace)
                        }

                        VStack(spacing: config.showLabels ? 2.5 : 0) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: tab.lineIcon)
                                    .font(.system(size: CGFloat(config.iconSize), weight: config.swiftUIIconWeight))
                                    .symbolRenderingMode(.hierarchical)

                                if tab == .chat && isGeneratingChat {
                                    Circle()
                                        .fill(isSelected ? activeForeground : activeColor)
                                        .frame(width: 5.5, height: 5.5)
                                        .offset(x: 4, y: -2)
                                } else if tab == .pc && isPCOnline {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 5.5, height: 5.5)
                                        .offset(x: 4, y: -2)
                                }
                            }

                            if config.showLabels {
                                Text(tab.label)
                                    .font(.system(size: config.height <= 46 ? 9.5 : 10.5,
                                                  weight: isSelected ? .semibold : .medium,
                                                  design: .rounded))
                                    .lineLimit(1)
                            }
                        }
                        .foregroundStyle(isSelected ? activeForeground : inactiveForeground)
                        .padding(.horizontal, 6)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: max(barHeight - 8, 36))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .accessibilityLabel("Tab \(tab.label)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 4)
        .frame(height: barHeight)
        .background {
            capsuleBackgroundLayer(radius: radius)
        }
        .overlay {
            capsuleBorderLayer(radius: radius)
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.26 : 0.10),
            radius: 14,
            x: 0,
            y: 5
        )
        .padding(.horizontal, CGFloat(config.horizontalMargin))
        .padding(.top, 4)
        .padding(.bottom, min(CGFloat(config.bottomPadding), 2))
    }

    @ViewBuilder
    private func capsuleBackgroundLayer(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let tintCol = ColorHex.color(capsuleHex)

        if reduceTransparency || config.blurStyle == "none" {
            shape.fill(
                config.blurStyle == "none"
                    ? tintCol.opacity(max(config.capsuleOpacity, 0.88))
                    : Color(uiColor: .secondarySystemBackground)
            )
        } else {
            ZStack {
                switch config.blurStyle {
                case "thin":
                    shape.fill(.thinMaterial)
                case "regular":
                    shape.fill(.regularMaterial)
                case "thick":
                    shape.fill(.thickMaterial)
                default:
                    shape.fill(.ultraThinMaterial)
                }

                if effectiveCapsuleOpacity > 0.01 {
                    shape.fill(tintCol.opacity(effectiveCapsuleOpacity))
                }

                if config.showEdgeHighlight {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.06 : 0.34),
                                Color.white.opacity(0.02),
                                Color.clear,
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func capsuleBorderLayer(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if config.showEdgeHighlight && !reduceTransparency && config.blurStyle != "none" {
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(colorScheme == .dark ? 0.18 : 0.68),
                        Color.primary.opacity(0.10),
                        Color.white.opacity(colorScheme == .dark ? 0.08 : 0.32),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.9
            )
        } else {
            shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
        }
    }
}

// MARK: - 3. Halaman Pengaturan > Tampilan > Nav Bar (Full Custom + Live Preview)

struct NavBarSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var previewTab: AppTabKind = .chat

    private let quickActiveColors: [(String, String)] = [
        ("Putih", "#FFFFFF"),
        ("Muse Blue", "#0A84FF"),
        ("Royal", "#2563EB"),
        ("Cyan", "#06B6D4"),
        ("Emerald", "#10B981"),
        ("Orange", "#F97316"),
        ("Violet", "#8B5CF6"),
    ]

    var body: some View {
        @Bindable var store = store
        let cfg = store.settings.navBar

        Form {
            Section {
                VStack(spacing: 14) {
                    HStack {
                        Label("Live Preview Interaktif (Ketuk Tab)", systemImage: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(cfg.height)) pt · R\(Int(cfg.cornerRadius))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)

                    ZStack(alignment: .bottom) {
                        LinearGradient(
                            colors: [
                                ColorHex.color(cfg.activeColorHex).opacity(0.20),
                                Color.white.opacity(0.06),
                                Color(uiColor: .secondarySystemGroupedBackground),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(height: 118)
                        .overlay(alignment: .topLeading) {
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.primary.opacity(0.08))
                                    .frame(width: 120, height: 22)
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(ColorHex.color(cfg.activeColorHex).opacity(0.20))
                                    .frame(width: 84, height: 22)
                            }
                            .padding(14)
                        }

                        LiquidGlassNavBar(
                            selectedTab: $previewTab,
                            config: cfg,
                            theme: store.settings.theme,
                            isGeneratingChat: true,
                            isPCOnline: true
                        )
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
                .listRowInsets(EdgeInsets())
            }

            Section("Preset Cepat") {
                ForEach(NavBarPreset.allCases) { preset in
                    let isCurrent = (cfg.preset == preset.rawValue)
                    Button {
                        store.settings.navBar.applyPreset(preset)
                        if cfg.hapticsEnabled { store.hapticSelection() }
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.label)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(preset.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if isCurrent {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(ColorHex.color(cfg.activeColorHex))
                            }
                        }
                    }
                }
            }

            Section("Ukuran, Tinggi & Posisi Kapsul") {
                Picker("Ukuran Kapsul", selection: Binding(
                    get: { store.settings.navBar.sizePreset },
                    set: { newSize in
                        store.settings.navBar.applySizePreset(newSize)
                        store.settings.navBar.preset = "custom"
                    }
                )) {
                    Text("Kecil").tag("small")
                    Text("Sedang").tag("medium")
                    Text("Besar").tag("large")
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Tinggi Kapsul")
                        Spacer()
                        Text("\(Int(cfg.height)) pt")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.navBar.height, in: 40...72, step: 1)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Margin Samping (Lebar Kapsul)")
                        Spacer()
                        Text("\(Int(cfg.horizontalMargin)) pt")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.navBar.horizontalMargin, in: 12...76, step: 2)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Corner Radius Kapsul")
                        Spacer()
                        Text("\(Int(cfg.cornerRadius)) pt")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.navBar.cornerRadius, in: 10...36, step: 1)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Jarak Bawah")
                        Spacer()
                        Text("\(Int(cfg.bottomPadding)) pt")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.navBar.bottomPadding, in: 0...28, step: 1)
                }
            }

            Section("Label & Ikon Garis") {
                Toggle("Tampilkan Label Kecil", isOn: $store.settings.navBar.showLabels)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Ukuran Ikon")
                        Spacer()
                        Text(String(format: "%.1f pt", cfg.iconSize))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.navBar.iconSize, in: 13...24, step: 0.5)
                }

                Picker("Ketebalan Garis Ikon", selection: $store.settings.navBar.iconWeight) {
                    Text("Regular").tag("regular")
                    Text("Medium").tag("medium")
                    Text("Semibold").tag("semibold")
                    Text("Bold").tag("bold")
                }
            }

            Section("Warna Indikator Aktif & Material Kaca") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(quickActiveColors, id: \.1) { name, hex in
                            let selected = cfg.activeColorHex.uppercased() == hex.uppercased()
                            Button {
                                store.settings.navBar.activeColorHex = hex
                                store.hapticSelection()
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(ColorHex.color(hex))
                                        .frame(width: 18, height: 18)
                                    Text(name)
                                        .font(.caption.weight(.semibold))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    selected ? ColorHex.color(hex).opacity(0.18) : Color.primary.opacity(0.06),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(selected ? ColorHex.color(hex) : Color.clear, lineWidth: 1.2)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }

                HexColorPickerRow(title: "Warna Kapsul Aktif", hex: $store.settings.navBar.activeColorHex)

                Picker("Material Blur Kaca", selection: $store.settings.navBar.blurStyle) {
                    Text("Ultra Thin Glass").tag("ultraThin")
                    Text("Thin Glass").tag("thin")
                    Text("Regular Blur").tag("regular")
                    Text("Thick Blur").tag("thick")
                    Text("Tanpa Blur (Solid)").tag("none")
                }

                HexColorPickerRow(title: "Warna Tint Kapsul", hex: $store.settings.navBar.capsuleColorHex)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Opacity Tint Kapsul")
                        Spacer()
                        Text("\(Int(cfg.capsuleOpacity * 100))%")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $store.settings.navBar.capsuleOpacity, in: 0...1, step: 0.02)
                }

                Toggle("Highlight Bias Tepi Kaca", isOn: $store.settings.navBar.showEdgeHighlight)
            }

            Section("Animasi, Haptic & Perilaku Keyboard") {
                Picker("Animasi Indikator Tab", selection: $store.settings.navBar.indicatorAnimation) {
                    Text("Spring Halus (Default)").tag("spring")
                    Text("Snappy Cepat").tag("snappy")
                    Text("Fade Lembut").tag("fade")
                    Text("Tanpa Animasi").tag("none")
                }
                Toggle("Getaran Haptic Lembut", isOn: $store.settings.navBar.hapticsEnabled)
                Toggle("Sembunyikan Otomatis saat Mengetik", isOn: $store.settings.navBar.autoHideOnKeyboard)
            }

            Section {
                Button(role: .destructive) {
                    store.settings.navBar = NavBarConfig()
                    store.hapticSuccess()
                } label: {
                    Label("Reset Nav Bar ke Default iOS 27 Liquid Glass", systemImage: "arrow.counterclockwise")
                }
            }
        }
        .navigationTitle("Nav Bar Liquid Glass")
        .navigationBarTitleDisplayMode(.inline)
        .baysScrollBottomInset()
    }
}

// MARK: - 4. Tab Gabungan "PC·VM" (PC Ubuntu + VM/Container dalam 1 Tab Bersih)

struct PCAndVMCombinedView: View {
    @Environment(AppStore.self) private var store
    @State private var mode: Int = 0 // 0 = PC Ubuntu, 1 = VM & Container

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Mode PC atau VM", selection: $mode) {
                    Text("PC Ubuntu").tag(0)
                    Text("VM & Container").tag(1)
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(uiColor: .systemGroupedBackground))

            if mode == 0 {
                PCDashboardView()
            } else {
                VMOrchestratorView()
            }
        }
    }
}

// MARK: - 5. Komponen UX Poles v3: Shimmer Status, Seleksi Sebagian Teks, & Toast/Undo

struct ShimmerStatusRow: View {
    let text: String
    let accentColor: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                Circle()
                    .fill(accentColor.opacity(0.18))
                    .frame(width: 22, height: 22)
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(accentColor)
            }

            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .overlay {
                    if !reduceMotion {
                        TimelineView(.animation(minimumInterval: 0.05)) { timeline in
                            let raw = (timeline.date.timeIntervalSinceReferenceDate / 1.5)
                                .truncatingRemainder(dividingBy: 1.0)
                            let phase = CGFloat(raw) * 1.85 - 0.6
                            GeometryReader { geo in
                                LinearGradient(
                                    colors: [.clear, accentColor.opacity(0.45), .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: max(geo.size.width * 0.55, 40))
                                .offset(x: phase * geo.size.width)
                            }
                            .clipped()
                        }
                        .mask(
                            Text(text)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        )
                        .allowsHitTesting(false)
                    }
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.8))
    }
}

/// Sheet UITextView native agar user bisa memblok & menyalin sebagian kata/kalimat di iOS 17–26.
struct SelectableTextSheet: View {
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var copiedAll = false

    var body: some View {
        NavigationStack {
            NativeSelectableTextView(text: text)
                .padding(.horizontal, 8)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            Ronde33ClipboardNav.copy(text) // ronde33-clipboard-secret-expiry
                            copiedAll = true
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        } label: {
                            Label(copiedAll ? "Tersalin" : "Salin Semua",
                                  systemImage: copiedAll ? "checkmark" : "doc.on.doc")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Selesai") { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct NativeSelectableTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.backgroundColor = .clear
        tv.font = UIFont.preferredFont(forTextStyle: .body)
        tv.adjustsFontForContentSizeCategory = true
        tv.textColor = UIColor.label
        tv.textContainerInset = UIEdgeInsets(top: 14, left: 10, bottom: 24, right: 10)
        tv.text = text
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
    }
}

struct ToastOverlayView: View {
    let notice: ToastNotice
    let accentColor: Color
    var accentForeground: Color = .white
    var onUndo: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: notice.icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(notice.isError ? Color.orange : accentColor)

            Text(notice.message)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)

            if notice.canUndo {
                Button(action: onUndo) {
                    Text("Urungkan")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accentForeground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .frame(minHeight: 32)
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tutup notifikasi")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.12), radius: 10, x: 0, y: 4)
        .padding(.horizontal, 16)
    }
}

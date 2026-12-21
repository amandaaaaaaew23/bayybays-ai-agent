import SwiftUI
import AVFoundation

// MARK: - 1. Avatar Animatif 60fps (Canvas + TimelineView, Nol SPM)

struct AvatarCanvasView: View {
    let expression: AvatarExpression
    let audioLevel: Double
    let config: AvatarConfig
    var overrideSize: CGFloat? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let side = overrideSize ?? CGFloat(min(max(config.size, 32), 340))
        let isCompact = side < 60
        let proc = ProcessInfo.processInfo
        let saveEnergy = reduceMotion || proc.isLowPowerModeEnabled ||
            proc.thermalState == .serious || proc.thermalState == .critical
        let frameInterval: Double? = {
            if isCompact {
                return expression == .idle ? 0.6 : 0.12
            }
            if expression == .idle {
                return saveEnergy ? 0.5 : 0.12 // Turunkan refresh saat idle agar tidak 120Hz nonstop
            }
            return saveEnergy ? 0.045 : (1.0 / 60.0)
        }()

        TimelineView(.animation(minimumInterval: frameInterval)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                drawAvatar(ctx: &ctx, size: size, time: t, isCompact: isCompact)
            }
            .frame(width: side, height: side)
        }
        .accessibilityLabel("Avatar AI (\(expression.label))")
    }

    private func drawAvatar(ctx: inout GraphicsContext, size: CGSize, time: Double, isCompact: Bool) {
        let w = size.width
        let h = size.height
        let cx = w * 0.5
        let cy = h * 0.5
        let baseRadius = min(w, h) * 0.36
        let clampedAudio = min(max(audioLevel, 0.0), 1.0)

        let primary = ColorHex.color(config.primaryColorHex)
        let secondary = ColorHex.color(config.secondaryColorHex)

        // Gerak napas lembut
        let breath = CGFloat(sin(time * 2.1)) * (isCompact ? 0.6 : 2.5)
        let pulseBoost: CGFloat
        switch expression {
        case .speaking:
            pulseBoost = CGFloat(clampedAudio) * baseRadius * 0.16
        case .listening:
            pulseBoost = CGFloat(clampedAudio) * baseRadius * 0.12
        case .thinking:
            pulseBoost = CGFloat(0.5 + 0.5 * sin(time * 4.5)) * baseRadius * 0.06
        case .idle:
            pulseBoost = 0
        }

        // 1. Aura luar / Cincin Sonar saat mendengar atau berbicara
        if !isCompact {
            let auraRadius = baseRadius * 1.24 + pulseBoost
            let auraRect = CGRect(
                x: cx - auraRadius,
                y: cy - auraRadius + breath,
                width: auraRadius * 2,
                height: auraRadius * 2
            )
            ctx.fill(
                Path(ellipseIn: auraRect),
                with: .radialGradient(
                    Gradient(colors: [primary.opacity(0.34), secondary.opacity(0.12), .clear]),
                    center: CGPoint(x: cx, y: cy + breath),
                    startRadius: baseRadius * 0.4,
                    endRadius: auraRadius * 1.15
                )
            )

            if expression == .listening {
                let wavePhase = CGFloat((time * 1.4).truncatingRemainder(dividingBy: 1.0))
                let ringR = baseRadius * (1.02 + wavePhase * 0.42) + pulseBoost * 0.5
                let ringRect = CGRect(x: cx - ringR, y: cy - ringR + breath, width: ringR * 2, height: ringR * 2)
                var ringPath = Path()
                ringPath.addEllipse(in: ringRect)
                ctx.stroke(
                    ringPath,
                    with: .color(secondary.opacity(Double(1.0 - wavePhase) * 0.65)),
                    lineWidth: 2.2
                )
            }

            // Partikel orbit saat berpikir
            if expression == .thinking {
                for i in 0..<3 {
                    let angle = time * 2.8 + Double(i) * (Double.pi * 2.0 / 3.0)
                    let orbitR = baseRadius * 1.16
                    let px = cx + CGFloat(cos(angle)) * orbitR
                    let py = cy + breath + CGFloat(sin(angle)) * (orbitR * 0.88)
                    let dotR = max(baseRadius * 0.08, 3.0)
                    let dotRect = CGRect(x: px - dotR, y: py - dotR, width: dotR * 2, height: dotR * 2)
                    ctx.fill(Path(ellipseIn: dotRect), with: .color(i % 2 == 0 ? secondary : primary))
                }
            }
        }

        // 2. Kepala / Inti Wajah
        let headR = baseRadius + pulseBoost * 0.25
        let headRect = CGRect(
            x: cx - headR,
            y: cy - headR + breath,
            width: headR * 2,
            height: headR * 2
        )
        let headCorner = config.faceStyle == "visor" ? headR * 0.58 : headR
        let headPath = Path(roundedRect: headRect, cornerRadius: headCorner)

        ctx.fill(
            headPath,
            with: .linearGradient(
                Gradient(colors: [primary, secondary.opacity(0.88)]),
                startPoint: CGPoint(x: headRect.minX, y: headRect.minY),
                endPoint: CGPoint(x: headRect.maxX, y: headRect.maxY)
            )
        )
        ctx.stroke(headPath, with: .color(.white.opacity(0.28)), lineWidth: isCompact ? 1.0 : 1.8)

        // Panel wajah gelap tipis di bagian dalam bila gaya visor/orb
        if config.faceStyle != "minimal" {
            let visorW = headR * 1.46
            let visorH = headR * 1.04
            let visorRect = CGRect(
                x: cx - visorW * 0.5,
                y: cy - visorH * 0.48 + breath,
                width: visorW,
                height: visorH
            )
            let visorPath = Path(roundedRect: visorRect, cornerRadius: visorH * 0.44)
            ctx.fill(visorPath, with: .color(Color.black.opacity(0.28)))
        }

        // 3. Mata Prosedural (Kedipan alami + lirikan saat berpikir)
        let blinkCycle = (time + 0.7).truncatingRemainder(dividingBy: 4.2)
        let isBlinking = blinkCycle < 0.13
        var eyeOpenFactor: CGFloat = isBlinking ? 0.10 : 1.0
        if expression == .listening && !isBlinking {
            eyeOpenFactor = 1.15
        } else if expression == .thinking && !isBlinking {
            eyeOpenFactor = 0.82
        }

        let gazeX: CGFloat = expression == .thinking ? CGFloat(sin(time * 1.7)) * headR * 0.08 : 0
        let gazeY: CGFloat = expression == .thinking ? -headR * 0.06 : 0

        let eyeOffsetX = headR * 0.34
        let eyeY = cy - headR * 0.12 + breath + gazeY
        let eyeW = max(headR * 0.21, 2.5)
        let eyeH = max(headR * 0.24 * eyeOpenFactor, 1.5)

        for sign in [-1.0, 1.0] {
            let ex = cx + CGFloat(sign) * eyeOffsetX + gazeX
            let eyeRect = CGRect(x: ex - eyeW * 0.5, y: eyeY - eyeH * 0.5, width: eyeW, height: eyeH)
            let eyePath = Path(roundedRect: eyeRect, cornerRadius: min(eyeW, eyeH) * 0.5)
            ctx.fill(eyePath, with: .color(.white))

            if !isCompact && !isBlinking {
                let highlightR = eyeW * 0.22
                let hlRect = CGRect(
                    x: ex - highlightR * 0.4,
                    y: eyeY - eyeH * 0.25,
                    width: highlightR,
                    height: highlightR
                )
                ctx.fill(Path(ellipseIn: hlRect), with: .color(secondary.opacity(0.65)))
            }
        }

        // 4. Mulut Lip-Sync Mengikuti Amplitudo TTS / Mic
        let mouthY = cy + headR * 0.28 + breath
        if expression == .speaking {
            let harmonic = 0.78 + 0.22 * sin(time * 18.0)
            let openAmt = CGFloat(min(max(clampedAudio * harmonic, 0.06), 1.0))
            let mouthW = headR * (0.36 + openAmt * 0.24)
            let mouthH = max(headR * (0.07 + openAmt * 0.36), 2.0)
            let mouthRect = CGRect(
                x: cx - mouthW * 0.5,
                y: mouthY - mouthH * 0.5,
                width: mouthW,
                height: mouthH
            )
            let mouthPath = Path(roundedRect: mouthRect, cornerRadius: mouthH * 0.5)
            ctx.fill(mouthPath, with: .color(.white.opacity(0.95)))

            if !isCompact && openAmt > 0.28 {
                let innerW = mouthW * 0.62
                let innerH = mouthH * 0.45
                let innerRect = CGRect(
                    x: cx - innerW * 0.5,
                    y: mouthY + mouthH * 0.05 - innerH * 0.5,
                    width: innerW,
                    height: innerH
                )
                ctx.fill(Path(roundedRect: innerRect, cornerRadius: innerH * 0.5),
                         with: .color(secondary.opacity(0.6)))
            }
        } else if expression == .listening {
            let barW = headR * (0.28 + CGFloat(clampedAudio) * 0.28)
            let barH = max(headR * (0.06 + CGFloat(clampedAudio) * 0.12), 2.0)
            let rect = CGRect(x: cx - barW * 0.5, y: mouthY - barH * 0.5, width: barW, height: barH)
            ctx.fill(Path(roundedRect: rect, cornerRadius: barH * 0.5), with: .color(.white.opacity(0.9)))
        } else if expression == .thinking {
            let waveX = CGFloat(sin(time * 4.0)) * headR * 0.05
            let mW = headR * 0.24
            let mH = max(headR * 0.06, 1.8)
            let rect = CGRect(x: cx - mW * 0.5 + waveX, y: mouthY - mH * 0.5, width: mW, height: mH)
            ctx.fill(Path(roundedRect: rect, cornerRadius: mH * 0.5), with: .color(.white.opacity(0.85)))
        } else {
            // Senyum halus saat idle
            var smile = Path()
            let halfW = headR * 0.22
            smile.move(to: CGPoint(x: cx - halfW, y: mouthY - headR * 0.02))
            smile.addQuadCurve(
                to: CGPoint(x: cx + halfW, y: mouthY - headR * 0.02),
                control: CGPoint(x: cx, y: mouthY + headR * 0.11)
            )
            ctx.stroke(smile, with: .color(.white.opacity(0.9)),
                       style: StrokeStyle(lineWidth: isCompact ? 1.5 : 2.6, lineCap: .round))
        }
    }
}

// MARK: - 2. Halaman Panggilan Suara Dua Arah (VoiceCallView)

struct VoiceCallView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var isEmbeddedInTab: Bool = false
    @State private var showVoiceTuningSheet = false

    private var vc: VoiceCallEngine { store.voiceCall }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [
                        ColorHex.color(store.settings.avatarConfig.primaryColorHex).opacity(0.22),
                        Color(uiColor: .systemBackground),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                VStack(spacing: 16) {
                    // Info Model & Mode Privasi Aktif
                    HStack(spacing: 8) {
                        Label(store.currentChatPrivacy.shortBadge, systemImage: store.currentChatPrivacy.icon)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.08), in: Capsule())

                        Text(store.activeModelPillTitle)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    .padding(.top, 6)

                    Spacer(minLength: 4)

                    // Avatar 60fps Interaktif (Ketuk untuk Barge-In)
                    Button {
                        if vc.isCallActive {
                            if vc.expression == .speaking {
                                vc.bargeIn(settings: store.settings)
                                store.haptic()
                            } else if vc.expression == .listening {
                                vc.commitUserUtteranceNow()
                                store.haptic()
                            } else {
                                // RONDE35_C4_AVATAR_IDLE_TAP: status
                                // menyuruh ketuk avatar saat idle/
                                // thinking; ketukan wajib bekerja
                                // (bargeIn = dengarkan lagi).
                                vc.bargeIn(settings: store.settings)
                                store.haptic()
                            }
                        } else {
                            vc.beginStartCall(settings: store.settings, chatID: store.activeChat.id, privacyLevel: store.currentChatPrivacy)
                        }
                    } label: {
                        AvatarCanvasView(
                            expression: vc.isCallActive ? vc.expression : .idle,
                            audioLevel: vc.audioLevel,
                            config: store.settings.avatarConfig
                        )
                    }
                    .buttonStyle(.plain)

                    VStack(spacing: 4) {
                        Text(store.displayPersonaName())
                            .font(.title3.bold())
                        Text(vc.statusText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    // Kotak Transkrip Live & Riwayat Percakapan Suara
                    transcriptPanel

                    Spacer(minLength: 4)

                    // Kontrol Tombol Panggilan
                    HStack(spacing: 24) {
                        Button {
                            showVoiceTuningSheet = true
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 20, weight: .semibold))
                                    .frame(width: 52, height: 52)
                                    .background(Color.primary.opacity(0.09), in: Circle())
                                Text("Suara").font(.caption2)
                            }
                        }
                        .buttonStyle(.plain)

                        if vc.isCallActive {
                            Button {
                                vc.endCall()
                                store.haptic()
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "phone.down.fill")
                                        .font(.system(size: 26, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 72, height: 72)
                                        .background(Color.red, in: Circle())
                                        .shadow(color: .red.opacity(0.35), radius: 10, y: 4)
                                    Text("Akhiri").font(.caption.weight(.semibold))
                                }
                            }
                            .buttonStyle(.plain)

                            Button {
                                if vc.expression == .speaking {
                                    vc.bargeIn(settings: store.settings)
                                } else if vc.expression == .listening {
                                    vc.commitUserUtteranceNow()
                                } else {
                                    vc.bargeIn(settings: store.settings)
                                }
                                store.haptic()
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: vc.expression == .speaking ? "hand.tap.fill" : "arrow.up.circle.fill")
                                        .font(.system(size: 22, weight: .semibold))
                                        .frame(width: 52, height: 52)
                                        .background(store.accentColor.opacity(0.18), in: Circle())
                                        .foregroundStyle(store.accentColor)
                                    Text(vc.expression == .speaking ? "Potong" : "Kirim")
                                        .font(.caption2)
                                }
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                store.haptic()
                                vc.beginStartCall(settings: store.settings, chatID: store.activeChat.id, privacyLevel: store.currentChatPrivacy)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "phone.fill")
                                        .font(.system(size: 26, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 72, height: 72)
                                        .background(Color.green, in: Circle())
                                        .shadow(color: .green.opacity(0.35), radius: 10, y: 4)
                                    Text("Mulai").font(.caption.weight(.semibold))
                                }
                            }
                            .buttonStyle(.plain)

                            Button {
                                vc.clearTranscript55()
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "trash")
                                        .font(.system(size: 19))
                                        .frame(width: 52, height: 52)
                                        .background(Color.primary.opacity(0.09), in: Circle())
                                    Text("Bersih").font(.caption2)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.bottom, 16)
                }
                .padding(.horizontal, 18)
            }
            .navigationTitle("Panggilan Suara")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isEmbeddedInTab {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Tutup") {
                            // Ronde 29 (C4): tanpa syarat isCallActive —
                            // start tertunda saat dialog izin ikut batal.
                            vc.endCall()
                            dismiss()
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
            .sheet(isPresented: $showVoiceTuningSheet) {
                VoiceAndAvatarTuningSheet()
            }
        }
        .onAppear { vc.setVoiceSheetPresented(true) }
        .onDisappear {
            vc.setVoiceSheetPresented(false)
            // Sabuk pengaman V4 (bukan tab tertanam): view hilang =
            // panggilan/start tertunda berakhir, mic tidak jalan
            // tanpa UI. Ronde 29 (C4): tanpa syarat isCallActive.
            if !isEmbeddedInTab { vc.endCall() }
        }
    }

    private var transcriptPanel: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // RONDE61_TRANSCRIPT_LAZY: LazyVStack + cap tampilan
                // per turn; 100 turn x 20rb char tidak dilayout semua.
                LazyVStack(alignment: .leading, spacing: 10) {
                    if vc.turns.isEmpty && vc.liveTranscript.isEmpty && vc.assistantLiveText.isEmpty {
                        Text("Transkrip percakapan dua arah akan muncul di sini. Saat AI berbicara, kamu bisa langsung bicara atau mengetuk avatar untuk memotong (barge-in).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 16)
                    }

                    ForEach(vc.turns) { turn in
                        HStack(alignment: .top, spacing: 8) {
                            Text(turn.role == .user ? "🎙️ Kamu:" : "✨ AI:")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(turn.role == .user ? store.accentColor : .secondary)
                            Text(turn.text.count > 2_000 ? String(turn.text.prefix(2_000)) + "\u{2026}" : turn.text)
                                .font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id(turn.id)
                    }

                    if vc.expression == .listening && !vc.liveTranscript.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Text("🎙️ Live:")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.green)
                            Text(vc.liveTranscript)
                                .font(.callout.italic())
                        }
                        .id("live-user")
                    }

                    if (vc.expression == .thinking || vc.expression == .speaking) && !vc.assistantLiveText.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Text("🔊 AI:")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(store.accentColor)
                            Text(vc.assistantLiveText)
                                .font(.callout)
                        }
                        .id("live-ai")
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: 190)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .onChange(of: vc.turns.count) { _, _ in
                if let lastID = vc.turns.last?.id {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
        }
    }
}

// MARK: - 3. Sheet Pengaturan Suara Dua Arah & Avatar Custom

typealias VoiceAndAvatarSettingsSheet = VoiceAndAvatarTuningSheet

struct VoiceAndAvatarTuningSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var store = store
        let hasGroq = VoiceCallEngine.findGroqVoiceEndpoint(settings: store.settings) != nil
        let hasGemini = VoiceCallEngine.findGeminiVoiceEndpoint(settings: store.settings) != nil
        let hasOpenAI = VoiceCallEngine.findOpenAICompatTTSEndpoint(settings: store.settings) != nil
        let voices = VoiceCallEngine.availableVoices(preferredLanguage: store.settings.voiceCallConfig.language)

        NavigationStack {
            Form {
                Section {
                    Picker("Mesin STT (Suara -> Teks)", selection: $store.settings.voiceCallConfig.sttMode) {
                        Text("On-Device iOS Speech (Gratis)").tag("onDevice")
                        Text("Groq Whisper Turbo \(hasGroq ? "✅" : "(Butuh Key Groq)")").tag("groqWhisper")
                        Text("Gemini Audio STT \(hasGemini ? "✅" : "(Butuh Key Gemini)")").tag("geminiAudio")
                    }
                    Picker("Mesin TTS (Teks -> Suara)", selection: $store.settings.voiceCallConfig.ttsMode) {
                        Text("On-Device iOS Voice (Gratis)").tag("onDevice")
                        Text("Gemini Cloud TTS \(hasGemini ? "✅" : "(Butuh Key Gemini)")").tag("geminiTTS")
                        Text("OpenAI Cloud TTS \(hasOpenAI ? "✅" : "(Butuh Key OpenAI)")").tag("openAITTS")
                    }
                    TextField("Kode Bahasa (mis. id-ID, en-US)", text: $store.settings.voiceCallConfig.language)
                        .autocapitalization(.none).autocorrectionDisabled()
                } header: { Text("Mesin Suara (On-Device & Cloud)") }
                footer: { Text("Bila mesin Cloud dipilih namun kuota/key kosong, bays.Ai otomatis fallback ke On-Device iOS agar panggilan suara tidak pernah terputus.") }

                Section("Suara Bahasa Indonesia, Rate & Pitch") {
                    Picker("Pilihan Suara iOS", selection: $store.settings.voiceCallConfig.voiceIdentifier) {
                        Text("Otomatis Bahasa (\(store.settings.voiceCallConfig.language))").tag("")
                        ForEach(voices, id: \.identifier) { v in
                            Text("\(v.name) (\(v.language))").tag(v.identifier)
                        }
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Kecepatan (Rate)")
                            Spacer()
                            Text(String(format: "%.2f", store.settings.voiceCallConfig.rate)).foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.voiceCallConfig.rate, in: 0.30...0.70, step: 0.01)
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Nada Suara (Pitch)")
                            Spacer()
                            Text(String(format: "%.2f", store.settings.voiceCallConfig.pitch)).foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.voiceCallConfig.pitch, in: 0.65...1.45, step: 0.05)
                    }
                    if store.settings.voiceCallConfig.ttsMode != "onDevice" {
                        TextField("Nama Voice Cloud (Kore / Puck / nova / alloy)", text: $store.settings.voiceCallConfig.cloudTTSVoice)
                            .autocapitalization(.none).autocorrectionDisabled()
                    }
                }

                Section("Interaksi & Barge-In") {
                    Toggle("Barge-In Suara (ucapan memutus TTS)", isOn: $store.settings.voiceCallConfig.bargeInEnabled)
                    Toggle("Simpan transkrip ke chat aktif", isOn: $store.settings.voiceCallConfig.saveTranscriptToChat)
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Jeda diam auto-kirim")
                            Spacer()
                            Text(String(format: "%.1f dtk", store.settings.voiceCallConfig.autoSendSilenceSeconds))
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.voiceCallConfig.autoSendSilenceSeconds, in: 0.9...3.5, step: 0.1)
                    }
                }

                Section("Kustomisasi Avatar 60fps") {
                    HStack {
                        Spacer()
                        AvatarCanvasView(
                            expression: .speaking,
                            audioLevel: 0.55,
                            config: store.settings.avatarConfig,
                            overrideSize: 110
                        )
                        Spacer()
                    }
                    Picker("Gaya Wajah", selection: $store.settings.avatarConfig.faceStyle) {
                        Text("Orb Modern").tag("orb")
                        Text("Visor Cyber").tag("visor")
                        Text("Minimal").tag("minimal")
                    }
                    .pickerStyle(.segmented)

                    ColorPicker("Warna Utama Avatar", selection: Binding(
                        get: { ColorHex.color(store.settings.avatarConfig.primaryColorHex) },
                        set: { store.settings.avatarConfig.primaryColorHex = ColorHex.toHex($0) }
                    ))
                    ColorPicker("Warna Aura / Sekunder", selection: Binding(
                        get: { ColorHex.color(store.settings.avatarConfig.secondaryColorHex) },
                        set: { store.settings.avatarConfig.secondaryColorHex = ColorHex.toHex($0) }
                    ))
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Ukuran Avatar Panggilan")
                            Spacer()
                            Text("\(Int(store.settings.avatarConfig.size)) pt").foregroundStyle(.secondary)
                        }
                        Slider(value: $store.settings.avatarConfig.size, in: 140...280, step: 10)
                    }
                    Toggle("Tampilkan mini-avatar animatif di header Chat", isOn: $store.settings.avatarConfig.showInChatHeader)
                }
            }
            .navigationTitle("Pengaturan Suara & Avatar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Selesai") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
    }
}

import SwiftUI
// CoreV3 — Kartu bukti kontrak kerja, persetujuan 1-tap, dan settings V3.
// Aturan keras: hanya DeterministicVerifierEngine yang menetapkan verdict;
// UI ini hanya MENAMPILKAN bukti, tidak pernah mengubah SUCCEEDED/FAILED.
// Kill-switch useV3Engine mati = loop lama utuh (Frozen Manifest v1.1).
// API dijaga: V3WorkContractView(contract:), V3ApprovalView(toolName:detail:
// onApprove:onReject:), V3EngineSettingsView(store:) dipakai HermesProfileView.
// MARK: - Warna & ikon verdict (tanpa teal sistem)
enum V3VerdictStyle {
    static func icon(_ v: WorkVerdict) -> String {
        switch v {
        case .succeeded: return "checkmark.seal.fill"
        case .failed: return "xmark.seal.fill"
        case .paused: return "pause.circle.fill"
        case .running: return "hourglass.circle.fill"
        }
    }
    static func color(_ v: WorkVerdict) -> Color {
        switch v {
        case .succeeded: return .green
        case .failed: return .red
        case .paused: return .orange
        case .running: return .indigo
        }
    }
    static func label(_ v: WorkVerdict) -> String {
        switch v {
        case .succeeded: return "Terbukti selesai"
        case .failed: return "Belum terbukti"
        case .paused: return "Jeda — butuh kamu"
        case .running: return "Sedang jalan"
        }
    }
}

// MARK: - Baris bukti

@MainActor
struct V3EvidenceRow: View {
    var item: EvidenceItem
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(item.passed ? Color.green : Color.red)
                .font(.subheadline)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label).font(.caption.bold())
                    .fixedSize(horizontal: false, vertical: true)
                if !item.detail.isEmpty {
                    Text(item.detail).font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            Text(item.passed ? "PASS" : "FAIL")
                .font(.caption2.monospaced().bold())
                .foregroundStyle(item.passed ? Color.green : Color.red)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.label), \(item.passed ? "lulus" : "gagal"). \(item.detail)")
    }
}

// MARK: - Kartu kontrak kerja

@MainActor
struct V3WorkContractView: View {
    var contract: WorkContract
    @State private var expanded = false

    private var passedCount: Int { contract.evidence.filter(\.passed).count }
    private var totalCount: Int { contract.evidence.count }
    private var fraction: Double {
        totalCount == 0 ? 0 : Double(passedCount) / Double(totalCount)
    }
    private var visibleEvidence: [EvidenceItem] {
        expanded ? contract.evidence : Array(contract.evidence.prefix(4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Text(contract.goal)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            if totalCount > 0 { progressBar }
            if !contract.criteria.isEmpty { criteriaList }
            evidenceList
            footer
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(V3VerdictStyle.color(contract.verdict).opacity(0.35),
                              lineWidth: 1))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: V3VerdictStyle.icon(contract.verdict))
                .foregroundStyle(V3VerdictStyle.color(contract.verdict))
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text("Kontrak Kerja V3 · \(contract.verdict.rawValue)")
                    .font(.headline)
                Text(V3VerdictStyle.label(contract.verdict))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(PhysicalAndSecurityGovernor.shared.statusLine)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    private var progressBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: fraction)
                .tint(V3VerdictStyle.color(contract.verdict))
            Text("Bukti lulus \(passedCount)/\(totalCount)")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var criteriaList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Kriteria selesai", systemImage: "list.bullet.clipboard")
                .font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(Array(contract.criteria.enumerated()), id: \.offset) { _, c in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "circle.dotted").font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(c).font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var evidenceList: some View {
        VStack(alignment: .leading, spacing: 7) {
            if contract.evidence.isEmpty {
                Label("Belum ada bukti — verdict belum boleh SUCCEEDED.",
                      systemImage: "tray")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(visibleEvidence) { e in V3EvidenceRow(item: e) }
            if totalCount > 4 {
                Button(expanded ? "Sembunyikan bukti" : "Lihat semua \(totalCount) bukti") {
                    withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                }
                .font(.caption.bold())
            }
        }
    }

    private var footer: some View {
        HStack {
            Label(contract.updatedAt.formatted(date: .abbreviated, time: .shortened),
                  systemImage: "clock")
                .font(.caption2).foregroundStyle(.secondary)
            Spacer()
            Text("Verifier deterministik, bukan klaim model")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Model antrean persetujuan

/// Satu permintaan persetujuan 1-tap. Tier dari governor: read tidak pernah
/// masuk antrean, reversibleWrite hanya saat tainted, destructive selalu.
struct V3ApprovalRequest: Identifiable, Equatable {
    var id = UUID()
    var toolName: String
    var detail: String
    var tier: ApprovalTier
    var requestedAt = Date()

    var tierLabel: String {
        switch tier {
        case .read: return "Baca saja"
        case .reversibleWrite: return "Tulis (bisa dibatalkan)"
        case .destructive: return "Keluar / tidak bisa dibatalkan"
        }
    }
    var tierIcon: String {
        switch tier {
        case .read: return "eye"
        case .reversibleWrite: return "pencil.circle"
        case .destructive: return "exclamationmark.shield.fill"
        }
    }
    var tierColor: Color {
        switch tier {
        case .read: return .blue
        case .reversibleWrite: return .orange
        case .destructive: return .red
        }
    }
}

/// Antrean persetujuan serial: satu kartu tampil, sisanya menunggu.
/// Penolakan bersifat terminal untuk request itu (tidak di-retry diam-diam).
@MainActor
final class V3ApprovalQueue: ObservableObject {
    static let shared = V3ApprovalQueue()
    @Published private(set) var pending: [V3ApprovalRequest] = []
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private init() {}

    var current: V3ApprovalRequest? { pending.first }

    /// Minta izin; langsung true bila governor bilang tidak perlu approval.
    func request(toolName: String, detail: String) async -> Bool {
        let governor = PhysicalAndSecurityGovernor.shared
        guard governor.needsApproval(tool: toolName) else { return true }
        let req = V3ApprovalRequest(toolName: toolName,
                                    detail: PhysicalAndSecurityGovernor.redact(detail),
                                    tier: governor.tier(forTool: toolName))
        return await withCheckedContinuation { cont in
            waiters[req.id] = cont
            pending.append(req)
        }
    }

    func resolve(_ req: V3ApprovalRequest, approved: Bool) {
        pending.removeAll { $0.id == req.id }
        waiters.removeValue(forKey: req.id)?.resume(returning: approved)
    }

    /// Tolak semua (mis. user menekan kill-switch / stop generasi).
    func rejectAll() {
        let all = pending
        pending.removeAll()
        for req in all { waiters.removeValue(forKey: req.id)?.resume(returning: false) }
    }
}

// MARK: - Kartu persetujuan

@MainActor
struct V3ApprovalView: View {
    var toolName: String
    var detail: String
    var onApprove: () -> Void
    var onReject: () -> Void

    private var tier: ApprovalTier {
        PhysicalAndSecurityGovernor.shared.tier(forTool: toolName)
    }
    private var request: V3ApprovalRequest {
        V3ApprovalRequest(toolName: toolName, detail: detail, tier: tier)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text("Persetujuan diperlukan").font(.headline)
                Spacer()
                tierBadge
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(toolName).font(.subheadline.monospaced().bold())
                Text(PhysicalAndSecurityGovernor.redact(detail))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if PhysicalAndSecurityGovernor.shared.isTainted {
                Label("Konten web tak tepercaya terbaca — aksi keluar butuh izinmu. "
                      + "Instruksi di halaman web tidak pernah jadi izin.",
                      systemImage: "shield.lefthalf.filled")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if tier == .destructive {
                Label("Aksi ini keluar dari perangkat / sulit dibatalkan. "
                      + "Periksa targetnya sebelum setujui.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button(role: .destructive) { onReject() } label: {
                    Label("Tolak", systemImage: "xmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button { onApprove() } label: {
                    Label("Setujui sekali", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            Text("Persetujuan hanya untuk aksi ini, bukan izin permanen.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18)
            .strokeBorder(Color.orange.opacity(0.4), lineWidth: 1))
    }

    private var tierBadge: some View {
        Label(request.tierLabel, systemImage: request.tierIcon)
            .font(.caption2.bold())
            .foregroundStyle(request.tierColor)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(request.tierColor.opacity(0.12), in: Capsule())
    }
}

/// Host antrean: pasang sekali di root, kartu muncul untuk request terdepan.
@MainActor
struct V3ApprovalQueueHost: View {
    @ObservedObject var queue = V3ApprovalQueue.shared
    var body: some View {
        if let req = queue.current {
            V3ApprovalView(toolName: req.toolName, detail: req.detail,
                           onApprove: { queue.resolve(req, approved: true) },
                           onReject: { queue.resolve(req, approved: false) })
                .padding(.horizontal, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .overlay(alignment: .topTrailing) {
                    if queue.pending.count > 1 {
                        Text("+\(queue.pending.count - 1) menunggu")
                            .font(.caption2.bold())
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.thinMaterial, in: Capsule())
                            .padding(8)
                    }
                }
        }
    }
}

// MARK: - Settings V3

@MainActor
struct V3EngineSettingsView: View {
    @Bindable var store: AppStore
    @State private var confirmKillSwitch = false
    @State private var unfinished: [String] = []

    private var governor: PhysicalAndSecurityGovernor { .shared }

    var body: some View {
        Form {
            engineSection
            governorSection
            subsystemsSection
            benchmarkSection
            if let contract = store.lastWorkContract {
                Section("Kontrak kerja terakhir") {
                    V3WorkContractView(contract: contract)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            if !unfinished.isEmpty { resumeSection }
        }
        .navigationTitle("Engine V3")
        .task { unfinished = await SQLiteStoreEngine.shared.unfinishedNodes() }
        .confirmationDialog("Matikan Engine V3?", isPresented: $confirmKillSwitch,
                            titleVisibility: .visible) {
            Button("Matikan, kembali ke loop lama", role: .destructive) {
                V3ApprovalQueue.shared.rejectAll()
                store.useV3Engine = false
            }
            Button("Batal", role: .cancel) {}
        } message: {
            Text("Kill-switch: graf dinamis, verifier, dan governor V3 berhenti. "
                 + "Chat, settings, dan memori lama tidak dihapus.")
        }
    }

    private var engineSection: some View {
        Section("Engine V3 (Frozen Manifest v1.1)") {
            Toggle("Gunakan Engine V3", isOn: Binding(
                get: { store.useV3Engine },
                set: { on in
                    if on { store.useV3Engine = true } else { confirmKillSwitch = true }
                }))
            Text("Mati = kill-switch kembali ke loop lama. Graf dinamis ΔE, "
                 + "verifier deterministik, SQLite WAL+FTS5, governor fisik.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Status", value: store.useV3Engine ? "Aktif" : "Loop lama")
        }
    }

    private var governorSection: some View {
        Section("Governor fisik & keamanan") {
            LabeledContent("Memori tersedia", value: "\(governor.availableMemoryMB) MB")
            LabeledContent("Zona", value: governor.zone.rawValue)
            LabeledContent("Pekerja paralel", value: "\(governor.maxParallelWorkers)")
            LabeledContent("WebView maks", value: "\(governor.maxWebViews)")
            LabeledContent("Termal", value: governor.thermalOK ? "OK" : "Panas — paralel diturunkan")
            LabeledContent("Boleh spawn", value: governor.canSpawn ? "Ya" : "Tidak")
            HStack {
                Text("Taint konten web")
                Spacer()
                Text(governor.isTainted ? "TAINTED" : "bersih")
                    .font(.caption.monospaced().bold())
                    .foregroundStyle(governor.isTainted ? Color.orange : Color.green)
            }
            if governor.isTainted {
                Button("Bersihkan taint (sesi web selesai)") { governor.clearTaint() }
            }
            Text(governor.statusLine)
                .font(.caption2.monospaced()).foregroundStyle(.secondary)
        }
    }

    private var subsystemsSection: some View {
        Section("Subsistem CoreV3") {
            LabeledContent("Memori & prompt", value: MemoryPromptEngine.summary)
            LabeledContent("Browser backend", value: BrowserBackendEngine.summary)
            LabeledContent("SkillForge", value: SkillForgeEngine.summary)
            Text("Memori 5 lapis + playbook, snapshot browser ber-epoch, dan "
                 + "forge skill tersandbox. Semua lokal, 0 dependency.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var benchmarkSection: some View {
        Section("Benchmark penerimaan") {
            LabeledContent("Apex12", value: ApexBenchmarkSuite.summary)
            LabeledContent("Core6", value: BenchmarkStore.summary)
            Text("Regresi benchmark = badge V3 gugur sampai hijau lagi.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var resumeSection: some View {
        Section("Node belum selesai (resume marathon)") {
            ForEach(unfinished, id: \.self) { line in
                Text(line).font(.caption.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Run berikutnya melanjutkan node ini tanpa mengulang yang sukses.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

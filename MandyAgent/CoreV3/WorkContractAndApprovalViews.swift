import SwiftUI

// UI slim CoreV3: kartu kontrak kerja + persetujuan 1-tap + kill-switch.

struct V3WorkContractView: View {
    var contract: WorkContract
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: contract.verdict == .succeeded
                      ? "checkmark.seal.fill" : contract.verdict == .paused
                      ? "pause.circle.fill" : "xmark.seal.fill")
                Text("Kontrak Kerja V3 · \(contract.verdict.rawValue)").font(.headline)
                Spacer()
                Text(PhysicalAndSecurityGovernor.shared.statusLine)
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Text(contract.goal).font(.subheadline).lineLimit(2)
            ForEach(contract.evidence) { e in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: e.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(e.passed ? .green : .red)
                    VStack(alignment: .leading) {
                        Text(e.label).font(.caption.bold())
                        Text(e.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct V3ApprovalView: View {
    var toolName: String
    var detail: String
    var onApprove: () -> Void
    var onReject: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Persetujuan diperlukan", systemImage: "hand.raised.fill")
                .font(.headline)
            Text("\(toolName): \(detail)").font(.subheadline)
            if PhysicalAndSecurityGovernor.shared.isTainted {
                Text("Konten web tak tepercaya terbaca — aksi keluar butuh izinmu.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Tolak", role: .destructive) { onReject() }
                Spacer()
                Button("Setujui") { onApprove() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
    }
}

struct V3EngineSettingsView: View {
    @Bindable var store: AppStore
    var body: some View {
        Form {
            Section("Engine V3 (Frozen Manifest v1.1)") {
                Toggle("Gunakan Engine V3", isOn: $store.useV3Engine)
                Text("Mati = kill-switch kembali ke loop lama. Graf dinamis ΔE, "
                     + "verifier deterministik, SQLite WAL+FTS5, governor fisik.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Governor",
                               value: PhysicalAndSecurityGovernor.shared.statusLine)
                LabeledContent("Benchmark", value: ApexBenchmarkSuite.summary)
            }
        }
        .navigationTitle("Engine V3")
    }
}

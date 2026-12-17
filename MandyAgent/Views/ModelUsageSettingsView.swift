import SwiftUI

/// Panel Penggunaan & Limit Model: data nyata dari respons API + header provider.
/// Kuota yang tidak diberi provider ditampilkan "tidak diketahui", tidak dikarang.
struct ModelUsageSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var showResetConfirm = false

    private var usage: ModelUsageStore { ModelUsageStore.shared }

    var body: some View {
        List {
            Section {
                LabeledContent("Model aktif", value: store.activeModelPillTitle)
                Text(store.activeModelUsageSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("Total request tercatat", value: "\(usage.totalRequests)")
                LabeledContent("Total token tercatat",
                               value: ModelUsageRecord.compact(usage.totalTokens))
            } header: {
                Text("Ringkasan")
            } footer: {
                Text("Token hanya terhitung bila provider mengirim data usage di respons. Limit hanya diketahui bila provider mengirim header limit atau menolak dengan HTTP 429; selebihnya jujur ditampilkan tidak diketahui.")
            }

            if usage.records.isEmpty {
                Section {
                    Text("Belum ada request tercatat. Kirim pesan chat dulu, statistik per model akan muncul di sini.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Per Model / Provider") {
                    ForEach(usage.records) { rec in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("\(rec.provider) · \(rec.model)")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(2)
                                Spacer()
                                if rec.isCurrentlyRateLimited {
                                    Text("LIMIT 429")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(.red, in: Capsule())
                                }
                            }
                            Text("\(rec.requests) request · \(rec.successes) sukses · \(rec.errors) error"
                                 + (rec.rateLimitHits > 0 ? " · \(rec.rateLimitHits)x kena 429" : ""))
                                .font(.caption)
                            Text(rec.tokenLabel + (rec.usageKnownRequests > 0
                                 ? " (dari \(rec.usageKnownRequests) respons ber-usage)" : ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(rec.limitStatusLabel)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(rec.isCurrentlyRateLimited ? .red : .secondary)
                            if let last = rec.lastUsedAt {
                                Text("Terakhir dipakai \(ModelUsageRecord.timeLabel(last))"
                                     + (rec.lastError.map { " · error terakhir: \($0)" } ?? ""))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                        }
                        .padding(.vertical, 3)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                usage.reset(provider: rec.provider, model: rec.model)
                            } label: {
                                Label("Reset", systemImage: "trash")
                            }
                        }
                    }
                }
            }

            Section {
                Button(role: .destructive) {
                    showResetConfirm = true
                } label: {
                    Label("Reset Semua Statistik", systemImage: "arrow.counterclockwise")
                }
                .disabled(usage.records.isEmpty)
            }
        }
        .navigationTitle("Penggunaan & Limit Model")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Reset semua statistik penggunaan model?",
                            isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("Reset Semua", role: .destructive) { usage.resetAll() }
            Button("Batal", role: .cancel) {}
        }
    }
}

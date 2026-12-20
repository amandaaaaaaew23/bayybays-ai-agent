import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RemoteTestSettingsView: View {
    @Environment(AppStore.self) private var store
    // ronde33-remote-code-masked
    @State private var showCode = false
    @State private var confirmRegenerate = false

    var body: some View {
        Form {
            Section {
                Toggle("Aktifkan Remote Test bays", isOn: Binding(
                    get: { store.remoteTest.isEnabled },
                    set: { store.remoteTest.setEnabled($0) }
                ))
                HStack {
                    Circle()
                        .fill(store.remoteTest.isConnected ? Color.green : Color.gray)
                        .frame(width: 10, height: 10)
                    Text(store.remoteTest.statusLabel)
                        .font(.subheadline)
                }
            } header: {
                Text("Status")
            } footer: {
                Text("Penguji bisa mengirim perintah uji (prompt, ping, state, stop) ke aplikasi ini lewat broker MQTT publik dan menerima hasilnya. Aplikasi harus terbuka di layar.")
            }

            Section("Kode Pairing") {
                // ronde33-remote-code-masked: default tersembunyi,
                // reveal otomatis sembunyi lagi dalam 30 detik.
                if showCode {
                    Text(store.remoteTest.pairingCode)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                } else {
                    Text(String(repeating: "•", count: 12))
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.disabled)
                }
                Button {
                    showCode.toggle()
                } label: {
                    Label(showCode ? "Sembunyikan kode" : "Tampilkan kode (30 detik)",
                          systemImage: showCode ? "eye.slash" : "eye")
                }
                Button {
                    // ronde33-remote-code-masked: salinan kadaluarsa
                    // 120 detik + tidak ikut Universal Clipboard.
                    UIPasteboard.general.setItems(
                        [[UTType.plainText.identifier: store.remoteTest.pairingCode]],
                        options: [.expirationDate: Date().addingTimeInterval(120),
                                  .localOnly: true])
                    store.showToast("Kode pairing disalin (kadaluarsa 120 dtk)", icon: "doc.on.doc")
                } label: {
                    Label("Salin kode", systemImage: "doc.on.doc")
                }
                Button(role: .destructive) {
                    confirmRegenerate = true
                } label: {
                    Label("Ganti kode baru", systemImage: "arrow.triangle.2.circlepath")
                }
            }

            Section {
                Text("Siapa pun yang punya kode pairing bisa memerintah aplikasi ini seolah mengetik di chat, termasuk memakai tool agent. Berikan kode hanya ke penguji yang kamu percaya, dan matikan fitur ini bila tidak dipakai. Ganti kode bila curiga bocor.")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            } header: {
                Text("Peringatan Keamanan")
            }

            Section("Log Perintah Terakhir") {
                if store.remoteTest.commandLog.isEmpty {
                    Text("Belum ada perintah masuk.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(store.remoteTest.commandLog.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                    }
                }
            }
        }
        .navigationTitle("Remote Test bays")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: showCode) {
            guard showCode else { return }
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if !Task.isCancelled { showCode = false }
        }
        .onDisappear { showCode = false }
        .confirmationDialog("Ganti kode pairing?", isPresented: $confirmRegenerate,
                            titleVisibility: .visible) {
            Button("Ganti Kode (Penguji Lama Terputus)", role: .destructive) {
                showCode = false
                store.remoteTest.regenerateCode()
            }
            Button("Batal", role: .cancel) {}
        } message: {
            Text("Kode lama langsung tidak berlaku; semua penguji harus pairing ulang dengan kode baru.")
        }
    }
}

import SwiftUI
import UIKit

struct RemoteTestSettingsView: View {
    @Environment(AppStore.self) private var store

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
                Text(store.remoteTest.pairingCode)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                Button {
                    UIPasteboard.general.string = store.remoteTest.pairingCode
                    store.showToast("Kode pairing disalin", icon: "doc.on.doc")
                } label: {
                    Label("Salin kode", systemImage: "doc.on.doc")
                }
                Button(role: .destructive) {
                    store.remoteTest.regenerateCode()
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
    }
}

import SwiftUI

struct BackgroundSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var bg = store.background
        Form {
            Section {
                Toggle("Tetap On di Latar Belakang", isOn: $bg.keepAliveEnabled)
                Toggle("Audio Senyap Penjaga (volume 0)", isOn: $bg.silentAudioEnabled)
                    .disabled(!bg.keepAliveEnabled)
                LabeledContent("Status", value: bg.statusLabel)
                if let wake = bg.lastBackgroundWake {
                    LabeledContent("Terakhir dibangunkan iOS",
                                   value: wake.formatted(date: .omitted, time: .shortened))
                }
            } header: {
                Text("Latar Belakang")
            } footer: {
                Text("Saat tugas agent jalan atau Remote Test nyala, bays.Ai memutar audio senyap volume 0 agar iOS tidak membekukannya saat kamu pindah aplikasi. Dampak: baterai sedikit lebih boros selama aktif. Tanpa tugas dan Remote Test mati, penjaga berhenti sendiri. iOS tetap bisa membunuh aplikasi bila memori penuh atau kamu force-quit dari app switcher.")
            }

            Section {
                Toggle("Dynamic Island / Live Activity", isOn: $bg.liveActivityEnabled)
                    // RONDE48_LA_TOGGLE_IMMEDIATE: toggle ini satu-
                    // satunya penulis liveActivityEnabled; matikan =
                    // activity diakhiri sekarang juga, bukan menunggu
                    // update agent berikutnya (agent menunggu LLM lama
                    // = Dynamic Island membeku; selesai sebelum update
                    // = "Selesai" tampil 20 dtk meski toggle off).
                    .onChange(of: bg.liveActivityEnabled) { _, enabled in
                        if !enabled {
                            store.liveActivity.end(
                                finishedStatus: nil, isError: false,
                                immediate: true)
                        }
                    }
                LabeledContent("Izin Live Activity", value: store.liveActivity.authorizationLabel)
                LabeledContent("Sedang tampil", value: store.liveActivity.isActivityRunning ? "Ya" : "Tidak")
                Toggle("Notifikasi Tugas Selesai/Gagal", isOn: $bg.notifyOnFinish)
            } header: {
                Text("Dynamic Island")
            } footer: {
                Text("Saat agent mengerjakan tugas, Dynamic Island menampilkan logo bays.Ai, judul tugas, status, langkah, dan waktu berjalan. Selesai/gagal: tampil sebentar lalu hilang. Tidak ada tugas: tidak tampil, tapi latar belakang tetap siaga.")
            }

            Section {
                Label("Extension Live Activity memakai App ID tambahan di AltStore/SideStore. Varian timpa Spotify mungkin butuh 1 slot App ID ekstra; bila slot habis, install bisa gagal sampai slot bebas (biasanya 7 hari).", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } header: {
                Text("Peringatan App ID")
            }
        }
        .navigationTitle("Latar Belakang & Dynamic Island")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.liveActivity.refreshAuthorization() }
    }
}

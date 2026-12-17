import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// Atribut Live Activity bays.Ai. File ini masuk target aplikasi utama
/// DAN target widget extension BaysLiveActivity (lihat project.yml).
struct BaysActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var status: String        // "Menalar…", "Menjalankan browser…", "Selesai"
        var step: Int             // langkah saat ini
        var totalSteps: Int       // total langkah (0 = tidak diketahui)
        var startedAt: Date       // untuk timer berjalan di Dynamic Island
        var isFinished: Bool
        var isError: Bool
    }
    var taskTitle: String
    var modelLabel: String
}
#endif

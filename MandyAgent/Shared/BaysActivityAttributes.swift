import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// Atribut Live Activity bays.Ai. File ini masuk target aplikasi utama
/// DAN target widget extension BaysLiveActivity (lihat project.yml).
struct BaysActivityAttributes: ActivityAttributes {
    /// Ronde32: versi skema logis. Sengaja BUKAN stored property:
    /// menambah field Codable bisa menggagalkan decode Live Activity
    /// lama yang masih ditahan sistem sesudah update aplikasi.
    static let schemaVersion = 2
    static let maxTaskTitleChars = 120
    static let maxModelLabelChars = 64
    static let maxStatusChars = 160

    static func cappedTaskTitle(_ raw: String) -> String {
        String(raw.prefix(maxTaskTitleChars))
    }
    static func cappedModelLabel(_ raw: String) -> String {
        String(raw.prefix(maxModelLabelChars))
    }
    static func cappedStatus(_ raw: String) -> String {
        String(raw.prefix(maxStatusChars))
    }
    static func clampedStep(_ step: Int, totalSteps: Int) -> Int {
        min(max(step, 0), min(max(totalSteps, 0), 1_000))
    }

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

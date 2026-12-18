import Foundation
import UIKit

// Keep-awake: layar tetap menyala selama tugas panjang + silent background
// audio (BackgroundKeepAliveService existing). Selalu dipulihkan di semua jalur.

@MainActor
final class KeepAwakeCoordinator {
    static let shared = KeepAwakeCoordinator()
    private var reasons: Set<String> = []
    private var background: BackgroundKeepAliveService?
    private init() {}

    func attach(background: BackgroundKeepAliveService) { self.background = background }

    func acquire(reason: String) {
        reasons.insert(reason)
        UIApplication.shared.isIdleTimerDisabled = true
        background?.acquire(reason: reason)
    }

    func release(reason: String) {
        reasons.remove(reason)
        background?.release(reason: reason)
        if reasons.isEmpty { UIApplication.shared.isIdleTimerDisabled = false }
    }

    func releaseAll() {
        for r in reasons { background?.release(reason: r) }
        reasons.removeAll()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    var isActive: Bool { !reasons.isEmpty }
}

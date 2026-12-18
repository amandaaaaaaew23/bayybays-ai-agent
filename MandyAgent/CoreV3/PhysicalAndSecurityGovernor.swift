import Foundation
import Darwin
import UIKit

// Governor fisik + keamanan: satu-satunya "batas" yang sah adalah fisika iOS
// (memori/termal/lifecycle) dan isolasi secret — bukan caps buatan.

enum MemoryZone: String { case green, yellow, red }

enum ApprovalTier: Int { case read = 0, reversibleWrite = 1, destructive = 2 }

@MainActor
final class PhysicalAndSecurityGovernor {
    static let shared = PhysicalAndSecurityGovernor()
    /// true setelah membaca konten web tak tepercaya: write/POST keluar
    /// butuh persetujuan 1-tap (pola sentinel/taint Muse).
    private(set) var isTainted = false
    private init() {}

    var availableMemoryMB: Int { Int(os_proc_available_memory()) / 1_048_576 }

    var zone: MemoryZone {
        switch availableMemoryMB {
        case 650...: return .green
        case 300..<650: return .yellow
        default: return .red
        }
    }

    var thermalOK: Bool {
        ProcessInfo.processInfo.thermalState == .nominal
            || ProcessInfo.processInfo.thermalState == .fair
    }

    /// Paralelisme mengikuti fisika, bukan angka kaku.
    var maxParallelWorkers: Int {
        guard thermalOK else { return 1 }
        switch zone { case .green: return 4; case .yellow: return 2; case .red: return 1 }
    }

    var maxWebViews: Int { zone == .green ? 2 : 1 }
    var canSpawn: Bool { zone != .red && thermalOK }

    func markTainted() { isTainted = true }
    func clearTaint() { isTainted = false }

    /// Tier persetujuan per tool. Tainted menaikkan write keluar ke tier 2.
    func tier(forTool name: String) -> ApprovalTier {
        let destructive = ["pc_exec", "shell_exec", "file_delete", "connector_call",
                           "mcp_call", "wallet", "send_message"]
        let write = ["file_write", "browser_click", "browser_type", "browser_chat_turn",
                     "app_control", "job_create", "memory", "skill_install"]
        if destructive.contains(where: { name.contains($0) }) { return .destructive }
        if write.contains(where: { name.contains($0) }) {
            return isTainted ? .destructive : .reversibleWrite
        }
        return .read
    }

    func needsApproval(tool name: String) -> Bool { tier(forTool: name) == .destructive }

    /// Secret hanya boleh lewat placeholder; nilai Keychain tidak pernah
    /// masuk prompt/SQLite/log. Deteksi pola secret mentah untuk redaksi.
    static func containsRawSecret(_ text: String) -> Bool {
        let patterns = ["sk-", "ghp_", "AKIA", "xoxb-", "-----BEGIN"]
        return patterns.contains { text.contains($0) }
    }

    static func redact(_ text: String) -> String {
        var out = text
        for p in ["sk-", "ghp_", "AKIA", "xoxb-"] {
            while let r = out.range(of: p) {
                let tail = out[r.lowerBound...].prefix(while: { !$0.isWhitespace })
                out.replaceSubrange(r.lowerBound..<out.index(r.lowerBound, offsetBy: tail.count),
                                    with: "{{SECRET:REDACTED}}")
            }
        }
        return out
    }

    var statusLine: String {
        "memori \(availableMemoryMB)MB zona \(zone.rawValue) paralel \(maxParallelWorkers) tainted \(isTainted)"
    }
}

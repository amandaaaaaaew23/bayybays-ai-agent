import Foundation
import UIKit

/// Penyimpanan lokal: settings.json + satu file per chat di Documents/MandyAgent/
/// Folder ini terekspos ke aplikasi Files (UIFileSharingEnabled) supaya user
/// punya akses penuh ke datanya sendiri.
enum PersistenceStore {
    static var root: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("MandyAgent", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static var chatsDir: URL {
        let dir = root.appendingPathComponent("chats", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    /// Workspace sandbox untuk tool file agent.
    static var agentWorkspace: URL {
        let dir = root.appendingPathComponent("AgentWorkspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    /// Direktori unduhan Browser Rasa Mises (terbuka langsung di app Files iOS).
    static var downloadsDir: URL {
        let dir = root.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    static func loadSettings() -> AppSettings {
        let url = root.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: url),
              let s = try? decoder.decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return s
    }

    static func saveSettings(_ settings: AppSettings) {
        let url = root.appendingPathComponent("settings.json")
        if let data = try? encoder.encode(settings) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadChats() -> [Chat] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: chatsDir, includingPropertiesForKeys: nil) else { return [] }
        var chats: [Chat] = []
        for f in files where f.pathExtension == "json" {
            if let data = try? Data(contentsOf: f),
               let chat = try? decoder.decode(Chat.self, from: data) {
                if chat.messages.isEmpty {
                    // Migrasi v2: bersihkan chat 0 pesan yang menumpuk di v1
                    try? fm.removeItem(at: f)
                } else {
                    chats.append(chat)
                }
            }
        }
        return chats.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func saveChat(_ chat: Chat) {
        // Invarian v2: chat 0 pesan tidak pernah disimpan ke disk
        guard !chat.messages.isEmpty else {
            deleteChat(id: chat.id)
            return
        }
        let url = chatsDir.appendingPathComponent("\(chat.id.uuidString).json")
        if let data = try? encoder.encode(chat) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func deleteChat(id: UUID) {
        try? FileManager.default.removeItem(at: chatsDir.appendingPathComponent("\(id.uuidString).json"))
    }

    static func saveMediaImage(_ data: Data, fileName: String) -> String? {
        let url = root.appendingPathComponent(fileName)
        do {
            try data.write(to: url, options: .atomic)
            return fileName
        } catch {
            return nil
        }
    }

    static func loadMediaImage(fileName: String) -> UIImage? {
        guard !fileName.isEmpty else { return nil }
        let url = root.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    static func loadMCPAudit() -> [MCPAuditEntry] {
        let url = root.appendingPathComponent("mcp_audit.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([MCPAuditEntry].self, from: data) else { return [] }
        return list
    }

    static func saveMCPAudit(_ entries: [MCPAuditEntry]) {
        let url = root.appendingPathComponent("mcp_audit.json")
        if let data = try? encoder.encode(entries) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - v3 Persistence (Memori 5 Lapis, Outbox Offline, Evaluasi & Proposal, Full Backup)

    static func loadMemoriesV3() -> [MemoryItem] {
        let url = root.appendingPathComponent("memories_v3.json")
        guard let data = try? Data(contentsOf: url),
              let items = try? decoder.decode([MemoryItem].self, from: data) else { return [] }
        return items
    }

    static func saveMemoriesV3(_ items: [MemoryItem]) {
        let url = root.appendingPathComponent("memories_v3.json")
        if let data = try? encoder.encode(items) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadOutbox() -> [OutboxItem] {
        let url = root.appendingPathComponent("outbox.json")
        guard let data = try? Data(contentsOf: url),
              let items = try? decoder.decode([OutboxItem].self, from: data) else { return [] }
        return items
    }

    static func saveOutbox(_ items: [OutboxItem]) {
        let url = root.appendingPathComponent("outbox.json")
        if let data = try? encoder.encode(items) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadEvalLogs() -> [EvalLogEntry] {
        let url = root.appendingPathComponent("eval_logs.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([EvalLogEntry].self, from: data) else { return [] }
        return list
    }

    static func saveEvalLogs(_ entries: [EvalLogEntry]) {
        let url = root.appendingPathComponent("eval_logs.json")
        if let data = try? encoder.encode(entries) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadProposals() -> [ImprovementProposal] {
        let url = root.appendingPathComponent("eval_proposals.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([ImprovementProposal].self, from: data) else { return [] }
        return list
    }

    static func saveProposals(_ list: [ImprovementProposal]) {
        let url = root.appendingPathComponent("eval_proposals.json")
        if let data = try? encoder.encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func exportFullBundle(_ bundle: FullAppBackupBundle) -> Data? {
        try? encoder.encode(bundle)
    }

    static func importFullBundle(data: Data) -> FullAppBackupBundle? {
        if let full = try? decoder.decode(FullAppBackupBundle.self, from: data) {
            return full
        }
        // Fallback kompatibilitas file backup v1/v2 lama
        if let (legacySettings, legacyChats) = importAll(data: data) {
            let migratedMems = legacySettings.memories.map {
                MemoryItem(category: .fact, content: $0, sensitivity: .personal, sourceRef: "import-v1")
            }
            return FullAppBackupBundle(
                settings: legacySettings,
                chats: legacyChats,
                memories: migratedMems,
                evalLogs: [],
                proposals: [],
                outbox: []
            )
        }
        return nil
    }

    static func exportAll(settings: AppSettings, chats: [Chat]) -> Data? {
        struct Bundle: Codable { var settings: AppSettings; var chats: [Chat]; var exportedAt: Date }
        return try? encoder.encode(Bundle(settings: settings, chats: chats, exportedAt: Date()))
    }

    static func importAll(data: Data) -> (AppSettings, [Chat])? {
        struct Bundle: Codable { var settings: AppSettings; var chats: [Chat]; var exportedAt: Date? }
        guard let b = try? decoder.decode(Bundle.self, from: data) else { return nil }
        return (b.settings, b.chats)
    }

    // MARK: - Poles Final v3 Persistence (Draft Ketikan per Chat & Browser Mises)

    static func loadChatDrafts() -> [String: String] {
        let url = root.appendingPathComponent("chat_drafts.json")
        guard let data = try? Data(contentsOf: url),
              let map = try? decoder.decode([String: String].self, from: data) else { return [:] }
        return map
    }

    static func saveChatDrafts(_ drafts: [String: String]) {
        let url = root.appendingPathComponent("chat_drafts.json")
        if let data = try? encoder.encode(drafts) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadBrowserTabs() -> [BrowserTabSnapshotRecord] {
        let url = root.appendingPathComponent("browser_tabs.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([BrowserTabSnapshotRecord].self, from: data) else { return [] }
        return list
    }

    static func saveBrowserTabs(_ list: [BrowserTabSnapshotRecord]) {
        let url = root.appendingPathComponent("browser_tabs.json")
        if let data = try? encoder.encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadBrowserHistory() -> [BrowserHistoryItem] {
        let url = root.appendingPathComponent("browser_history.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([BrowserHistoryItem].self, from: data) else { return [] }
        return list
    }

    static func saveBrowserHistory(_ list: [BrowserHistoryItem]) {
        let url = root.appendingPathComponent("browser_history.json")
        if let data = try? encoder.encode(Array(list.prefix(500))) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadBrowserBookmarks() -> [BrowserBookmarkItem] {
        let url = root.appendingPathComponent("browser_bookmarks.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? decoder.decode([BrowserBookmarkItem].self, from: data) else {
            return BrowserBookmarkItem.defaultDAppsAndSites
        }
        return list
    }

    static func saveBrowserBookmarks(_ list: [BrowserBookmarkItem]) {
        let url = root.appendingPathComponent("browser_bookmarks.json")
        if let data = try? encoder.encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadBrowserUserscripts() -> [BrowserUserscript] {
        let url = root.appendingPathComponent("browser_userscripts.json")
        guard let data = try? Data(contentsOf: url),
              var saved = try? decoder.decode([BrowserUserscript].self, from: data) else {
            return BrowserUserscript.builtInCatalog
        }
        let existingIDs = Set(saved.map(\.id))
        for builtIn in BrowserUserscript.builtInCatalog where !existingIDs.contains(builtIn.id) {
            saved.append(builtIn)
        }
        return saved
    }

    static func saveBrowserUserscripts(_ list: [BrowserUserscript]) {
        let url = root.appendingPathComponent("browser_userscripts.json")
        if let data = try? encoder.encode(list) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadBrowserGMStorage() -> [String: [String: String]] {
        let url = root.appendingPathComponent("browser_gm_storage.json")
        guard let data = try? Data(contentsOf: url),
              let map = try? decoder.decode([String: [String: String]].self, from: data) else { return [:] }
        return map
    }

    static func saveBrowserGMStorage(_ map: [String: [String: String]]) {
        let url = root.appendingPathComponent("browser_gm_storage.json")
        if let data = try? encoder.encode(map) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func loadBrowserDesktopDomains() -> Set<String> {
        let url = root.appendingPathComponent("browser_desktop_domains.json")
        guard let data = try? Data(contentsOf: url),
              let arr = try? decoder.decode([String].self, from: data) else { return [] }
        return Set(arr)
    }

    static func saveBrowserDesktopDomains(_ domains: Set<String>) {
        let url = root.appendingPathComponent("browser_desktop_domains.json")
        if let data = try? encoder.encode(Array(domains).sorted()) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

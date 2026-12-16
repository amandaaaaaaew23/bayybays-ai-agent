import Foundation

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
                chats.append(chat)
            }
        }
        return chats.sorted { $0.updatedAt > $1.updatedAt }
    }

    static func saveChat(_ chat: Chat) {
        let url = chatsDir.appendingPathComponent("\(chat.id.uuidString).json")
        if let data = try? encoder.encode(chat) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func deleteChat(id: UUID) {
        try? FileManager.default.removeItem(at: chatsDir.appendingPathComponent("\(id.uuidString).json"))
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
}

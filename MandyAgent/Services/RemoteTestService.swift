import Foundation
import Observation

/// Remote Test/Kontrol Mandy: MQTT 3.1.1 minimal over WebSocket (broker publik),
/// nol dependensi. Default mati; Bayu menyalakan manual dan memberi kode pairing ke Mandy.
/// Topik: baysai/<kode>/cmd (masuk) dan baysai/<kode>/result (keluar).
@Observable
@MainActor
final class RemoteTestService {
    private(set) var isEnabled: Bool = UserDefaults.standard.bool(forKey: "remote_test_enabled")
    private(set) var pairingCode: String = UserDefaults.standard.string(forKey: "remote_test_code") ?? ""
    private(set) var statusLabel: String = "Mati"
    private(set) var isConnected: Bool = false
    private(set) var commandLog: [String] = []

    private weak var store: AppStore?
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private var receiveBuffer = Data()
    private var reconnectAttempt = 0
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var packetID: UInt16 = 1
    private var runningPromptID: String?

    private let brokerURL = URL(string: "wss://broker.hivemq.com:8884/mqtt")!

    func attach(store: AppStore) {
        self.store = store
        if pairingCode.count < 16 {
            pairingCode = Self.makeCode()
            UserDefaults.standard.set(pairingCode, forKey: "remote_test_code")
        }
        if isEnabled { connect() }
    }

    func setEnabled(_ on: Bool) {
        isEnabled = on
        UserDefaults.standard.set(on, forKey: "remote_test_enabled")
        if on { reconnectAttempt = 0; connect() } else { disconnect(reason: "Mati") }
    }

    func regenerateCode() {
        pairingCode = Self.makeCode()
        UserDefaults.standard.set(pairingCode, forKey: "remote_test_code")
        log("Kode pairing diganti")
        if isEnabled { disconnect(reason: "Kode diganti"); connect() }
    }

    static func makeCode() -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<20).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    private var cmdTopic: String { "baysai/\(pairingCode)/cmd" }
    private var resultTopic: String { "baysai/\(pairingCode)/result" }

    // MARK: - Koneksi

    private func connect() {
        guard isEnabled, task == nil else { return }
        statusLabel = "Menghubungkan ke broker…"
        var req = URLRequest(url: brokerURL)
        req.setValue("mqtt", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let s = URLSession(configuration: .default)
        session = s
        let t = s.webSocketTask(with: req)
        task = t
        t.resume()
        sendRaw(Self.connectPacket(clientID: "baysai-\(pairingCode.prefix(8))-\(Int.random(in: 1000...9999))"))
        receiveLoop()
        startPing()
    }

    private func disconnect(reason: String) {
        pingTask?.cancel(); pingTask = nil
        reconnectTask?.cancel(); reconnectTask = nil
        if let t = task { sendRaw(Data([0xE0, 0x00])); t.cancel(with: .normalClosure, reason: nil) }
        task = nil
        session?.invalidateAndCancel(); session = nil
        isConnected = false
        statusLabel = reason
    }

    private func scheduleReconnect() {
        guard isEnabled else { return }
        task = nil; isConnected = false
        reconnectAttempt += 1
        let delay = min(60.0, pow(2.0, Double(min(reconnectAttempt, 6))))
        statusLabel = "Terputus, coba lagi \(Int(delay)) dtk…"
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.isEnabled else { return }
            self.connect()
        }
    }

    private func startPing() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self, !Task.isCancelled, self.isEnabled else { return }
                self.sendRaw(Data([0xC0, 0x00])) // PINGREQ
            }
        }
    }

    private func receiveLoop() {
        task?.receive { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .failure:
                    if self.isEnabled { self.scheduleReconnect() }
                case .success(let msg):
                    switch msg {
                    case .data(let d): self.ingest(d)
                    case .string(let str): self.ingest(Data(str.utf8))
                    @unknown default: break
                    }
                    if self.task != nil { self.receiveLoop() }
                }
            }
        }
    }

    private func sendRaw(_ data: Data) {
        task?.send(.data(data)) { [weak self] err in
            if err != nil {
                Task { @MainActor in self?.scheduleReconnect() }
            }
        }
    }

    // MARK: - Paket MQTT 3.1.1 minimal

    private static func encodeRemainingLength(_ n: Int) -> Data {
        var x = n; var out = Data()
        repeat {
            var b = UInt8(x % 128); x /= 128
            if x > 0 { b |= 0x80 }
            out.append(b)
        } while x > 0
        return out
    }

    private static func utf8Field(_ s: String) -> Data {
        let d = Data(s.utf8)
        var out = Data([UInt8(d.count >> 8), UInt8(d.count & 0xFF)])
        out.append(d)
        return out
    }

    private static func packet(type: UInt8, body: Data) -> Data {
        var out = Data([type])
        out.append(encodeRemainingLength(body.count))
        out.append(body)
        return out
    }

    private static func connectPacket(clientID: String) -> Data {
        var body = utf8Field("MQTT")
        body.append(contentsOf: [0x04, 0x02, 0x00, 0x3C]) // v3.1.1, clean session, keepalive 60
        body.append(utf8Field(clientID))
        return packet(type: 0x10, body: body)
    }

    private func subscribePacket(topic: String) -> Data {
        packetID &+= 1
        var body = Data([UInt8(packetID >> 8), UInt8(packetID & 0xFF)])
        body.append(Self.utf8Field(topic))
        body.append(0x00) // QoS0
        return Self.packet(type: 0x82, body: body)
    }

    private static func publishPacket(topic: String, payload: Data) -> Data {
        var body = utf8Field(topic)
        body.append(payload)
        return packet(type: 0x30, body: body) // QoS0
    }

    /// Parse stream paket dari buffer (bisa terpotong/bergabung antar frame WS).
    private func ingest(_ data: Data) {
        receiveBuffer.append(data)
        while true {
            guard receiveBuffer.count >= 2 else { return }
            var idx = 1; var multiplier = 1; var remaining = 0; var complete = false
            while idx < receiveBuffer.count && idx <= 4 {
                let b = receiveBuffer[idx]
                remaining += Int(b & 0x7F) * multiplier
                multiplier *= 128
                idx += 1
                if b & 0x80 == 0 { complete = true; break }
            }
            guard complete else { return }
            let total = idx + remaining
            guard receiveBuffer.count >= total else { return }
            let first = receiveBuffer[0]
            let body = receiveBuffer.subdata(in: idx..<total)
            receiveBuffer.removeSubrange(0..<total)
            handlePacket(firstByte: first, body: body)
        }
    }

    private func handlePacket(firstByte: UInt8, body: Data) {
        switch firstByte & 0xF0 {
        case 0x20: // CONNACK
            if body.count >= 2, body[1] == 0 {
                isConnected = true
                reconnectAttempt = 0
                statusLabel = "Terhubung, menunggu perintah Mandy"
                sendRaw(subscribePacket(topic: cmdTopic))
                log("Terhubung ke broker")
            } else {
                statusLabel = "Broker menolak koneksi"
                scheduleReconnect()
            }
        case 0x30: // PUBLISH masuk
            let qos = (firstByte >> 1) & 0x03
            guard body.count >= 2 else { return }
            let topicLen = Int(body[0]) << 8 | Int(body[1])
            guard body.count >= 2 + topicLen else { return }
            var offset = 2 + topicLen
            if qos > 0 { offset += 2 }
            guard body.count >= offset else { return }
            let payload = body.subdata(in: offset..<body.count)
            handleCommand(payload)
        default:
            break // SUBACK, PINGRESP, dll
        }
    }

    // MARK: - Perintah

    private func log(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        commandLog.insert("\(f.string(from: Date())) \(s)", at: 0)
        if commandLog.count > 30 { commandLog.removeLast(commandLog.count - 30) }
    }

    private func publishResult(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        sendRaw(Self.publishPacket(topic: resultTopic, payload: data))
    }

    private func handleCommand(_ payload: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            log("Perintah bukan JSON, ditolak"); return
        }
        let id = obj["id"] as? String ?? UUID().uuidString
        let type = obj["type"] as? String ?? ""
        guard (obj["token"] as? String) == pairingCode else {
            log("Token salah, perintah \(type) ditolak")
            publishResult(["id": id, "ok": false, "error": "token salah"])
            return
        }
        log("Perintah masuk: \(type)")
        switch type {
        case "ping":
            publishResult(["id": id, "ok": true, "type": "pong",
                           "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
                           "model": store?.activeModelPillTitle ?? "?",
                           "generating": store?.isGenerating ?? false])
        case "state":
            publishResult(stateObject(id: id))
        case "stop":
            store?.stopGeneration()
            publishResult(["id": id, "ok": true, "type": "stopped"])
        case "prompt":
            let text = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let newChat = obj["newChat"] as? Bool ?? false
            guard !text.isEmpty else {
                publishResult(["id": id, "ok": false, "error": "text kosong"]); return
            }
            Task { [weak self] in await self?.runPrompt(id: id, text: text, newChat: newChat) }
        default:
            publishResult(["id": id, "ok": false, "error": "type tidak dikenal: \(type)"])
        }
    }

    private func stateObject(id: String) -> [String: Any] {
        guard let store else { return ["id": id, "ok": false, "error": "store belum siap"] }
        return ["id": id, "ok": true, "type": "state",
                "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
                "model": store.activeModelPillTitle,
                "generating": store.isGenerating,
                "tab": store.selectedTab.rawValue,
                "chatCount": store.chats.count,
                "queued": store.queuedSteeringMessages.count,
                "errorBanner": store.errorBanner ?? ""]
    }

    private func runPrompt(id: String, text: String, newChat: Bool) async {
        guard let store else {
            publishResult(["id": id, "ok": false, "error": "store belum siap"]); return
        }
        if runningPromptID != nil {
            publishResult(["id": id, "ok": false, "error": "prompt remote lain masih jalan"]); return
        }
        runningPromptID = id
        defer { runningPromptID = nil }
        let start = Date()
        if newChat { store.newChat() }
        store.selectedTab = .chat
        let baselineChatID = store.selectedChatID
        let baselineCount = store.activeChat.messages.count
        store.send(text: text, attachments: [], bypassSecretWarning: true)
        // Tunggu mulai (chat baru terbuat / generating) maks 8 dtk
        var waited = 0.0
        while !store.isGenerating && waited < 8 {
            if let err = store.errorBanner, store.selectedChatID == baselineChatID,
               store.activeChat.messages.count == baselineCount {
                publishResult(["id": id, "ok": false, "error": err,
                               "durationMs": Int(Date().timeIntervalSince(start) * 1000)])
                return
            }
            try? await Task.sleep(nanoseconds: 200_000_000); waited += 0.2
        }
        // Tunggu selesai maks 600 dtk
        waited = 0
        while store.isGenerating && waited < 600 {
            try? await Task.sleep(nanoseconds: 500_000_000); waited += 0.5
        }
        let chatID = store.generatingChatID ?? store.selectedChatID
        let messages = chatID.flatMap { store.chat(for: $0)?.messages } ?? store.activeChat.messages
        let answer = messages.last(where: { $0.role == .assistant })?.content ?? ""
        let toolCount = messages.suffix(12).reduce(0) { $0 + $1.toolCalls.count }
        let ok = !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        log("Prompt selesai ok=\(ok) tool=\(toolCount)")
        publishResult(["id": id, "ok": ok,
                       "answer": String(answer.prefix(6000)),
                       "toolCount": toolCount,
                       "durationMs": Int(Date().timeIntervalSince(start) * 1000),
                       "error": ok ? "" : (store.errorBanner ?? "jawaban kosong")])
    }
}

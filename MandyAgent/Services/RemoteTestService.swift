import Foundation
import Observation
import CryptoKit

/// Remote Test/Kontrol bays: MQTT 3.1.1 minimal over WebSocket (broker publik),
/// nol dependensi. Default mati; Bayu menyalakan manual dan memberi kode pairing ke penguji.
/// Ronde 11: nama topik = SHA-256(kode) terpotong, BUKAN kode itu sendiri —
/// broker publik bisa di-subscribe wildcard (baysai/#), jadi kode di nama
/// topik = token bocor ke siapa pun. Kode disimpan di Keychain.
@Observable
@MainActor
final class RemoteTestService {
    private(set) var isEnabled: Bool = UserDefaults.standard.bool(forKey: "remote_test_enabled")
    private(set) var pairingCode: String =
        KeychainStore.loadStatus(account: "remote-test-pairing-code").value ?? ""
    /// Ronde 27: true bila kode mungkin ada tetapi Keychain terkunci
    /// sementara; pairing nonaktif, kode baru tidak dibuat/disimpan.
    private(set) var pairingCodeTemporarilyUnavailable = false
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
    private var runningPromptStartedAt: Date?
    private var promptTask: Task<Void, Never>?
    private var lastResultObject: [String: Any]? = {
        guard let data = UserDefaults.standard.data(forKey: "remote_test_last_result"),
              let obj = try? CappedJSON.parseObject(with: data) as? [String: Any] else { return nil }
        return obj
    }()
    private var generation = 0
    // Ronde 32: nonce perintah yang sudah diterima (anti-replay).
    private var seenRemoteNonces: [String: Date] = [:]
    private var isSocketOpen = false
    private var reconnectScheduled = false
    private var socketDelegate: RemoteSocketDelegate?

    private let brokerURL = URL(string: "wss://broker.hivemq.com:8884/mqtt")!

    /// Ronde 27: kode baru (termasuk migrasi legacy) HANYA bila
    /// .notFound. Terkunci -> false, tanpa generate/save/hapus legacy.
    /// Kode .ok yang terlalu pendek juga false (tidak ditimpa diam-diam).
    @discardableResult
    private func refreshPairingCode() -> Bool {
        switch KeychainStore.loadStatus(account: "remote-test-pairing-code") {
        case .ok(let code):
            pairingCodeTemporarilyUnavailable = false
            pairingCode = code
            return code.count >= 16
        case .notFound:
            pairingCodeTemporarilyUnavailable = false
            // Migrasi kode lama dari UserDefaults ke Keychain lalu hapus plaintext.
            let legacy = UserDefaults.standard.string(forKey: "remote_test_code") ?? ""
            // RONDE39_KEYCHAIN_BOOL: legacy plaintext hanya dihapus
            // sesudah salinan Keychain terbukti tersimpan+terbaca.
            // Save gagal = kode+legacy lama dipertahankan, pairing
            // dinyatakan nonaktif terang (bukan jalan dgn kode in-memory
            // yang hilang diam-diam sesudah restart).
            let candidate = legacy.count >= 16 ? legacy : Self.makeCode()
            guard KeychainStore.save(candidate, account: "remote-test-pairing-code"),
                  KeychainStore.loadStatus(account: "remote-test-pairing-code").value == candidate
            else {
                pairingCodeTemporarilyUnavailable = true
                log("Migrasi kode pairing ke Keychain gagal; legacy dipertahankan")
                return false
            }
            pairingCode = candidate
            UserDefaults.standard.removeObject(forKey: "remote_test_code")
            return true
        case .temporarilyUnavailable:
            pairingCodeTemporarilyUnavailable = true
            return false
        }
    }

    private var pairingUnavailableLabel: String {
        pairingCodeTemporarilyUnavailable
            ? "Keychain terkunci sementara — pairing nonaktif"
            : "Kode pairing tidak valid — pairing nonaktif"
    }

    func attach(store: AppStore) {
        self.store = store
        let usable = refreshPairingCode()
        if isEnabled && usable { connect(); store.background.acquire(reason: "Remote Test") }
        else if isEnabled { statusLabel = pairingUnavailableLabel }
    }

    func setEnabled(_ on: Bool) {
        isEnabled = on
        UserDefaults.standard.set(on, forKey: "remote_test_enabled")
        if on {
            reconnectAttempt = 0
            if refreshPairingCode() { connect(); store?.background.acquire(reason: "Remote Test") }
            else { statusLabel = pairingUnavailableLabel }
        }
        else { disconnect(reason: "Mati"); store?.background.release(reason: "Remote Test") }
    }

    func regenerateCode() {
        // Ronde 27: rotate eksplisit boleh bila kode terbaca/belum ada,
        // tetapi terkunci sementara = jangan buat/simpan kode baru.
        if KeychainStore.loadStatus(account: "remote-test-pairing-code")
            .isTemporarilyUnavailable {
            pairingCodeTemporarilyUnavailable = true
            statusLabel = pairingUnavailableLabel
            log("Ganti kode ditolak: Keychain terkunci sementara")
            return
        }
        // RONDE39_KEYCHAIN_BOOL: rotasi hanya diklaim+disambungkan
        // sesudah kode baru terbukti tersimpan. Gagal = kode lama tetap
        // berlaku (tidak bangkit diam-diam sesudah restart) dan user
        // diberi tahu terang.
        let candidate = Self.makeCode()
        guard KeychainStore.save(candidate, account: "remote-test-pairing-code"),
              KeychainStore.loadStatus(account: "remote-test-pairing-code").value == candidate
        else {
            statusLabel = "Ganti kode gagal: Keychain menolak menyimpan; kode lama tetap berlaku"
            log("Ganti kode gagal: save Keychain ditolak, kode lama dipertahankan")
            return
        }
        pairingCodeTemporarilyUnavailable = false
        pairingCode = candidate
        UserDefaults.standard.removeObject(forKey: "remote_test_code")
        log("Kode pairing diganti")
        if isEnabled { disconnect(reason: "Kode diganti"); connect() }
    }

    static func makeCode() -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<20).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    /// ID topik tak bisa dibalik ke kode pairing (SHA-256, 128 bit pertama).
    private var topicID: String {
        SHA256.hash(data: Data(pairingCode.utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }
    private var cmdTopic: String { "baysai/\(topicID)/cmd" }
    private var resultTopic: String { "baysai/\(topicID)/result" }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = x.count ^ y.count
        for i in 0..<max(x.count, y.count) {
            diff |= Int(i < x.count ? x[i] : 0) ^ Int(i < y.count ? y[i] : 0)
        }
        return diff == 0
    }

    // MARK: - Ronde 32: autentikasi + enkripsi broker publik
    // ronde32-remote-hmac-nonce-replay: kode pairing TIDAK pernah
    // dikirim; perintah wajib {nonce, ts, mac=HMAC-SHA256(kunci
    // turunan kode, kanonik nonce+timestamp+payload)}. Token
    // plaintext legacy ditolak. Replay nonce / ts basi ditolak.
    // ronde32-remote-answer-aesgcm: hasil (termasuk answer) hanya
    // keluar sebagai envelope AES-GCM kunci turunan kode.
    private func remoteDerivedKey(label: String) -> SymmetricKey {
        let digest = SHA256.hash(
            data: Data("bays-remote-v2:\(label):\(pairingCode)".utf8))
        return SymmetricKey(data: Data(digest))
    }

    private static func remoteCanonicalPayload(_ obj: [String: Any]) -> String? {
        var parts: [String] = ["bays-remote-v2"]
        for key in obj.keys.sorted() where key != "mac" && key != "token" {
            let value = obj[key]!
            if let str = value as? String {
                parts.append("\(key)=s:\(str)")
            } else if let num = value as? NSNumber {
                if CFGetTypeID(num) == CFBooleanGetTypeID() {
                    parts.append("\(key)=b:\(num.boolValue)")
                } else {
                    parts.append("\(key)=n:\(num.stringValue)")
                }
            } else if value is NSNull {
                parts.append("\(key)=null")
            } else {
                return nil // payload bersarang tidak didukung, fail-closed
            }
        }
        return parts.joined(separator: "\n")
    }

    private func verifyRemoteCommandMAC(_ obj: [String: Any]) -> Bool {
        guard pairingCode.count >= 16,
              obj["token"] == nil,
              let nonce = obj["nonce"] as? String,
              (16...128).contains(nonce.count),
              nonce.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
              let ts = (obj["ts"] as? NSNumber)?.doubleValue,
              abs(Date().timeIntervalSince1970 - ts) <= 120,
              let macHex = obj["mac"] as? String, macHex.count == 64,
              let canonical = Self.remoteCanonicalPayload(obj)
        else { return false }
        let expected = HMAC<SHA256>.authenticationCode(
            for: Data(canonical.utf8), using: remoteDerivedKey(label: "hmac"))
            .map { String(format: "%02x", $0) }.joined()
        guard Self.constantTimeEqual(macHex.lowercased(), expected) else {
            return false
        }
        let now = Date()
        seenRemoteNonces = seenRemoteNonces.filter {
            now.timeIntervalSince($0.value) <= 300
        }
        guard seenRemoteNonces[nonce] == nil,
              seenRemoteNonces.count < 512 else { return false }
        seenRemoteNonces[nonce] = now
        return true
    }

    private func encryptedResultEnvelope(_ obj: [String: Any]) -> Data? {
        guard pairingCode.count >= 16,
              let plain = try? JSONSerialization.data(withJSONObject: obj),
              let sealed = try? AES.GCM.seal(
                  plain, using: remoteDerivedKey(label: "aes")),
              let combined = sealed.combined else { return nil }
        let envelope: [String: Any] = [
            "id": obj["id"] as? String ?? "",
            "v": 2, "enc": "aesgcm",
            "ct": combined.base64EncodedString(),
        ]
        return try? JSONSerialization.data(withJSONObject: envelope)
    }

    // MARK: - Koneksi

    private func connect() {
        guard isEnabled, task == nil, !reconnectScheduled else { return }
        // Ronde 27: tanpa kode valid terbaca, pairing nonaktif sementara.
        guard refreshPairingCode() else {
            statusLabel = pairingUnavailableLabel
            return
        }
        generation += 1
        let gen = generation
        isSocketOpen = false
        // RONDE34_B2_REMOTE_BROKER_PUBLIC_GATE: broker hardcode
        // publik wajib me-resolve publik semua A/AAAA; rebinding
        // ke LAN/loopback ditahan + retry backoff tetap hidup.
        guard let brokerHost = brokerURL.host,
              LocalTools.hostResolvesPublicSync(brokerHost) else {
            scheduleReconnect(gen: gen)
            statusLabel = "BROKER_DNS_BLOCKED: broker me-resolve non-publik, coba lagi otomatis"
            return
        }
        statusLabel = "Menghubungkan ke broker…"
        var req = URLRequest(url: brokerURL)
        req.timeoutInterval = 30
        req.setValue("mqtt", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let delegate = RemoteSocketDelegate(
            onOpen: { [weak self] in
                Task { @MainActor in self?.socketDidOpen(gen: gen) }
            },
            onClose: { [weak self] code, reason in
                Task { @MainActor in
                    self?.socketDidFail(gen: gen, reason: "tutup kode \(code.rawValue) \(reason)")
                }
            },
            onComplete: { [weak self] error in
                guard let error else { return }
                Task { @MainActor in
                    self?.socketDidFail(gen: gen, reason: Self.describe(error))
                }
            }
        )
        socketDelegate = delegate
        let s = URLSession(configuration: .default, delegate: delegate, delegateQueue: .main)
        session = s
        let t = s.webSocketTask(with: req)
        task = t
        t.resume()
        // CONNECT MQTT hanya dikirim di socketDidOpen, setelah WebSocket benar-benar open.
    }

    private func socketDidOpen(gen: Int) {
        guard gen == generation, isEnabled, task != nil, !isSocketOpen else { return }
        isSocketOpen = true
        sendRaw(Self.connectPacket(clientID: "baysai-\(topicID.prefix(8))-\(Int.random(in: 1000...9999))"), gen: gen)
        receiveLoop(gen: gen)
        startPing(gen: gen)
    }

    private func socketDidFail(gen: Int, reason: String) {
        guard gen == generation, isEnabled else { return }
        log("Putus: \(reason)")
        scheduleReconnect(gen: gen)
    }

    private func disconnect(reason: String) {
        promptTask?.cancel(); promptTask = nil
        runningPromptID = nil; runningPromptStartedAt = nil
        generation += 1 // batalkan callback task lama
        pingTask?.cancel(); pingTask = nil
        reconnectTask?.cancel(); reconnectTask = nil
        reconnectScheduled = false
        if let t = task, isSocketOpen {
            t.send(.data(Data([0xE0, 0x00]))) { _ in }
            t.cancel(with: .normalClosure, reason: nil)
        } else {
            task?.cancel(with: .goingAway, reason: nil)
        }
        task = nil
        session?.invalidateAndCancel(); session = nil
        socketDelegate = nil
        isSocketOpen = false
        isConnected = false
        statusLabel = reason
    }

    private func scheduleReconnect(gen: Int) {
        guard isEnabled, gen == generation, !reconnectScheduled else { return }
        reconnectScheduled = true
        pingTask?.cancel(); pingTask = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel(); session = nil
        socketDelegate = nil
        isSocketOpen = false
        isConnected = false
        reconnectAttempt += 1
        let delay = min(60.0, pow(2.0, Double(min(reconnectAttempt, 6))))
        statusLabel = "Terputus, coba lagi \(Int(delay)) dtk…"
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.isEnabled else { return }
            self.reconnectScheduled = false
            self.connect()
        }
    }

    private func startPing(gen: Int) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self, !Task.isCancelled, self.isEnabled,
                      gen == self.generation, self.isSocketOpen else { return }
                self.sendRaw(Data([0xC0, 0x00]), gen: gen) // PINGREQ tiap 10 dtk
            }
        }
    }

    private func receiveLoop(gen: Int) {
        guard gen == generation, let current = task else { return }
        current.receive { [weak self] result in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                switch result {
                case .failure(let error):
                    if self.isEnabled {
                        self.log("Receive gagal: \(Self.describe(error))")
                        self.scheduleReconnect(gen: gen)
                    }
                case .success(let msg):
                    switch msg {
                    case .data(let d): self.ingest(d)
                    case .string(let str): self.ingest(Data(str.utf8))
                    @unknown default: break
                    }
                    if gen == self.generation, self.task != nil { self.receiveLoop(gen: gen) }
                }
            }
        }
    }

    private func sendRaw(_ data: Data, gen: Int? = nil) {
        let g = gen ?? generation
        guard g == generation, isSocketOpen, let current = task else { return }
        current.send(.data(data)) { [weak self] err in
            guard let err else { return }
            Task { @MainActor in
                guard let self, g == self.generation, self.isSocketOpen,
                      !self.reconnectScheduled, self.isEnabled else { return }
                self.log("Kirim gagal: \(Self.describe(err))")
                self.scheduleReconnect(gen: g)
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain) \(ns.code) \(ns.localizedDescription)"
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
        body.append(contentsOf: [0x04, 0x02, 0x00, 0x1E]) // v3.1.1, clean session, keepalive 30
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
        // Cap buffer: paket MQTT tak lengkap/raksasa tidak boleh menahan memori.
        if receiveBuffer.count > 1_048_576 {
            receiveBuffer.removeAll()
            log("Buffer MQTT melebihi 1MB, koneksi diputus")
            scheduleReconnect(gen: generation)
            return
        }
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
                statusLabel = "Terhubung, menunggu perintah penguji"
                sendRaw(subscribePacket(topic: cmdTopic))
                log("Terhubung ke broker")
            } else {
                log("Broker menolak koneksi kode \(body.count >= 2 ? Int(body[1]) : -1)")
                statusLabel = "Broker menolak koneksi"
                scheduleReconnect(gen: generation)
            }
        case 0x30: // PUBLISH masuk
            let qos = (firstByte >> 1) & 0x03
            guard body.count >= 2 else { return }
            let topicLen = Int(body[0]) << 8 | Int(body[1])
            guard body.count >= 2 + topicLen else { return }
            var offset = 2 + topicLen
            if qos > 0 { offset += 2 }
            guard body.count >= offset else { return }
            let topic = String(decoding: body.subdata(in: 2..<(2 + topicLen)), as: UTF8.self)
            guard topic == cmdTopic else {
                log("PUBLISH topik asing ditolak")
                return
            }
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
        if obj["answer"] != nil || (obj["durationMs"] != nil && obj["ok"] != nil) {
            lastResultObject = obj
            if let data = try? JSONSerialization.data(withJSONObject: obj) {
                UserDefaults.standard.set(data, forKey: "remote_test_last_result")
            }
        }
        // Ronde 32: plaintext hasil tidak pernah ke broker publik.
        guard let data = encryptedResultEnvelope(obj) else {
            log("Hasil ditahan: enkripsi AES-GCM gagal")
            return
        }
        sendRaw(Self.publishPacket(topic: resultTopic, payload: data))
    }

    private func handleCommand(_ payload: Data) {
        guard let obj = try? CappedJSON.parseObject(with: payload) as? [String: Any] else {
            log("Perintah bukan JSON, ditolak"); return
        }
        let id = obj["id"] as? String ?? UUID().uuidString
        let type = obj["type"] as? String ?? ""
        // Ronde 32: HMAC+nonce+timestamp, tanpa token plaintext.
        guard verifyRemoteCommandMAC(obj) else {
            log("MAC/nonce/timestamp tidak valid, perintah \(type) ditolak")
            publishResult(["id": id, "ok": false,
                           "error": "autentikasi perintah tidak valid (wajib HMAC v2)"])
            return
        }
        log("Perintah masuk: \(type)")
        switch type {
        case "ping":
            var pong: [String: Any] = ["id": id, "ok": true, "type": "pong",
                           "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
                           "model": store?.activeModelPillTitle ?? "?",
                           "generating": store?.isGenerating ?? false]
            if let store {
                for (k, v) in store.modelIdentityObject() { pong[k] = v }
            }
            publishResult(pong)
        case "state":
            publishResult(stateObject(id: id))
        case "stop":
            store?.stopGeneration()
            promptTask?.cancel(); promptTask = nil
            runningPromptID = nil; runningPromptStartedAt = nil
            publishResult(["id": id, "ok": true, "type": "stopped"])
        case "last_result":
            if var last = lastResultObject {
                last["type"] = "last_result"
                last["requestId"] = id
                publishResult(last)
            } else {
                publishResult(["id": id, "ok": false, "type": "last_result", "error": "belum ada hasil prompt remote"])
            }
        case "smoke":
            promptTask?.cancel()
            promptTask = Task { [weak self] in
                let started = Date()
                let checks = await SmokeHarness.run()
                let passed = checks.filter(\.ok).count
                self?.publishResult([
                    "id": id, "ok": passed == checks.count, "type": "smoke",
                    "answer": checks.map { "\($0.ok ? "PASS" : "FAIL") \($0.name) (\($0.durationMs)ms): \($0.detail)" }.joined(separator: "\n"),
                    "toolCount": checks.count,
                    "durationMs": Int(Date().timeIntervalSince(started) * 1000),
                    "error": passed == checks.count ? "" : "\(checks.count - passed) smoke check gagal",
                ])
            }
        case "prompt":
            let text = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let newChat = obj["newChat"] as? Bool ?? false
            guard !text.isEmpty else {
                publishResult(["id": id, "ok": false, "error": "text kosong"]); return
            }
            guard text.count <= 20_000 else {
                publishResult(["id": id, "ok": false, "error": "text melebihi 20000 karakter"]); return
            }
            promptTask?.cancel()
            promptTask = Task { [weak self] in await self?.runPrompt(id: id, text: text, newChat: newChat) }
        default:
            publishResult(["id": id, "ok": false, "error": "type tidak dikenal: \(type)"])
        }
    }

    private func stateObject(id: String) -> [String: Any] {
        guard let store else { return ["id": id, "ok": false, "error": "store belum siap"] }
        var obj: [String: Any] = ["id": id, "ok": true, "type": "state",
                "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
                "model": store.activeModelPillTitle,
                "generating": store.isGenerating,
                "tab": store.selectedTab.rawValue,
                "chatCount": store.chats.count,
                "queued": store.queuedSteeringMessages.count,
                "errorBanner": store.errorBanner ?? ""]
        // Pemisahan tegas: mode, model gratis terakhir dipakai router,
        // profil custom tersimpan (bukan aktif bila mode free).
        for (k, v) in store.modelIdentityObject() { obj[k] = v }
        return obj
    }

    private func runPrompt(id: String, text: String, newChat: Bool) async {
        guard let store else {
            publishResult(["id": id, "ok": false, "error": "store belum siap"]); return
        }
        if runningPromptID != nil {
            let stale = !store.isGenerating &&
                (runningPromptStartedAt.map { Date().timeIntervalSince($0) > 15 } ?? true)
            if stale {
                log("Lock prompt basi dibersihkan")
                runningPromptID = nil; runningPromptStartedAt = nil
            } else {
                publishResult(["id": id, "ok": false, "error": "prompt remote lain masih jalan"]); return
            }
        }
        runningPromptID = id
        runningPromptStartedAt = Date()
        defer {
            if runningPromptID == id { runningPromptID = nil; runningPromptStartedAt = nil }
        }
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
        var answer = messages.last(where: { $0.role == .assistant })?.content ?? ""
        let toolCount = messages.suffix(12).reduce(0) { $0 + $1.toolCalls.count }
        let timedOut = store.isGenerating && waited >= 600
        if timedOut { store.stopGeneration() }
        // Jawaban kosong dilarang dilaporkan tanpa sebab: sintesis dari hasil
        // tool terakhir bila ada, selain itu sertakan error model asli.
        if answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let toolFacts = messages
                .filter { $0.role == .tool && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .suffix(6)
                .map { "- \(String($0.content.prefix(300)))" }
            if !toolFacts.isEmpty {
                answer = "Hasil dari langkah tool yang sudah dijalankan:\n" + toolFacts.joined(separator: "\n")
            }
        }
        let ok = !timedOut && !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let modelError = store.lastModelErrorDescription ?? store.errorBanner ?? ""
        log("Prompt selesai ok=\(ok) tool=\(toolCount)")
        publishResult(["id": id, "ok": ok,
                       "answer": String(answer.prefix(6000)),
                       "toolCount": toolCount,
                       "durationMs": Int(Date().timeIntervalSince(start) * 1000),
                       "error": ok ? "" : (timedOut
                           ? "timeout 600 dtk, generasi dihentikan"
                           : (modelError.isEmpty
                               ? "jawaban kosong tanpa error model tercatat (tool=\(toolCount))"
                               : modelError))])
    }
}


/// Delegate WebSocket: memberi tahu saat socket benar-benar open / tertutup / selesai error.
final class RemoteSocketDelegate: NSObject, URLSessionWebSocketDelegate {
    private let onOpen: () -> Void
    private let onClose: (URLSessionWebSocketTask.CloseCode, String) -> Void
    private let onComplete: (Error?) -> Void

    init(onOpen: @escaping () -> Void,
         onClose: @escaping (URLSessionWebSocketTask.CloseCode, String) -> Void,
         onComplete: @escaping (Error?) -> Void) {
        self.onOpen = onOpen
        self.onClose = onClose
        self.onComplete = onComplete
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        onOpen()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        onClose(closeCode, reason.flatMap { String(data: $0, encoding: .utf8) } ?? "")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        onComplete(error)
    }
}

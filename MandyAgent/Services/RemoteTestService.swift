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
    // RONDE130_REMOTE_RESTORE_GATE: Remote Test adalah permukaan
    // eksternal (MQTT broker publik) sejajar MCP ronde129, tetapi
    // sebelumnya tanpa fence restore sama sekali: ping/state
    // membocorkan state setengah-swap, prompt membuat chat baru
    // sebelum gate send ronde125, smoke menjalankan JS, prompt
    // in-flight menerbitkan jawaban dunia pra-restore sesudah
    // swap, dan last_result (memori + UserDefaults, di luar tree
    // yang di-swap) menyeberang restore utuh.
    private var restoreEpoch130 = 0
    static var restoreBlocked130: Bool {
        PersistenceStore.isRestoreFenced
            || PersistenceStore.bundleJournalPending
    }
    /// RONDE130: batalkan prompt/smoke in-flight dan buang hasil
    /// + log pra-restore. seenRemoteNonces SENGAJA dipertahankan
    /// (anti-replay tidak boleh reset oleh restore). Kode pairing
    /// tidak diekspor/dipulihkan vault (KeychainStore
    /// restoreFixedAccounts), jadi tidak ada config yang perlu
    /// diterapkan ulang; yang dibekukan hanya permukaan perintah.
    func purgeForRestore130() {
        let runningID130 = runningPromptID
        restoreEpoch130 &+= 1
        promptTask?.cancel(); promptTask = nil
        runningPromptID = nil; runningPromptStartedAt = nil
        lastResultObject = nil
        UserDefaults.standard.removeObject(
            forKey: "remote_test_last_result")
        commandLog.removeAll()
        if let runningID130 {
            publishResult(["id": runningID130,
                           "requestId": runningID130, "ok": false,
                           "type": "prompt",
                           "error": "RESTORE_IN_PROGRESS_RONDE130: restore berjalan; prompt remote dibatalkan, kirim ulang sesudah restore selesai."],
                          recordLast: false)
        }
        log("Restore: prompt remote dibatalkan, last_result dibuang (RONDE130_REMOTE_RESTORE_GATE)")
    }
    // RONDE61_REMOTE_INGRESS: throttle log MAC gagal.
    private var lastMACFailLog61: Date?
    // RONDE86_REMOTE_MQTT_INGEST_BOUND: throttle log payload
    // non-JSON (lihat handleCommand).
    private var lastNonJSONLog86: Date?
    // RONDE87_REMOTE_PUBLISH_RATE_BOUND: token bucket PUBLISH
    // masuk antar-frame + throttle log drop/topik asing
    // (lihat handlePacket).
    private var publishTokens87: Double = 60
    private var publishBucketLast87: Double =
        ProcessInfo.processInfo.systemUptime
    private var lastPublishDropLog87: Date?
    private var lastForeignTopicLog87: Date?
    // Ronde 32: nonce perintah yang sudah diterima (anti-replay).
    private var seenRemoteNonces: [String: Date] = [:]
    private var isSocketOpen = false
    private var reconnectScheduled = false
    private var socketDelegate: RemoteSocketDelegate?

    // RONDE162_BROKER_WSS443: proxy egress VM penguji hanya
    // meloloskan port 443; HiveMQ 8884 timeout dari VM walau
    // iPhone terhubung. Primer shiftr.io public WSS 443
    // (kredensial publik terdokumentasi public/public, payload
    // maks 64KB cukup untuk envelope hasil <=6000 char),
    // fallback iotbhai WSS 443 anonim, terakhir HiveMQ 8884.
    // Keamanan tidak bergantung broker: topik SHA-256 kode,
    // perintah HMAC+nonce+ts, hasil AES-256-GCM (ronde32).
    // Kegagalan koneksi memajukan endpoint berikutnya
    // (scheduleReconnect), CONNACK sukses mereset backoff.
    private struct BrokerEndpoint162 {
        let url: URL
        let username: String?
        let password: String?
        let label: String
    }
    private static let brokerEndpoints162: [BrokerEndpoint162] = [
        BrokerEndpoint162(
            url: URL(string: "wss://public.cloud.shiftr.io:443/")!,
            username: "public", password: "public",
            label: "shiftr 443"),
        BrokerEndpoint162(
            url: URL(string: "wss://mqtt.iotbhai.io:443/mqtt")!,
            username: nil, password: nil,
            label: "iotbhai 443"),
        BrokerEndpoint162(
            url: URL(string: "wss://broker.hivemq.com:8884/mqtt")!,
            username: nil, password: nil,
            label: "HiveMQ 8884"),
    ]
    private var brokerIndex162 = 0
    private var brokerEndpoint162: BrokerEndpoint162 {
        Self.brokerEndpoints162[brokerIndex162 % Self.brokerEndpoints162.count]
    }
    private var brokerURL: URL { brokerEndpoint162.url }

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
        // RONDE130_REMOTE_RESTORE_GATE: attach di tengah fence/
        // jurnal recovery = last_result termuat dari UserDefaults
        // adalah milik dunia pra-restore; buang sebelum melayani.
        if Self.restoreBlocked130 { purgeForRestore130() }
        let usable = refreshPairingCode()
        if isEnabled && usable { connect(); store.background.acquire(reason: "Remote Test") }
        else if isEnabled { statusLabel = pairingUnavailableLabel }
    }

    func setEnabled(_ on: Bool) {
        // RONDE130_REMOTE_RESTORE_GATE: menyalakan permukaan
        // eksternal di tengah restore ditolak terang; mematikan
        // selalu boleh (aksi keselamatan user).
        if on, Self.restoreBlocked130 {
            statusLabel = "RESTORE_IN_PROGRESS_RONDE130: restore berjalan; Remote Test tidak dinyalakan, coba lagi sesudah restore selesai"
            log("Nyalakan Remote Test ditolak: restore berjalan (RONDE130)")
            return
        }
        isEnabled = on
        UserDefaults.standard.set(on, forKey: "remote_test_enabled")
        if on {
            reconnectAttempt = 0
            brokerIndex162 = 0
            if refreshPairingCode() { connect(); store?.background.acquire(reason: "Remote Test") }
            else { statusLabel = pairingUnavailableLabel }
        }
        else { disconnect(reason: "Mati"); store?.background.release(reason: "Remote Test") }
    }

    func regenerateCode() {
        // RONDE130_REMOTE_RESTORE_GATE: rotasi kode = permukaan
        // eksternal baru (topik/MAC/kunci AES berganti) di tengah
        // restore; bekukan sampai restore selesai.
        if Self.restoreBlocked130 {
            statusLabel = "RESTORE_IN_PROGRESS_RONDE130: restore berjalan; kode pairing tidak diganti, coba lagi sesudah restore selesai"
            log("Ganti kode ditolak: restore berjalan (RONDE130)")
            return
        }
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
              let plain = try? SafeJSON103.data(withJSONObject: obj),
              let sealed = try? AES.GCM.seal(
                  plain, using: remoteDerivedKey(label: "aes")),
              let combined = sealed.combined else { return nil }
        let envelope: [String: Any] = [
            "id": obj["id"] as? String ?? "",
            "v": 2, "enc": "aesgcm",
            "ct": combined.base64EncodedString(),
        ]
        return try? SafeJSON103.data(withJSONObject: envelope)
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
        // RONDE57_REMOTE_DNS_ASYNC: resolusi async timeout 5 dtk
        // (RONDE56), MainActor tidak lagi diblokir getaddrinfo
        // sinkron tanpa batas tiap reconnect. Generation guard:
        // disable/ganti kode/connect ulang selama await membatalkan
        // pembukaan socket generasi lama.
        guard let brokerHost = brokerURL.host else {
            scheduleReconnect(gen: gen)
            statusLabel = "BROKER_DNS_BLOCKED: broker me-resolve non-publik, coba lagi otomatis"
            return
        }
        statusLabel = "Menghubungkan ke broker (\(brokerEndpoint162.label))…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await LocalTools.assertHostResolvesPublic(brokerHost)
            } catch {
                guard gen == self.generation, self.isEnabled else { return }
                self.scheduleReconnect(gen: gen)
                self.statusLabel = "BROKER_DNS_BLOCKED: broker me-resolve non-publik, coba lagi otomatis"
                return
            }
            guard gen == self.generation, self.isEnabled,
                  self.task == nil, !self.reconnectScheduled else { return }
            self.openSocket57(gen: gen)
        }
    }

    /// RONDE57_REMOTE_DNS_ASYNC: socket hanya dibuka sesudah gate
    /// DNS async lulus dan generasi masih berlaku.
    private func openSocket57(gen: Int) {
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
        // RONDE88_REMOTE_WS_FRAME_BOUND: bound frame MQTT dibuat
        // eksplisit, tidak lagi bergantung bawaan URLSession
        // 1 MiB yang bisa berubah. Ditantang menurunkan ke
        // 512 KiB (maks declared remaining satu paket, ronde86):
        // broker boleh menggabung beberapa paket MQTT dalam satu
        // frame WebSocket (mis. CONNACK+SUBACK+PUBLISH), jadi cap
        // per-paket di transport bisa membunuh frame gabungan sah
        // dan memicu loop reconnect. Direvisi 1 MiB + slack
        // 64 KiB selaras cap receiveBuffer ingest 1.048.576:
        // frame gabungan sah s.d. 1 MiB tidak berubah, frame
        // sedikit di atasnya mencapai jalur log+reconnect ingest
        // (bukan receive() throw buram), frame jauh lebih besar
        // tetap gagal di transport dengan buffer terikat
        // ~1,125 MiB. Wajib diset sebelum resume.
        t.maximumMessageSize = 1_048_576 + 65_536
        task = t
        t.resume()
        // CONNECT MQTT hanya dikirim di socketDidOpen, setelah WebSocket benar-benar open.
    }

    private func socketDidOpen(gen: Int) {
        guard gen == generation, isEnabled, task != nil, !isSocketOpen else { return }
        isSocketOpen = true
        sendRaw(Self.connectPacket(clientID: "baysai-\(topicID.prefix(8))-\(Int.random(in: 1000...9999))", username: brokerEndpoint162.username, password: brokerEndpoint162.password), gen: gen)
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
        // RONDE162: kegagalan memajukan endpoint berikutnya
        // (shiftr443 -> iotbhai443 -> HiveMQ8884 -> ulang).
        brokerIndex162 = (brokerIndex162 + 1) % Self.brokerEndpoints162.count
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

    private static func connectPacket(clientID: String,
                                      username: String? = nil,
                                      password: String? = nil) -> Data {
        var body = utf8Field("MQTT")
        // v3.1.1, clean session, keepalive 30; flag username+
        // password (0xC2) hanya bila endpoint memerlukannya
        // (shiftr public/public ronde162), anonim tetap 0x02.
        let flags: UInt8 = (username != nil && password != nil) ? 0xC2 : 0x02
        body.append(contentsOf: [0x04, flags, 0x00, 0x1E])
        body.append(utf8Field(clientID))
        if flags == 0xC2, let username, let password {
            body.append(utf8Field(username))
            body.append(utf8Field(password))
        }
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
        // RONDE86_REMOTE_MQTT_INGEST_BOUND: dulu (a) remaining-length
        // 4 byte semua continuation (malformed, maks MQTT 4 byte)
        // membuat parser menunggu selamanya sampai buffer 1 MiB
        // penuh; (b) declared remaining sampai ~268 MB juga
        // ditunggu sampai cap buffer; (c) removeSubrange(0..<total)
        // per paket = O(n^2) untuk frame berisi banyak paket kecil,
        // semua di MainActor; (d) jumlah paket per frame tak ber-cap
        // (flood PUBLISH kecil = parse+log per paket tanpa batas).
        // TopicID bocor ke subscriber wildcard baysai/# lewat topik
        // result, jadi flood ke cmd tidak butuh kode pairing (MAC
        // melindungi perintah, bukan CPU/log). Kini: malformed atau
        // declared remaining >512 KiB putus dini sebelum body
        // ditampung (perintah sah maks teks 20.000 karakter; 512 KiB
        // >2x worst-case escape JSON-nya, CONNACK/SUBACK/PINGRESP
        // jauh lebih kecil), parse memakai kursor offset atas salinan
        // [UInt8] (indeks pasti 0-based, sisa buffer ditulis sekali),
        // maks 1.024 paket per ingest (klien QoS0 1 subscription
        // tidak pernah sah menerima lebih dalam satu frame), dan
        // sesudah handlePacket menjadwalkan reconnect sisa buffer
        // basi dibuang, tidak diproses.
        let buf86 = [UInt8](receiveBuffer)
        var offset86 = 0
        var packets86 = 0
        while true {
            guard buf86.count - offset86 >= 2 else { break }
            var idx = offset86 + 1; var multiplier = 1
            var remaining = 0; var complete = false
            var malformed86 = false
            while idx < buf86.count && idx <= offset86 + 4 {
                let b = buf86[idx]
                remaining += Int(b & 0x7F) * multiplier
                multiplier *= 128
                idx += 1
                if b & 0x80 == 0 { complete = true; break }
                if idx == offset86 + 5 { malformed86 = true }
            }
            if malformed86 || (complete && remaining > 524_288) {
                receiveBuffer.removeAll()
                log("Paket MQTT malformed/raksasa, koneksi diputus")
                scheduleReconnect(gen: generation)
                return
            }
            guard complete else { break }
            let total = (idx - offset86) + remaining
            guard buf86.count - offset86 >= total else { break }
            packets86 += 1
            if packets86 > 1_024 {
                receiveBuffer.removeAll()
                log("Flood paket MQTT per frame, koneksi diputus")
                scheduleReconnect(gen: generation)
                return
            }
            let first = buf86[offset86]
            let body = Data(buf86[idx..<(offset86 + total)])
            offset86 += total
            handlePacket(firstByte: first, body: body)
            if reconnectScheduled {
                receiveBuffer.removeAll()
                return
            }
        }
        receiveBuffer = Data(buf86[offset86...])
    }

    private func handlePacket(firstByte: UInt8, body: Data) {
        switch firstByte & 0xF0 {
        case 0x20: // CONNACK
            if body.count >= 2, body[1] == 0 {
                // RONDE87_REMOTE_PUBLISH_RATE_BOUND: CONNACK
                // duplikat dari broker jahat/rusak dulu memicu
                // subscribe ulang + log per paket tanpa batas;
                // kini diabaikan selama sudah terhubung. Reconnect
                // sah selalu melewati scheduleReconnect/disconnect
                // yang mengosongkan isConnected lebih dulu.
                guard !isConnected else { return }
                isConnected = true
                reconnectAttempt = 0
                statusLabel = "Terhubung (\(brokerEndpoint162.label)), menunggu perintah penguji"
                sendRaw(subscribePacket(topic: cmdTopic))
                log("Terhubung ke broker \(brokerEndpoint162.label)")
            } else {
                log("Broker menolak koneksi kode \(body.count >= 2 ? Int(body[1]) : -1)")
                statusLabel = "Broker menolak koneksi"
                scheduleReconnect(gen: generation)
            }
        case 0x30: // PUBLISH masuk
            // RONDE87_REMOTE_PUBLISH_RATE_BOUND: ronde86 membatasi
            // per frame, tetapi flood antar-frame kecil tetap
            // memicu parse topik + JSON (payload s.d. 512 KiB) +
            // verifikasi MAC per paket tanpa batas rate di
            // MainActor; topicID bocor lewat topik result ke
            // subscriber wildcard, jadi flood tidak butuh kode
            // pairing. Token bucket: kapasitas 60, isi ulang
            // 10/dtk memakai jam monoton systemUptime (lompatan
            // jam dinding tidak berpengaruh), biaya
            // 1 + body/64KiB agar paket raksasa lebih mahal
            // daripada ping kecil (body maks 512 KiB = biaya 9,
            // selalu terjangkau bucket penuh). Kelebihan dibuang
            // diam-diam dengan log maks 1/5 dtk, BUKAN putus
            // koneksi: putus + backoff justru memberi penyerang
            // kendali memutus penguji sah berulang sampai delay
            // reconnect 60 dtk. Perintah sah manusia maupun
            // automasi ping/state 1/dtk jauh di bawah batas.
            // CONNACK/SUBACK/PINGRESP tidak kena bucket agar
            // reconnect sah tidak tertahan bucket terkuras flood.
            // Bucket tidak di-reset saat reconnect agar flood
            // tidak bisa mengisi ulang lewat siklus putus-sambung.
            let now87 = ProcessInfo.processInfo.systemUptime
            let elapsed87 = max(0, now87 - publishBucketLast87)
            publishBucketLast87 = now87
            publishTokens87 = min(60, publishTokens87 + elapsed87 * 10)
            let cost87 = 1.0 + Double(body.count) / 65_536.0
            guard publishTokens87 >= cost87 else {
                let dropNow87 = Date()
                if lastPublishDropLog87.map({ dropNow87.timeIntervalSince($0) >= 5 }) ?? true {
                    lastPublishDropLog87 = dropNow87
                    log("Flood PUBLISH MQTT dibuang (rate bound)")
                }
                return
            }
            publishTokens87 -= cost87
            let qos = (firstByte >> 1) & 0x03
            guard body.count >= 2 else { return }
            let topicLen = Int(body[0]) << 8 | Int(body[1])
            guard body.count >= 2 + topicLen else { return }
            var offset = 2 + topicLen
            if qos > 0 { offset += 2 }
            guard body.count >= offset else { return }
            let topic = String(decoding: body.subdata(in: 2..<(2 + topicLen)), as: UTF8.self)
            guard topic == cmdTopic else {
                // RONDE87_REMOTE_PUBLISH_RATE_BOUND: log topik
                // asing dulu per paket tanpa throttle (churn log
                // MainActor + eviksi 30 entri); kini maks 1/5 dtk,
                // penolakan tetap per paket.
                let foreignNow87 = Date()
                if lastForeignTopicLog87.map({ foreignNow87.timeIntervalSince($0) >= 5 }) ?? true {
                    lastForeignTopicLog87 = foreignNow87
                    log("PUBLISH topik asing ditolak")
                }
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
        // RONDE61_REMOTE_INGRESS: entri log ber-cap byte/char.
        commandLog.insert(String("\(f.string(from: Date())) \(s)".prefix(512)), at: 0)
        if commandLog.count > 30 { commandLog.removeLast(commandLog.count - 30) }
    }

    // RONDE110_BROWSER_DETERMINISTIC: recordLast eksplisit.
    // Sebelumnya balasan query last_result ikut tersimpan
    // ulang dengan requestId = id query, sehingga hasil
    // prompt asli tertimpa dan tidak pernah cocok requestId.
    private func publishResult(_ obj: [String: Any],
                               recordLast: Bool = true,
                               epoch130: Int? = nil) {
        // RONDE130_REMOTE_RESTORE_GATE: hasil yang menyeberang
        // fence/purge tidak pernah keluar apa adanya (jawaban
        // dunia pra-restore ke penguji eksternal + last_result
        // UserDefaults menyeberang swap). Penguji menerima error
        // terang terenkripsi berisi id saja, tanpa state/jawaban,
        // dan tidak dicatat sebagai last_result.
        if Self.restoreBlocked130
            || (epoch130 != nil && epoch130 != restoreEpoch130) {
            let err130: [String: Any] = [
                "id": obj["id"] as? String ?? "",
                "requestId": obj["requestId"] as? String
                    ?? (obj["id"] as? String ?? ""),
                "ok": false,
                "type": obj["type"] as? String ?? "result",
                "error": "RESTORE_IN_PROGRESS_RONDE130: restore berjalan; hasil ditahan, kirim ulang sesudah restore selesai.",
            ]
            if let data = encryptedResultEnvelope(err130) {
                sendRaw(Self.publishPacket(topic: resultTopic,
                                           payload: data))
            }
            return
        }
        if recordLast,
           obj["answer"] != nil || (obj["durationMs"] != nil && obj["ok"] != nil) {
            lastResultObject = obj
            if let data = try? SafeJSON103.data(withJSONObject: obj) {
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
            // RONDE86_REMOTE_MQTT_INGEST_BOUND: log non-JSON dulu
            // per paket tanpa throttle (flood payload sampah ke
            // topik cmd = churn log MainActor + eviksi 30 entri);
            // kini maks 1 log/5 dtk, penolakan tetap per paket.
            let now86 = Date()
            if lastNonJSONLog86.map({ now86.timeIntervalSince($0) >= 5 }) ?? true {
                lastNonJSONLog86 = now86
                log("Perintah bukan JSON, ditolak")
            }
            return
        }
        let id = obj["id"] as? String ?? UUID().uuidString
        let type = obj["type"] as? String ?? ""
        // RONDE61_REMOTE_INGRESS: id/type tak ber-cap dari broker
        // publik = drop diam-diam sebelum MAC/log/balasan apa pun.
        guard id.utf8.count <= 128, type.utf8.count <= 32 else { return }
        // Ronde 32: HMAC+nonce+timestamp, tanpa token plaintext.
        guard verifyRemoteCommandMAC(obj) else {
            // RONDE61_REMOTE_INGRESS: MAC gagal TIDAK dibalas
            // (anti amplifikasi egress id raksasa), log di-throttle.
            let now61 = Date()
            if lastMACFailLog61.map({ now61.timeIntervalSince($0) >= 5 }) ?? true {
                lastMACFailLog61 = now61
                log("MAC/nonce/timestamp tidak valid, perintah \(type) ditolak")
            }
            return
        }
        log("Perintah masuk: \(type)")
        // RONDE130_REMOTE_RESTORE_GATE: semua perintah (termasuk
        // ping/state/stop/last_result) ditahan selama restore.
        // Gate SESUDAH MAC agar flood tanpa kode tetap tidak
        // dibalas (anti amplifikasi ronde61); penguji sah menerima
        // error terang terenkripsi, nonce-nya terkonsumsi sehingga
        // wajib kirim perintah baru sesudah restore.
        if Self.restoreBlocked130 {
            publishResult(["id": id, "ok": false, "type": type,
                           "error": "RESTORE_IN_PROGRESS_RONDE130: restore berjalan; perintah ditahan, kirim ulang sesudah restore selesai."],
                          recordLast: false)
            return
        }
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
                // RONDE110: requestId = id prompt yang
                // menghasilkan hasil ini, BUKAN id query;
                // balasan query tidak disimpan ulang.
                let originalID = (last["requestId"] as? String)
                    ?? (last["id"] as? String) ?? ""
                last["type"] = "last_result"
                last["requestId"] = originalID
                last["id"] = id
                publishResult(last, recordLast: false)
            } else {
                publishResult(["id": id, "ok": false, "type": "last_result", "error": "belum ada hasil prompt remote"], recordLast: false)
            }
        case "smoke":
            promptTask?.cancel()
            // RONDE130_REMOTE_RESTORE_GATE: smoke in-flight yang
            // menyeberang purge hasilnya ditahan publishResult.
            let epoch130 = restoreEpoch130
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
                ], epoch130: epoch130)
            }
        case "prompt":
            let text = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let newChat = obj["newChat"] as? Bool ?? false
            guard !text.isEmpty else {
                publishResult(["id": id, "requestId": id, "ok": false, "answer": "", "toolCount": 0, "durationMs": 0, "error": "text kosong"]); return
            }
            guard text.count <= 20_000 else {
                publishResult(["id": id, "requestId": id, "ok": false, "answer": "", "toolCount": 0, "durationMs": 0, "error": "text melebihi 20000 karakter"]); return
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
                "traceCount": store.lastTraceCount167,
                "queued": store.queuedSteeringMessages.count,
                "errorBanner": store.errorBanner ?? "",
                // RONDE103_SAFE_OPEN: ekor log buka browser
                // untuk bukti device via Remote tanpa Files.
                "browserOpenLog": BrowserOpenBreadcrumb103.tail(),
                "browserSheet": store.showBrowserSheet]
        // Pemisahan tegas: mode, model gratis terakhir dipakai router,
        // profil custom tersimpan (bukan aktif bila mode free).
        for (k, v) in store.modelIdentityObject() { obj[k] = v }
        return obj
    }

    private func runPrompt(id: String, text: String, newChat: Bool) async {
        guard let store else {
            publishResult(["id": id, "requestId": id, "ok": false, "answer": "", "toolCount": 0, "durationMs": 0, "error": "store belum siap"]); return
        }
        if runningPromptID != nil {
            let stale = !store.isGenerating &&
                (runningPromptStartedAt.map { Date().timeIntervalSince($0) > 15 } ?? true)
            if stale {
                log("Lock prompt basi dibersihkan")
                runningPromptID = nil; runningPromptStartedAt = nil
            } else {
                publishResult(["id": id, "requestId": id, "ok": false, "answer": "", "toolCount": 0, "durationMs": 0, "error": "prompt remote lain masih jalan"]); return
            }
        }
        runningPromptID = id
        runningPromptStartedAt = Date()
        // RONDE130_REMOTE_RESTORE_GATE: epoch run ini; purge
        // restore menaikkan epoch + membatalkan task, dan
        // publishTerminal di bawah tidak boleh menerbitkan
        // jawaban pra-restore sesudah swap.
        let epoch130 = restoreEpoch130
        defer {
            if runningPromptID == id { runningPromptID = nil; runningPromptStartedAt = nil }
        }
        let start = Date()
        // RONDE110: helper hasil terminal satu pintu; semua
        // jalur keluar runPrompt (selesai/gagal/timeout/batal)
        // menulis last_result dengan requestId = id prompt.
        func publishTerminal110(ok: Bool, answer: String,
                                toolCount: Int, error: String) {
            // RONDE167: trace eksekusi tersanitasi run ini
            // (komponen/status/tool/durasi, tanpa isi prompt).
            publishResult(["id": id, "requestId": id, "ok": ok,
                           "answer": String(answer.prefix(6000)),
                           "toolCount": toolCount,
                           "traceSummary": store.lastTraceSummary167,
                           "traceCount": store.lastTraceCount167,
                           "durationMs": Int(Date().timeIntervalSince(start) * 1000),
                           "error": error], epoch130: epoch130)
        }
        if newChat { store.newChat() }
        store.selectedTab = .chat
        let baselineChatID = store.selectedChatID
        let baselineCount = store.activeChat.messages.count
        // RONDE117_ASTRA_CHAT_BINDING: ikat hasil ke chat run
        // ini + ID pesan baseline; jawaban lama/chat lain
        // tidak boleh terbaca sebagai hasil prompt ini.
        let baselineIDs117 = Set(store.activeChat.messages.map(\.id))
        store.send(text: text, attachments: [], bypassSecretWarning: true)
        let runChatID117 = store.generatingChatID ?? store.selectedChatID
            ?? baselineChatID
        // Tunggu mulai (chat baru terbuat / generating) maks 8 dtk
        var waited = 0.0
        while !store.isGenerating && waited < 8 {
            if Task.isCancelled {
                publishTerminal110(ok: false, answer: "", toolCount: 0,
                                   error: "prompt remote dibatalkan sebelum generasi mulai")
                return
            }
            if let err = store.errorBanner, store.selectedChatID == baselineChatID,
               store.activeChat.messages.count == baselineCount {
                publishTerminal110(ok: false, answer: "", toolCount: 0,
                                   error: err)
                return
            }
            try? await Task.sleep(nanoseconds: 200_000_000); waited += 0.2
        }
        // Tunggu selesai maks 600 dtk
        waited = 0
        while store.isGenerating && waited < 600 {
            // RONDE110: cancel task remote (prompt baru/smoke/
            // stop) tidak lagi ditelan try? sleep sampai hasil
            // hilang; tulis hasil batal lalu keluar.
            if Task.isCancelled {
                publishTerminal110(ok: false, answer: "", toolCount: 0,
                                   error: "prompt remote dibatalkan saat generasi berjalan")
                return
            }
            try? await Task.sleep(nanoseconds: 500_000_000); waited += 0.5
        }
        let chatID = runChatID117
        let allMessages117 = chatID.flatMap { store.chat(for: $0)?.messages } ?? []
        let messages = allMessages117.filter {
            !baselineIDs117.contains($0.id) }
        let lastAssistant117 = messages.last(where: { $0.role == .assistant })
        var answer = lastAssistant117?.content ?? ""
        // RONDE106: toolCount menghitung tool agent utama +
        // tool subagent (toolCount/toolsUsed di JSON hasil
        // subagent_run). Sebelumnya tool subagent tidak
        // tercatat di pesan chat sehingga terbaca 0 padahal
        // browser_snapshot benar-benar jalan di device.
        var toolCount = messages.suffix(12).reduce(0) { $0 + $1.toolCalls.count }
        for msg in messages.suffix(12) where msg.role == .tool {
            guard let data = msg.content.data(using: .utf8),
                  let obj = (try? CappedJSON.parseObject(with: data)) as? [String: Any]
            else { continue }
            if let sub = obj["toolCount"] as? Int {
                toolCount += sub
            } else if let used = obj["toolsUsed"] as? [String] {
                toolCount += used.count
            }
        }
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
        // RONDE117_ASTRA_FAILURE_NOT_SUCCESS: isError/
        // isCancelled/errorBanner = ok:false walau teks
        // jawaban tidak kosong (bukti HN tainted ok:true).
        let failed117 = lastAssistant117?.isError == true
            || lastAssistant117?.isCancelled == true
            || store.errorBanner != nil
        let ok = !timedOut && !failed117
            && !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let modelError = store.lastModelErrorDescription ?? store.errorBanner
            ?? (failed117 ? answer : "")
        log("Prompt selesai ok=\(ok) tool=\(toolCount)")
        publishTerminal110(
            ok: ok, answer: answer, toolCount: toolCount,
            error: ok ? "" : (timedOut
                ? "timeout 600 dtk, generasi dihentikan"
                : (failed117 && !modelError.isEmpty
                    ? modelError
                    : (modelError.isEmpty
                    ? "jawaban kosong tanpa error model tercatat (tool=\(toolCount))"
                    : modelError))))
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

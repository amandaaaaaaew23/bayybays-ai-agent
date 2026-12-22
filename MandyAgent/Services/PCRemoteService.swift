import Foundation
import Observation

struct PCExecResponse {
    var exitCode: Int
    var stdout: String
    var stderr: String
    var truncated: Bool
}

struct PCScreenshotResponse {
    var ok: Bool
    var status: String
    var imageBase64: String?
    var errorMessage: String?
}

/// Klien REST & WebSocket PTY ke PC Ubuntu Daemon (Tailscale / LAN).
@Observable
@MainActor
final class PCRemoteService {
    var statusByPC: [UUID: PCSystemStatus] = [:]
    var onlineByPC: [UUID: Bool] = [:]
    var latencyMsByPC: [UUID: Int] = [:]
    var lastErrorByPC: [UUID: String] = [:]
    var vmInstancesByPC: [UUID: [VMInstanceInfo]] = [:]
    var cronJobsByPC: [UUID: [PCCronJob]] = [:]
    var v3JobsByPC: [UUID: [PCJobItem]] = [:]
    var ollamaStatusByPC: [UUID: PCOllamaStatus] = [:]
    var notifierByPC: [UUID: PCNotifierConfig] = [:]
    var killSwitchEpoch: Int = 0
    private var activePTYSessions: [ObjectIdentifier: WeakPTYRef] = [:]

    // RONDE132_PC_RESTORE_GATE: PC Remote adalah permukaan
    // eksternal sejajar MCP ronde129/Remote ronde130/Shortcut
    // ronde131, tetapi sebelumnya tanpa fence sama sekali:
    // profil PC (host/allowAgentTools) ikut tree settings yang
    // di-swap restore, sedangkan token Keychain + sesi PTY live
    // + cache per-PC di memori tidak. Exec/file/VM/cron/sandbox
    // yang dimulai pra-restore (agent maupun UI) menyeberang
    // swap: mutasi di PC jalan atas intent/approval dunia lama
    // dan outputnya mendarat di dunia hasil restore; PTY tetap
    // tersambung dengan profil+token lama dan auto-reconnect
    // menghidupkannya lagi di tengah fence. Gate = fence +
    // jurnal bundle + artefak staging/rollback/jurnal Drive
    // (gate recovery ronde51, sama dengan ronde131).
    static var restoreBlocked132: Bool {
        PersistenceStore.launchRecoveryPending51
    }
    static func restoreError132() -> NSError {
        NSError(domain: "pc", code: 409,
                userInfo: [NSLocalizedDescriptionKey:
                    "RESTORE_IN_PROGRESS_RONDE132: restore berjalan; perintah PC ditahan, kirim ulang sesudah restore selesai."])
    }
    /// RONDE132_PC_RESTORE_GATE: putus semua PTY (token/profil
    /// dicabut agar Reconnect tidak menghidupkan sesi pra-
    /// restore) dan buang cache per-PC pra-restore. Kill-switch
    /// darurat SENGAJA tidak digate (keselamatan menang).
    func purgeForRestore132() {
        for (_, ref) in activePTYSessions {
            ref.session?.purgeForRestore132()
        }
        activePTYSessions = activePTYSessions.filter { $0.value.session != nil }
        statusByPC.removeAll(); onlineByPC.removeAll()
        latencyMsByPC.removeAll(); lastErrorByPC.removeAll()
        vmInstancesByPC.removeAll(); cronJobsByPC.removeAll()
        v3JobsByPC.removeAll(); ollamaStatusByPC.removeAll()
        notifierByPC.removeAll()
    }

    private struct WeakPTYRef {
        weak var session: PCPTYSession?
    }

    func registerPTYSession(_ session: PCPTYSession) {
        activePTYSessions[ObjectIdentifier(session)] = WeakPTYRef(session: session)
    }

    func unregisterPTYSession(_ session: PCPTYSession) {
        activePTYSessions.removeValue(forKey: ObjectIdentifier(session))
    }

    /// Kill-Switch Darurat 1-Tap: putus semua sesi PTY aktif & kunci allowAgentTools di semua profil PC.
    func triggerEmergencyKillSwitch(settings: inout AppSettings) -> Int {
        var terminated = 0
        for (_, ref) in activePTYSessions {
            if let s = ref.session, s.isConnected {
                terminated += 1
            }
            ref.session?.forceKillSwitchDisconnect()
        }
        activePTYSessions = activePTYSessions.filter { $0.value.session != nil }
        for idx in settings.pcProfiles.indices {
            settings.pcProfiles[idx].allowAgentTools = false
        }
        killSwitchEpoch += 1
        return terminated
    }

    /// Ronde 32 (temuan 7): ronde32-pc-host-parse-guard. Host PC
    /// di-parse ketat di sini (model isSecureOrTailscaleTransport
    /// hanya cek suffix string): tolak karakter /?#@\\ spasi kontrol,
    /// userinfo, dan suffix .ts.net palsu; .ts.net hanya label DNS
    /// valid, IPv4 100.64/10 dicek per-oktet. TLS tetap wajib lolos
    /// parse host yang sama.
    static func isValidPCHost(_ raw: String) -> Bool {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, host.utf8.count <= 253,
              host.rangeOfCharacter(
                from: CharacterSet(charactersIn: "/?#@\\ \t\r\n")) == nil
        else { return false }
        let clean = host.trimmingCharacters(
            in: CharacterSet(charactersIn: "[]")).lowercased()
        if clean == "localhost" || clean == "::1" { return true }
        // IPv6 literal berkurung siku: hex/titik-dua/titik saja.
        if host.hasPrefix("["), host.hasSuffix("]"), clean.contains(":") {
            return clean.allSatisfy {
                $0.isHexDigit || $0 == ":" || $0 == "."
            }
        }
        let labels = clean.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
            !label.isEmpty && label.count <= 63
                && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
                && !label.hasPrefix("-") && !label.hasSuffix("-")
        }) else { return false }
        return true
    }

    static func isSecurePCTransport(_ pc: PCProfile) -> Bool {
        guard isValidPCHost(pc.host) else { return false }
        if pc.useTLS { return true }
        let clean = pc.host.trimmingCharacters(
            in: CharacterSet(charactersIn: "[] ")).lowercased()
        if clean == "127.0.0.1" || clean == "localhost" || clean == "::1" {
            return true
        }
        if clean.hasSuffix(".ts.net") {
            // Wajib ada label mesin sebelum .ts.net (bukan ".ts.net"
            // telanjang / label kosong, sudah dicek isValidPCHost).
            return clean.count > ".ts.net".count
        }
        let parts = clean.split(separator: ".")
        if parts.count == 4,
           parts.allSatisfy({ Int($0).map { (0...255).contains($0) } == true
                             && String(Int($0)!) == String($0) }),
           let a = Int(parts[0]), let b = Int(parts[1]) {
            return a == 100 && (64...127).contains(b)
        }
        return false
    }

    func token(for pc: PCProfile) -> String {
        // Ronde 27: terkunci = kosong untuk turn ini (fail-closed).
        KeychainStore.loadStatus(account: pc.keychainAccount).value ?? ""
    }

    /// RONDE39_KEYCHAIN_BOOL: hasil simpan dilaporkan ke pemanggil.
    func saveToken(_ value: String, for pc: PCProfile) -> Bool {
        // RONDE132_PC_RESTORE_GATE: profil bisa tertukar swap;
        // token jangan ditulis untuk dunia yang sedang diganti.
        guard !Self.restoreBlocked132 else { return false }
        return KeychainStore.save(value.trimmingCharacters(in: .whitespacesAndNewlines), account: pc.keychainAccount)
    }

    // MARK: - HTTP Helper

    func makeRequest(pc: PCProfile, path: String, method: String = "GET",
                     body: [String: Any]? = nil, timeout: Double = 25) async throws -> URLRequest {
        // RONDE132_PC_RESTORE_GATE: choke point semua HTTP PC
        // (termasuk ekstensi V3 jobs/notifier/ollama/gmail/sync
        // lewat sendJSON). Tolak terang sebelum token ditempel.
        guard !Self.restoreBlocked132 else { throw Self.restoreError132() }
        let generation132 = PersistenceStore.currentRestoreGeneration
        guard let url = URL(string: pc.baseHTTPURL + path) else {
            throw NSError(domain: "pc", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Alamat PC tidak valid: \(pc.baseHTTPURL)\(path)"])
        }
        // Ronde 11: token PC tidak pernah jalan plaintext di LAN biasa;
        // hanya TLS, loopback, atau Tailscale (penjaga yang dulu tak dipakai).
        guard Self.isSecurePCTransport(pc) else {
            throw NSError(domain: "pc", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "PC_PLAINTEXT_BLOCKED: transport ke \(pc.host) bukan TLS/Tailscale/loopback; token tidak dikirim plaintext. Aktifkan TLS atau pakai alamat Tailscale."])
        }
        // RONDE33_C15_PC_RESOLVED_BUCKET_MATCH: bucket hasil
        // resolusi DNS wajib cocok dengan bucket host yang
        // dideklarasikan sebelum request HTTP dibuat (token
        // belum ditempel); .ts.net wajib resolve ke 100.64/10
        // (ditangani helper klaster B). RONDE53_DNS_ASYNC:
        // getaddrinfo di detached task, MainActor tidak diblokir.
        let bucketHost = pc.host.trimmingCharacters(
            in: CharacterSet(charactersIn: "[] ")).lowercased()
        do {
            try await LocalTools.assertResolvedBucketMatches(host: bucketHost)
        } catch {
            throw NSError(domain: "pc", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "PC_RESOLVED_BUCKET_MISMATCH: resolusi DNS \(pc.host) tidak cocok dengan bucket transport yang dideklarasikan; request ditolak sebelum token dikirim."])
        }
        // RONDE132_PC_RESTORE_GATE: fence mulai/generasi naik
        // selama resolusi DNS = request pra-restore tidak jadi
        // dikirim dengan profil+token dunia lama.
        guard !Self.restoreBlocked132,
              PersistenceStore.currentRestoreGeneration == generation132
        else { throw Self.restoreError132() }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        let tok = token(for: pc)
        if !tok.isEmpty {
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try SafeJSON103.data(withJSONObject: body)
        }
        return req
    }

    func sendJSON(pc: PCProfile, path: String, method: String = "GET",
                  body: [String: Any]? = nil, timeout: Double = 25) async throws -> [String: Any] {
        // RONDE132_PC_RESTORE_GATE: ikat generasi sebelum kirim;
        // mutasi yang sudah terlanjur jalan di PC tidak bisa
        // dibatalkan dari sini, tetapi hasilnya ditahan terang
        // dan cache per-PC tidak dikotori dunia pra-restore.
        let generation132 = PersistenceStore.currentRestoreGeneration
        let req = try await makeRequest(pc: pc, path: path, method: method, body: body, timeout: timeout)
        let start = Date()
        let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.pcJSONMaxBytes, maxRedirectHops: 0) // ronde32-pc-no-redirect
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? CappedJSON.parseObject(with: data) as? [String: Any]) ?? [:]
        guard !Self.restoreBlocked132,
              PersistenceStore.currentRestoreGeneration == generation132
        else { throw Self.restoreError132() }

        if !(200...299).contains(code) {
            let errText = (obj["error"] as? String) ?? String(decoding: data.prefix(500), as: UTF8.self)
            onlineByPC[pc.id] = (code == 401 || code == 403) ? true : false
            let msg = "HTTP \(code): \(errText)"
            lastErrorByPC[pc.id] = msg
            throw NSError(domain: "pc", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        onlineByPC[pc.id] = true
        latencyMsByPC[pc.id] = ms
        lastErrorByPC[pc.id] = nil
        return obj
    }

    // MARK: - Status & Health

    @discardableResult
    func refreshStatus(for pc: PCProfile) async -> PCSystemStatus? {
        // RONDE132_PC_RESTORE_GATE: status pra-restore tidak
        // ditulis ke cache sesudah purge/swap.
        let generation132 = PersistenceStore.currentRestoreGeneration
        do {
            let req = try await makeRequest(pc: pc, path: "/status", timeout: 10)
            let start = Date()
            let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.pcStatusMaxBytes, maxRedirectHops: 0) // ronde32-pc-no-redirect
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(code) else {
                // RONDE132_PC_RESTORE_GATE: jalur error pun tidak
                // menulis cache menyeberang purge/swap.
                guard !Self.restoreBlocked132,
                      PersistenceStore.currentRestoreGeneration == generation132
                else { return nil }
                let raw = String(decoding: data.prefix(300), as: UTF8.self)
                onlineByPC[pc.id] = false
                lastErrorByPC[pc.id] = "HTTP \(code): \(raw)"
                return nil
            }
            let decoded = try CappedJSON.decode(PCSystemStatus.self, from: data)
            guard !Self.restoreBlocked132,
                  PersistenceStore.currentRestoreGeneration == generation132
            else { return nil }
            statusByPC[pc.id] = decoded
            onlineByPC[pc.id] = true
            latencyMsByPC[pc.id] = ms
            lastErrorByPC[pc.id] = nil
            return decoded
        } catch {
            guard !Self.restoreBlocked132,
                  PersistenceStore.currentRestoreGeneration == generation132
            else { return nil }
            onlineByPC[pc.id] = false
            lastErrorByPC[pc.id] = error.localizedDescription
            return nil
        }
    }

    // MARK: - Exec Command

    func execCommand(pc: PCProfile, command: String, cwd: String = "",
                     timeoutSec: Int = 30, origin: String = "user") async throws -> PCExecResponse {
        // Ronde 29 (C8): origin agent melewati Policy Gate terkanonik
        // yang sama (PC_EXEC_FORBIDDEN_TARGET hard-block) sebelum
        // perintah meninggalkan perangkat; daemon menilai ulang.
        if origin.lowercased() == "agent" {
            // RONDE33_C2_SWIFT_CWD_PROTECTED: cwd disertakan ke
            // JSON gate agar gate bisa menolak cwd sensitif/
            // ancestor, bukan hanya perintahnya.
            let argsData = (try? SafeJSON103.data(
                withJSONObject: ["command": command, "cwd": cwd])) ?? Data()
            let assessment = PCCommandPolicyGate.evaluateAgentCall(
                toolName: "pc_exec",
                argumentsJSON: String(decoding: argsData, as: UTF8.self))
            if !assessment.allowed {
                throw NSError(domain: "pc", code: 403,
                              userInfo: [NSLocalizedDescriptionKey:
                                  assessment.blockReason ?? "PC_EXEC_FORBIDDEN_TARGET"])
            }
        }
        let obj = try await sendJSON(
            pc: pc,
            path: "/exec",
            method: "POST",
            body: [
                "command": command,
                "cwd": cwd,
                "timeoutSec": timeoutSec, "origin": origin, // ronde32-pc-origin-client
            ],
            timeout: Double(max(timeoutSec + 8, 15))
        )
        return PCExecResponse(
            exitCode: (obj["exitCode"] as? NSNumber)?.intValue ?? -1,
            stdout: obj["stdout"] as? String ?? "",
            stderr: obj["stderr"] as? String ?? "",
            truncated: obj["truncated"] as? Bool ?? false
        )
    }

    // MARK: - File Browser

    func listFiles(pc: PCProfile, path: String, origin: String = "user") async throws -> (String, [PCFileItem]) {
        let obj = try await sendJSON(
            pc: pc,
            path: "/files",
            method: "POST",
            body: ["op": "list", "path": path, "origin": origin]
        )
        let resolvedCwd = obj["cwd"] as? String ?? path
        let rawItems = obj["items"] as? [[String: Any]] ?? []
        let items: [PCFileItem] = rawItems.map { d in
            PCFileItem(
                name: d["name"] as? String ?? "?",
                path: d["path"] as? String ?? "",
                isDir: d["isDir"] as? Bool ?? false,
                size: (d["size"] as? NSNumber)?.int64Value ?? 0,
                modifiedAt: d["modifiedAt"] as? String ?? ""
            )
        }
        return (resolvedCwd, items)
    }

    func readFile(pc: PCProfile, path: String, origin: String = "user") async throws -> String {
        let obj = try await sendJSON(
            pc: pc,
            path: "/files",
            method: "POST",
            body: ["op": "read", "path": path, "origin": origin]
        )
        return obj["content"] as? String ?? ""
    }

    func writeFile(pc: PCProfile, path: String, content: String, origin: String = "user") async throws -> String {
        let obj = try await sendJSON(
            pc: pc,
            path: "/files",
            method: "POST",
            body: ["op": "write", "path": path, "content": content, "origin": origin]
        )
        return obj["message"] as? String ?? "Tersimpan."
    }

    func makeDir(pc: PCProfile, path: String, origin: String = "user") async throws -> String {
        let obj = try await sendJSON(
            pc: pc,
            path: "/files",
            method: "POST",
            body: ["op": "mkdir", "path": path, "origin": origin]
        )
        return obj["message"] as? String ?? "Folder dibuat."
    }

    func deleteFile(pc: PCProfile, path: String, origin: String = "user") async throws -> String {
        let obj = try await sendJSON(
            pc: pc,
            path: "/files",
            method: "POST",
            body: ["op": "delete", "path": path, "origin": origin]
        )
        return obj["message"] as? String ?? "Dihapus."
    }

    // Ronde 30 (C2): origin wajib eksplisit di kabel (daemon menolak
    // op file tanpa origin: ORIGIN_REQUIRED). Default "user" menjaga
    // pemanggil UI lama; jalur agent wajib meneruskan origin: "agent"
    // agar policy file daemon berlaku, bukan lolos sebagai user.
    func uploadSmallFile(pc: PCProfile, targetPath: String, data: Data,
                         origin: String = "user") async throws -> String {
        let cleanOrigin = origin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanOrigin.isEmpty else {
            throw NSError(domain: "pc", code: 400,
                          userInfo: [NSLocalizedDescriptionKey: "ORIGIN_REQUIRED: origin upload wajib eksplisit."])
        }
        guard data.count <= 8 * 1024 * 1024 else {
            throw NSError(domain: "pc", code: 413,
                          userInfo: [NSLocalizedDescriptionKey: "Ukuran upload cepat maksimal 8 MB."])
        }
        let obj = try await sendJSON(
            pc: pc,
            path: "/files",
            method: "POST",
            body: [
                "op": "upload",
                "path": targetPath,
                "base64": data.base64EncodedString(),
                "origin": cleanOrigin,
            ],
            timeout: 45
        )
        return obj["message"] as? String ?? "Terunggah."
    }

    func downloadSmallFile(pc: PCProfile, path: String,
                           origin: String = "user") async throws -> (String, Data) {
        let cleanOrigin = origin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanOrigin.isEmpty else {
            throw NSError(domain: "pc", code: 400,
                          userInfo: [NSLocalizedDescriptionKey: "ORIGIN_REQUIRED: origin download wajib eksplisit."])
        }
        let obj = try await sendJSON(
            pc: pc,
            path: "/files",
            method: "POST",
            body: ["op": "download", "path": path, "origin": cleanOrigin],
            timeout: 45
        )
        let name = obj["name"] as? String ?? URL(fileURLWithPath: path).lastPathComponent
        guard let b64 = obj["base64"] as? String,
              let data = CappedBase64.decode(b64, maxDecodedBytes: CappedBase64.pcMaxBytes) else {
            throw NSError(domain: "pc", code: 500,
                          userInfo: [NSLocalizedDescriptionKey: "Data unduhan base64 tidak valid."])
        }
        return (name, data)
    }

    // MARK: - Screenshot

    func captureScreenshot(pc: PCProfile, maxWidth: Int = 1280) async throws -> PCScreenshotResponse {
        let generation132 = PersistenceStore.currentRestoreGeneration
        let req = try await makeRequest(pc: pc, path: "/screenshot?maxWidth=\(maxWidth)", timeout: 20)
        let (data, resp) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.pcJSONMaxBytes, maxRedirectHops: 0) // ronde32-pc-no-redirect
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? CappedJSON.parseObject(with: data) as? [String: Any]) ?? [:]
        // RONDE132_PC_RESTORE_GATE: screenshot dunia pra-restore
        // tidak diserahkan ke dunia hasil restore.
        guard !Self.restoreBlocked132,
              PersistenceStore.currentRestoreGeneration == generation132
        else { throw Self.restoreError132() }
        if code == 401 || code == 403 {
            throw NSError(domain: "pc", code: code,
                          userInfo: [NSLocalizedDescriptionKey: obj["error"] as? String ?? "Akses screenshot ditolak."])
        }
        let ok = obj["ok"] as? Bool ?? false
        let status = obj["status"] as? String ?? (ok ? "OK" : "ERROR")
        return PCScreenshotResponse(
            ok: ok,
            status: status,
            imageBase64: obj["imageBase64"] as? String,
            errorMessage: obj["error"] as? String
        )
    }

    // MARK: - VM Orchestrator (Incus & Docker)

    @discardableResult
    func refreshVMs(for pc: PCProfile) async throws -> [VMInstanceInfo] {
        let obj = try await sendJSON(pc: pc, path: "/vm/list", timeout: 20)
        let rawList = obj["instances"] as? [[String: Any]] ?? []
        let list: [VMInstanceInfo] = rawList.map { d in
            VMInstanceInfo(
                name: d["name"] as? String ?? "instance",
                engine: d["engine"] as? String ?? "docker",
                status: d["status"] as? String ?? "unknown",
                ipv4: d["ipv4"] as? String ?? "—",
                image: d["image"] as? String ?? "",
                cpuLimit: d["cpuLimit"] as? String ?? "auto",
                ramLimit: d["ramLimit"] as? String ?? "auto",
                diskLimit: d["diskLimit"] as? String ?? "auto",
                isEphemeral: d["isEphemeral"] as? Bool ?? false
            )
        }
        vmInstancesByPC[pc.id] = list
        return list
    }

    func createVM(pc: PCProfile, engine: String, name: String, template: String,
                  customImage: String, cpus: Int, ramMB: Int, diskGB: Int,
                  networkMode: String, ttlMinutes: Int, origin: String = "user") async throws -> String {
        let obj = try await sendJSON(
            pc: pc,
            path: "/vm/create",
            method: "POST",
            body: [
                "engine": engine,
                "name": name,
                "template": template,
                "customImage": customImage,
                "cpus": cpus,
                "ramMB": ramMB,
                "diskGB": diskGB,
                "networkMode": networkMode,
                "ttlMinutes": ttlMinutes, "origin": origin, // ronde32-pc-origin-client
            ],
            timeout: 120
        )
        _ = try? await refreshVMs(for: pc)
        // RONDE132_PC_RESTORE_GATE: fence mulai saat refresh
        // susulan = hasil ditahan terang, bukan pesan sukses
        // dunia pra-restore.
        guard !Self.restoreBlocked132 else { throw Self.restoreError132() }
        return obj["message"] as? String ?? "Instance dibuat."
    }

    func vmAction(pc: PCProfile, engine: String, name: String, action: String, origin: String = "user") async throws -> String {
        let obj = try await sendJSON(
            pc: pc,
            path: "/vm/action",
            method: "POST",
            body: ["engine": engine, "name": name, "action": action, "origin": origin], // ronde32-pc-origin-client
            timeout: 60
        )
        _ = try? await refreshVMs(for: pc)
        // RONDE132_PC_RESTORE_GATE: sejajar createVM.
        guard !Self.restoreBlocked132 else { throw Self.restoreError132() }
        return obj["message"] as? String ?? "Aksi \(action) selesai."
    }

    func vmSnapshots(pc: PCProfile, engine: String, name: String,
                     op: String = "list", snapshotName: String = "", origin: String = "user") async throws -> ([VMSnapshotInfo], String) {
        let obj = try await sendJSON(
            pc: pc,
            path: "/vm/snapshot",
            method: "POST",
            body: [
                "engine": engine,
                "name": name,
                "op": op,
                "snapshotName": snapshotName, "origin": origin, // ronde32-pc-origin-client
            ],
            timeout: 60
        )
        let rawSnaps = obj["snapshots"] as? [[String: Any]] ?? []
        let snaps = rawSnaps.map {
            VMSnapshotInfo(
                name: $0["name"] as? String ?? "snap",
                createdAt: $0["createdAt"] as? String ?? ""
            )
        }
        return (snaps, obj["message"] as? String ?? "Selesai.")
    }

    func runEphemeralSandbox(pc: PCProfile, engine: String = "auto", template: String = "alpine",
                             command: String, cpus: Int = 1, ramMB: Int = 1024,
                             airgap: Bool = true, timeoutSec: Int = 45, origin: String = "user") async throws -> String {
        // RONDE52_SANDBOX_ORIGIN: origin wajib di kabel seperti op
        // file/exec; tanpa ini perintah agent lolos sebagai user
        // atau ditolak daemon ORIGIN_REQUIRED.
        let cleanOrigin = origin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanOrigin.isEmpty else {
            throw NSError(domain: "pc", code: 400,
                          userInfo: [NSLocalizedDescriptionKey: "ORIGIN_REQUIRED: origin sandbox wajib eksplisit."])
        }
        let obj = try await sendJSON(
            pc: pc,
            path: "/vm/sandbox",
            method: "POST",
            body: [
                "engine": engine,
                "template": template,
                "command": command,
                "cpus": cpus,
                "ramMB": ramMB,
                "airgap": airgap,
                "timeoutSec": timeoutSec,
                "origin": cleanOrigin,
            ],
            timeout: Double(max(timeoutSec + 45, 75))
        )
        let eng = obj["engineUsed"] as? String ?? engine
        let code = (obj["exitCode"] as? NSNumber)?.intValue ?? -1
        let out = obj["stdout"] as? String ?? ""
        let err = obj["stderr"] as? String ?? ""
        let wiped = (obj["destroyed"] as? Bool ?? false) ? "TERHAPUS BERSIH" : "PERIKSA MANUAL"
        return """
        [Sandbox Sekali Pakai • \(eng) • Exit \(code) • Status: \(wiped)]
        \(out.isEmpty ? "" : out)\(!err.isEmpty ? "\n[STDERR]\n\(err)" : "")
        """.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Cron 24/7 PC

    @discardableResult
    func refreshCronJobs(for pc: PCProfile) async throws -> [PCCronJob] {
        let obj = try await sendJSON(pc: pc, path: "/cron", timeout: 15)
        let jobs = Self.parseCronList(obj["jobs"])
        cronJobsByPC[pc.id] = jobs
        return jobs
    }

    func mutateCron(pc: PCProfile, op: String, id: String = "", name: String = "",
                    schedule: String = "", command: String = "", enabled: Bool = true, origin: String = "user") async throws -> String {
        let obj = try await sendJSON(
            pc: pc,
            path: "/cron",
            method: "POST",
            body: [
                "op": op,
                "id": id,
                "name": name,
                "schedule": schedule,
                "command": command,
                "enabled": enabled, "origin": origin, // ronde32-pc-origin-client
            ],
            timeout: 35
        )
        cronJobsByPC[pc.id] = Self.parseCronList(obj["jobs"])
        return obj["output"] as? String ?? "OK"
    }

    private static func parseCronList(_ any: Any?) -> [PCCronJob] {
        guard let arr = any as? [[String: Any]] else { return [] }
        return arr.map { d in
            PCCronJob(
                id: d["id"] as? String ?? UUID().uuidString,
                name: d["name"] as? String ?? "Cron Job",
                schedule: d["schedule"] as? String ?? "every:60m",
                command: d["command"] as? String ?? "",
                enabled: d["enabled"] as? Bool ?? true,
                lastRunAt: d["lastRunAt"] as? String,
                lastStatus: d["lastStatus"] as? String
            )
        }
    }
}

// MARK: - WebSocket PTY Session (Terminal Remote PC & VM Console)

@Observable
@MainActor
final class PCPTYSession {
    var screenText: String = ""
    var isConnected = false
    var statusMessage = "Terputus"
    var ctrlArmed = false

    private var wsTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var pendingPTYBuffer: String = ""
    private var manualDisconnect = false
    private var connectGeneration53: UInt64 = 0
    private var autoReconnectAttempts = 0
    private var currentPC: PCProfile?
    private var currentToken: String = ""
    private var currentTarget: String = ""
    private var cols: Int = 82
    private var rows: Int = 28

    /// Ronde 29 (C6): validator transport PTY identik HTTP
    /// (makeRequest/isSecureOrTailscaleTransport). wss:// selalu
    /// boleh; ws:// hanya loopback atau Tailscale (100.64.0.0/10,
    /// .ts.net). ws:// host publik/LAN biasa ditolak
    /// PC_PLAINTEXT_BLOCKED — token tidak pernah jalan plaintext.
    static func ptyTransportBlockReason(pc: PCProfile) -> String? {
        guard PCRemoteService.isValidPCHost(pc.host),
              let comps = URLComponents(string: pc.baseWSURL),
              comps.user == nil, comps.password == nil,
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host, !host.isEmpty else {
            return "PC_PLAINTEXT_BLOCKED: alamat WebSocket PC tidak valid; koneksi PTY ditolak."
        }
        if scheme == "wss" { return nil }
        guard scheme == "ws" else {
            return "PC_PLAINTEXT_BLOCKED: skema WebSocket '\(scheme)' tidak diizinkan; pakai wss:// atau alamat Tailscale/loopback."
        }
        switch ModelEndpointPolicy.classifyHost(host) {
        case .loopback, .tailscaleOrCGNAT:
            return PCRemoteService.isSecurePCTransport(pc) ? nil
                : "PC_PLAINTEXT_BLOCKED: transport PTY ke \(host) bukan TLS/Tailscale/loopback; token tidak dikirim plaintext."
        case .privateLAN, .publicInternet, .specialReserved:
            return "PC_PLAINTEXT_BLOCKED: ws:// ke host publik/LAN biasa (\(host)) ditolak; token tidak dikirim plaintext. Aktifkan TLS (wss://) atau pakai alamat Tailscale/loopback."
        }
    }

    /// RONDE132_PC_RESTORE_GATE: putus sesi + cabut profil/token
    /// (sejajar kill-switch ronde56) agar Reconnect/auto-retry
    /// tidak menghidupkan PTY pra-restore sesudah swap.
    func purgeForRestore132() {
        manualDisconnect = true
        currentToken = ""
        currentPC = nil
        currentTarget = ""
        stopActiveTasksAndSocket()
        screenText = ""
        statusMessage = "RESTORE_IN_PROGRESS_RONDE132: restore berjalan; sesi PTY diputus, sambung ulang sesudah restore selesai."
    }

    func connect(pc: PCProfile, token: String, target: String = "", cols: Int = 82, rows: Int = 28, isAutoRetry: Bool = false) {
        // RONDE132_PC_RESTORE_GATE: termasuk auto-reconnect dan
        // tombol Sambung Ulang di tengah fence/jurnal.
        guard !PCRemoteService.restoreBlocked132 else {
            purgeForRestore132()
            return
        }
        stopActiveTasksAndSocket()
        manualDisconnect = false
        if !isAutoRetry {
            autoReconnectAttempts = 0
        }
        // Ronde 29 (C6): guard transport SEBELUM socket dibuka dan
        // sebelum token/snapshot profil disimpan untuk reconnect.
        if let blockReason = Self.ptyTransportBlockReason(pc: pc) {
            currentPC = nil
            currentToken = ""
            currentTarget = ""
            isConnected = false
            statusMessage = blockReason
            return
        }
        // RONDE33_C15_PC_RESOLVED_BUCKET_MATCH + RONDE53_DNS_ASYNC:
        // bucket DNS wajib cocok sebelum socket/token disimpan,
        // tetapi getaddrinfo tidak memblokir MainActor; generasi
        // connect membatalkan hasil DNS basi sesudah disconnect.
        let bucketHost = pc.host.trimmingCharacters(
            in: CharacterSet(charactersIn: "[] ")).lowercased()
        connectGeneration53 &+= 1
        let gen53 = connectGeneration53
        statusMessage = "Memeriksa DNS \(pc.name)…"
        Task { @MainActor [weak self] in
            do {
                try await LocalTools.assertResolvedBucketMatches(host: bucketHost)
            } catch {
                guard let self, gen53 == self.connectGeneration53,
                      !self.manualDisconnect else { return }
                self.currentPC = nil
                self.currentToken = ""
                self.currentTarget = ""
                self.isConnected = false
                self.statusMessage = "PC_RESOLVED_BUCKET_MISMATCH: resolusi DNS \(pc.host) tidak cocok dengan bucket transport yang dideklarasikan; koneksi PTY ditolak sebelum token dikirim."
                return
            }
            guard let self, gen53 == self.connectGeneration53,
                  !self.manualDisconnect else { return }
            // RONDE132_PC_RESTORE_GATE: fence mulai selama DNS.
            guard !PCRemoteService.restoreBlocked132 else {
                self.purgeForRestore132()
                return
            }
            self.openPTY53(pc: pc, token: token, target: target,
                           cols: cols, rows: rows, isAutoRetry: isAutoRetry)
        }
    }

    private func openPTY53(pc: PCProfile, token: String, target: String,
                           cols: Int, rows: Int, isAutoRetry: Bool) {
        self.currentPC = pc
        self.currentToken = token
        self.currentTarget = target
        self.cols = cols
        self.rows = rows

        let encTarget = target.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let urlStr = "\(pc.baseWSURL)/ws/pty?cols=\(cols)&rows=\(rows)&session=main&target=\(encTarget)"
        guard let url = URL(string: urlStr) else {
            statusMessage = "URL WebSocket PTY tidak valid."
            return
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        statusMessage = isAutoRetry ? "Menyambung ulang (\(autoReconnectAttempts)/3)…" : "Menghubungkan ke \(pc.name)…"
        isConnected = false
        let task = URLSession.shared.webSocketTask(with: req)
        // RONDE88_PTY_WS_FRAME_BOUND: maximumMessageSize bawaan
        // 1 MiB jauh di atas frame sah daemon: bays_daemon membaca
        // PTY 4.096 byte/frame, bayybays_pcd 8.192 byte/frame, dan
        // decode errors=replace lalu re-encode memperluas terburuk
        // 3x (8.192 byte non-UTF8 -> 24.576 byte). Frame 1 MiB dari
        // daemon rusak/bermusuhan dulu masuk utuh ke MainActor:
        // decode String + append pending + suffix + regex ANSI
        // per flush. Ditantang cap 16 KiB: membunuh frame sah
        // terburuk 24.576 byte. Direvisi 64 KiB (2,6x terburuk
        // sah, buffer terikat 16x lebih kecil dari bawaan).
        // Frame di atas cap membuat receive() throw ->
        // handleUnexpectedDrop + reconnect maks 3x, bukan proses
        // sebagian. Wajib diset sebelum resume.
        task.maximumMessageSize = 65_536
        self.wsTask = task
        task.resume()

        let expectedLabel = target.isEmpty ? "Terhubung (\(pc.name))" : "Console \(target)"
        task.sendPing { [weak self] err in
            Task { @MainActor [weak self] in
                guard let self, self.wsTask === task else { return }
                if err == nil {
                    self.isConnected = true
                    self.autoReconnectAttempts = 0
                    self.statusMessage = expectedLabel
                } else {
                    self.handleUnexpectedDrop(reason: "Gagal jabat tangan PTY")
                }
            }
        }

        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task, connectedLabel: expectedLabel)
        }
        startHeartbeatPing(for: task)
    }

    func reconnect() {
        guard let pc = currentPC else { return }
        autoReconnectAttempts = 0
        connect(pc: pc, token: currentToken, target: currentTarget, cols: cols, rows: rows)
    }

    func disconnect() {
        manualDisconnect = true
        stopActiveTasksAndSocket()
        statusMessage = "Terputus"
    }

    func forceKillSwitchDisconnect() {
        manualDisconnect = true
        // RONDE56_PTY_KILLSWITCH_CLEAR: token/profil dicabut agar
        // tombol Reconnect tidak menghidupkan sesi yang dikunci.
        currentToken = ""
        currentPC = nil
        currentTarget = ""
        stopActiveTasksAndSocket()
        statusMessage = "🛑 Diputus oleh Kill-Switch Darurat"
    }

    private func stopActiveTasksAndSocket() {
        connectGeneration53 &+= 1 // RONDE53_DNS_ASYNC: DNS basi batal
        reconnectTask?.cancel()
        reconnectTask = nil
        pingTask?.cancel()
        pingTask = nil
        flushTask?.cancel()
        flushTask = nil
        pendingPTYBuffer = ""
        receiveTask?.cancel()
        receiveTask = nil
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        isConnected = false
    }

    private func startHeartbeatPing(for task: URLSessionWebSocketTask) {
        pingTask?.cancel()
        pingTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.wsTask === task {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, self.wsTask === task else { break }
                let alive = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                    task.sendPing { err in
                        cont.resume(returning: err == nil)
                    }
                }
                if !alive && !Task.isCancelled && self.wsTask === task {
                    self.handleUnexpectedDrop(reason: "Heartbeat jaringan terputus")
                    break
                } else if alive {
                    self.autoReconnectAttempts = 0
                }
            }
        }
    }

    private func handleUnexpectedDrop(reason: String) {
        guard !manualDisconnect else { return }
        pingTask?.cancel()
        receiveTask?.cancel()
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        isConnected = false

        guard autoReconnectAttempts < 3, let pc = currentPC else {
            statusMessage = "\(reason). Tekan Sambung Ulang."
            return
        }
        autoReconnectAttempts += 1
        let delaySec = 1 << autoReconnectAttempts // 2s, 4s, 8s
        statusMessage = "\(reason) · Reconnect dalam \(delaySec) dtk…"
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySec) * 1_000_000_000)
            guard let self, !Task.isCancelled, !self.manualDisconnect else { return }
            self.connect(
                pc: pc,
                token: self.currentToken,
                target: self.currentTarget,
                cols: self.cols,
                rows: self.rows,
                isAutoRetry: true
            )
        }
    }

    func sendText(_ str: String) {
        // RONDE132_PC_RESTORE_GATE: ketikan tidak menyeberang
        // ke shell PC atas sesi pra-restore.
        guard !PCRemoteService.restoreBlocked132 else {
            purgeForRestore132()
            return
        }
        guard let wsTask else { return }
        var toSend = str
        if ctrlArmed, let first = str.uppercased().first, let ascii = first.asciiValue {
            ctrlArmed = false
            if ascii >= 64 && ascii <= 95 {
                let ctrlChar = Character(UnicodeScalar(ascii - 64))
                let rest = String(str.dropFirst())
                toSend = String(ctrlChar) + rest
            }
        }
        // RONDE56_PTY_TASK_IDENTITY: error socket lama tidak boleh
        // menandai sesi baru sebagai terputus.
        let task56 = wsTask
        // RONDE88_PTY_WS_FRAME_BOUND: paste besar dulu dikirim satu
        // frame utuh; daemon menolak frame >2 MiB
        // (ws_recv_frame/ws_read_frame return None) sehingga paste
        // >2 MiB memutus sesi PTY, dan frame raksasa menahan memori
        // di kedua sisi. Kini terchunk 8.192 karakter/frame
        // (terburuk 4 byte/karakter = 32 KiB/frame, jauh di bawah
        // cap daemon); daemon menulis payload tiap frame ke PTY
        // berurutan sehingga byte gabungan identik dengan paste
        // asli. Transformasi ctrl hanya menyentuh karakter pertama
        // sebelum chunking. String kosong tetap satu frame kosong
        // seperti perilaku lama.
        var start88 = toSend.startIndex
        var sentAny88 = false
        while start88 < toSend.endIndex {
            let end88 = toSend.index(start88, offsetBy: 8_192,
                                     limitedBy: toSend.endIndex)
                ?? toSend.endIndex
            let chunk88 = String(toSend[start88..<end88])
            start88 = end88
            sentAny88 = true
            task56.send(.string(chunk88)) { [weak self] err in
                if let err {
                    Task { @MainActor in
                        guard let self, self.wsTask === task56 else { return }
                        self.isConnected = false
                        self.statusMessage = "Terputus: \(err.localizedDescription)"
                    }
                }
            }
        }
        if !sentAny88 {
            task56.send(.string("")) { _ in }
        }
    }

    func sendSpecialKey(_ key: String) {
        switch key {
        case "ESC": sendRaw("\u{001B}")
        case "TAB": sendRaw("\t")
        case "UP": sendRaw("\u{001B}[A")
        case "DOWN": sendRaw("\u{001B}[B")
        case "RIGHT": sendRaw("\u{001B}[C")
        case "LEFT": sendRaw("\u{001B}[D")
        case "CTRL_C": sendRaw("\u{0003}")
        case "CTRL_D": sendRaw("\u{0004}")
        case "CTRL_Z": sendRaw("\u{001A}")
        case "CTRL_L": sendRaw("\u{000C}")
        default: sendRaw(key)
        }
    }

    func resize(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
        sendRaw("\u{0000}RESIZE:\(cols),\(rows)")
    }

    private func sendRaw(_ s: String) {
        // RONDE132_PC_RESTORE_GATE: tombol khusus/resize sejajar.
        guard !PCRemoteService.restoreBlocked132 else { return }
        wsTask?.send(.string(s)) { _ in }
    }

    private func receiveLoop(task: URLSessionWebSocketTask, connectedLabel: String) async {
        while !Task.isCancelled {
            do {
                let msg = try await task.receive()
                if !isConnected && wsTask === task {
                    isConnected = true
                    autoReconnectAttempts = 0
                    statusMessage = connectedLabel
                }
                let chunk: String
                switch msg {
                case .string(let s):
                    chunk = s
                case .data(let d):
                    chunk = String(decoding: d, as: UTF8.self)
                @unknown default:
                    chunk = ""
                }
                // RONDE132_PC_RESTORE_GATE: frame in-flight yang
                // tiba sesudah purge tidak menghidupkan layar lama.
                if !chunk.isEmpty, !PCRemoteService.restoreBlocked132 {
                    enqueuePTYChunkForBatchedRender(chunk)
                }
            } catch {
                // RONDE56_PTY_TASK_IDENTITY: drop basi dari socket
                // lama tidak membatalkan socket baru/reconnect.
                if !Task.isCancelled, wsTask === task {
                    flushPendingPTYNow()
                    handleUnexpectedDrop(reason: "Koneksi PTY terputus")
                }
                break
            }
        }
    }

    /// Batching render ~30Hz (33 ms) + ring-buffer cap anti-hang saat output PTY sangat deras (mis. seq 1 200000).
    private func enqueuePTYChunkForBatchedRender(_ chunk: String) {
        pendingPTYBuffer.append(chunk)
        if pendingPTYBuffer.count > 48_000 {
            pendingPTYBuffer = String(pendingPTYBuffer.suffix(36_000))
        }
        guard flushTask == nil else { return }
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 33_000_000)
            self?.flushPendingPTYNow()
        }
    }

    private func flushPendingPTYNow() {
        // RONDE132_PC_RESTORE_GATE: batch pra-restore dibuang.
        if PCRemoteService.restoreBlocked132 {
            flushTask?.cancel(); flushTask = nil
            pendingPTYBuffer = ""
            return
        }
        flushTask?.cancel()
        flushTask = nil
        guard !pendingPTYBuffer.isEmpty else { return }
        let batch = pendingPTYBuffer
        pendingPTYBuffer = ""
        appendPTYChunk(batch)
    }

    private func appendPTYChunk(_ raw: String) {
        // Tangani clear screen ANSI (\x1b[2J / \x1b[H\x1b[2J)
        var text = raw
        if text.contains("\u{001B}[2J") {
            if let lastClear = text.range(of: "\u{001B}[2J", options: .backwards) {
                screenText = ""
                text = String(text[lastClear.upperBound...])
            }
        }
        // Bersihkan escape sequence kursor/OSC non-warna agar teks terminal rapi
        text = text.replacingOccurrences(of: #"\u{001B}\][^\u{0007}\u{001B}]*(\u{0007}|\u{001B}\\)"#,
                                         with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\u{001B}\[\?[0-9;]*[a-zA-Z]"#,
                                         with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\u{001B}\[[0-9;]*[ABCDEFGHJKSTfsu]"#,
                                         with: "", options: .regularExpression)

        var buf = screenText
        let chars = Array(text)
        var idx = 0
        while idx < chars.count {
            let c = chars[idx]
            if c == "\u{0008}" || c == "\u{007F}" {
                if !buf.isEmpty && buf.last != "\n" {
                    buf.removeLast()
                }
            } else if c == "\r" {
                if idx + 1 < chars.count && chars[idx + 1] == "\n" {
                    buf.append("\n")
                    idx += 1
                }
            } else if c == "\u{0007}" {
                // Bell diabaikan
            } else {
                buf.append(c)
            }
            idx += 1
        }
        if buf.count > 32_000 {
            buf = String(buf.suffix(26_000))
        }
        // Batasi jumlah baris ring-buffer maks 1.500 baris agar layout ScrollView tetap ringan
        var newlineCount = 0
        for ch in buf where ch == "\n" { newlineCount += 1 }
        if newlineCount > 1500 {
            let lines = buf.split(separator: "\n", omittingEmptySubsequences: false)
            buf = lines.suffix(1200).joined(separator: "\n")
        }
        screenText = buf
    }
}

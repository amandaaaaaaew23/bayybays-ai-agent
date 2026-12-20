import CryptoKit
import Foundation
import Network
import Observation
import Security
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// Kotak koneksi thread-safe (cap 16 + tanda sudah di-route untuk timeout baca).
final class MCPConnectionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var active: Set<UUID> = []
    private var routed: Set<UUID> = []
    // RONDE56_MCP_PEER_GONE_TOMBSTONE: koneksi yang sudah putus
    // dicatat walau approval/eksekusi belum terdaftar (race abort
    // vs route Task); dibersihkan wrapper route sesudah selesai.
    private var dead: Set<UUID> = []
    func markDead(_ id: UUID) { lock.lock(); dead.insert(id); lock.unlock() }
    func isDead(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return dead.contains(id)
    }
    func clearDead(_ id: UUID) { lock.lock(); dead.remove(id); lock.unlock() }
    func isActive(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return active.contains(id)
    }
    func tryAcquire(_ id: UUID, cap: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if active.count >= cap { return false }
        active.insert(id); return true
    }
    func markRouted(_ id: UUID) { lock.lock(); routed.insert(id); lock.unlock() }
    func isUnrouted(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return active.contains(id) && !routed.contains(id)
    }
    func release(_ id: UUID) {
        lock.lock()
        let wasRouted = routed.contains(id)
        active.remove(id); routed.remove(id)
        // Tombstone koneksi ter-route dipertahankan sampai wrapper
        // route selesai (clearDead); yang belum ter-route tidak
        // akan pernah di-route, jadi langsung dibersihkan.
        if !wasRouted { dead.remove(id) }
        lock.unlock()
    }
}

/// Kotak resume-sekali untuk race timeout eksekusi tool (Ronde 30 A4).
private final class MCPOnceBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?
    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }
    func resumeOnce(with value: T) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }
}

/// Server MCP lokal (NWListener HTTP/1.1 Dual-Era + REST) & Outbound WebSocket Relay.
@Observable
@MainActor
final class MCPServerService {
    private static let tokenKeychainAccount = "mcp-inbound-server-token-v2"

    var isListening = false
    var activePort: Int = 8765
    var serverStatusText = "Nonaktif"
    var relayConnected = false
    var relayStatusText = "Nonaktif"
    var localAddresses: [String] = []
    var auditLogs: [MCPAuditEntry] = []
    var pendingApproval: MCPPendingApproval?
    var approvalCountdown: Int = 60
    var showOLEDDimmer = false

    /// Callback eksekusi tool dari AppStore: (toolName, argsJSON) -> (output, isError)
    var executeToolHandler: ((String, String) async -> (String, Bool))?
    /// Callback daftar spesifikasi tool yang boleh diekspos ke MCP
    var availableToolsProvider: (() -> [ToolSpec])?

    private var listener: NWListener?
    private let networkQueue = DispatchQueue(label: "com.bayybays.mandyagent.mcpserver")
    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    private var approvalTimerTask: Task<Void, Never>?
    private struct ApprovalWaiter {
        let id: UUID
        let connectionId: String
        let continuation: CheckedContinuation<Bool, Never>
    }
    private var approvalWaiters: [ApprovalWaiter] = []
    private var isApprovalBusy = false
    private var pendingApprovalConnectionId = ""
    // Ronde 10 (M1-M5): generasi listener/relay, epoch token, cap & rate-limit.
    private var listenerGeneration: UInt64 = 0
    private var relayGeneration: UInt64 = 0
    private var tokenEpoch: UInt64 = 0
    private var isPanicActive = false
    private var isBackgroundSuspended = false
    private var activeToolExecutions = 0
    private var allowBucketTokens: Double = 20
    private var allowBucketLastRefill = Date()
    private var relayDispatchActive = 0
    /// Ronde 29 B8a: dedupe relay per (authFingerprint, reqId) +
    /// payloadHash; in-flight tidak pernah di-evict, LRU hanya
    /// completed. B8b ditunda: lanEnabled tetap false (fail-closed).
    private struct RelayDedupeKey: Hashable {
        let authFingerprint: String
        let reqId: String
    }
    private struct RelayDedupeEntry {
        let payloadHash: String
        var lastUsedAt: Date
        var reply: String? // nil = in-flight
    }
    private var relaySeenReqIds: [RelayDedupeKey: RelayDedupeEntry] = [:]
    private static let relayInFlightCap = 32
    private static let relayCompletedCap = 256
    // Ronde 30 A5: reqId dan total byte cache dedupe dibatasi;
    // cap jumlah entri saja tidak membatasi reply raksasa.
    private static let relayReqIdMaxBytes = 128
    private static let relayDedupeMaxBytes = 4_194_304
    // Ronde 30 A4: eksekusi tool berjalan terdaftar agar timeout,
    // panic, dan disconnect bisa membatalkannya.
    private static let toolExecutionTimeoutSeconds: UInt64 = 120
    private var activeExecutionTasks: [UUID: (connectionId: String, source: String,
                                              task: Task<(String, Bool), Never>)] = [:]
    // RONDE56_MCP_EXEC_CANCEL_RESUME: closure resume race dispatch
    // per eksekusi + penanda cancel (bedakan dari timeout 504).
    private var execRaceResumes56: [UUID: () -> Void] = [:]
    private var cancelledExecIDs56: Set<UUID> = []

    private func relayDedupeTotalBytes() -> Int {
        relaySeenReqIds.reduce(0) { sum, pair in
            sum + pair.key.authFingerprint.utf8.count
                + pair.key.reqId.utf8.count
                + pair.value.payloadHash.utf8.count
                + (pair.value.reply?.utf8.count ?? 0)
        }
    }

    /// Eviksi LRU completed sampai total byte cache di bawah cap.
    /// In-flight tidak pernah di-evict.
    private func evictRelayDedupeOverByteCap() {
        while relayDedupeTotalBytes() > Self.relayDedupeMaxBytes,
              let oldest = relaySeenReqIds
                .filter({ $0.value.reply != nil })
                .min(by: { $0.value.lastUsedAt < $1.value.lastUsedAt })?.key {
            relaySeenReqIds.removeValue(forKey: oldest)
        }
    }

    private func cancelActiveExecutions(where matches: (String, String) -> Bool) {
        let doomed = activeExecutionTasks.filter {
            matches($0.value.connectionId, $0.value.source)
        }
        for (id, entry) in doomed {
            entry.task.cancel()
            activeExecutionTasks.removeValue(forKey: id)
            // RONDE56_MCP_EXEC_CANCEL_RESUME: dispatch yang menunggu
            // race langsung bebas (499), slot cap tetap lepas hanya
            // saat executor benar-benar selesai (invarian orphan).
            cancelledExecIDs56.insert(id)
            execRaceResumes56.removeValue(forKey: id)?()
        }
    }

    private static func relaySHA256Hex(_ raw: String) -> String {
        SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
    private let connectionBox = MCPConnectionBox()

    // Outbound Relay
    private var relayTask: URLSessionWebSocketTask?
    private var relayLoopTask: Task<Void, Never>?
    private var relayPingTask: Task<Void, Never>? // RONDE36_A1_RELAY_HEARTBEAT
    private var currentConfig = MCPServerConfig()

    init() {
        auditLogs = PersistenceStore.loadMCPAudit()
        _ = ensureToken()
        refreshLocalAddresses()
    }

    // MARK: - Token 256-bit di Keychain & Constant-Time Compare

    func ensureToken() -> String {
        // Ronde 27: token baru hanya bila notFound, atau existing terbaca
        // dan memang <32. Terkunci sementara: kembalikan kosong
        // (fail-closed), JANGAN rotate/menimpa token yang mungkin ada.
        switch KeychainStore.loadStatus(account: Self.tokenKeychainAccount) {
        case .ok(let existing) where existing.count >= 32:
            return existing
        case .ok, .notFound:
            return rotateToken()
        case .temporarilyUnavailable:
            return ""
        }
    }

    /// RONDE39_KEYCHAIN_BOOL: pembeda hasil rotasi — pemanggil UI/audit
    /// hanya boleh mengklaim "token baru/token lama mati" bila
    /// rotated=true. token = token yang benar-benar berlaku sesudahnya
    /// (lama bila rotasi gagal, kosong bila terkunci/tidak ada).
    func rotateTokenReporting() -> (token: String, rotated: Bool) {
        // Fail-closed: RNG/Keychain gagal = token lama yang valid dipertahankan.
        // Ronde 27: terkunci sementara = jangan rotate, jangan timpa.
        let old: String
        switch KeychainStore.loadStatus(account: Self.tokenKeychainAccount) {
        case .ok(let existing): old = existing
        case .notFound: old = ""
        case .temporarilyUnavailable: return ("", false)
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return (old, false)
        }
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let saved = KeychainStore.save(hex, account: Self.tokenKeychainAccount)
        let verify = KeychainStore.loadStatus(account: Self.tokenKeychainAccount)
        guard saved, verify.value == hex else {
            // Verifikasi terkunci: jangan timpa lagi (token baru mungkin
            // sudah tersimpan; ensureToken berikutnya membacanya).
            if verify.isTemporarilyUnavailable { return ("", false) }
            if old.count >= 32,
               !KeychainStore.save(old, account: Self.tokenKeychainAccount) {
                // Rollback pun gagal: token berlaku tak diketahui pasti,
                // fail-closed kosong, rotasi TIDAK diklaim.
                return ("", false)
            }
            return (old, false)
        }
        tokenEpoch &+= 1
        cancelCurrentApproval()
        return (hex, true)
    }

    @discardableResult
    func rotateToken() -> String { rotateTokenReporting().token }

    nonisolated private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count && !aBytes.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= (aBytes[i] ^ bBytes[i])
        }
        return diff == 0
    }

    // MARK: - Lifecycle Server & Relay

    func applyConfig(_ config: MCPServerConfig) {
        currentConfig = config
        if config.enabled { isPanicActive = false }
        if !config.enabled {
            cancelAllApprovals()
            // RONDE53_DISABLE_CANCELS_EXEC: mematikan MCP membatalkan
            // eksekusi loopback in-flight, bukan cuma approval/relay.
            cancelActiveExecutions { _, _ in true }
        }
        refreshLocalAddresses()

        if config.enabled {
            startServer(port: config.port)
        } else {
            stopServer()
        }

        if config.enabled && config.relayEnabled && !config.relayWebSocketURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            connectRelay(urlString: config.relayWebSocketURL)
        } else {
            disconnectRelay()
        }

        updateKeepAwake(enabled: config.enabled && config.keepAwake)
    }

    func handleSceneBecameActive() {
        isBackgroundSuspended = false
        refreshLocalAddresses()
        if currentConfig.enabled && !isListening {
            startServer(port: currentConfig.port)
        }
        if currentConfig.enabled && currentConfig.relayEnabled && !relayConnected {
            connectRelay(urlString: currentConfig.relayWebSocketURL)
        }
        updateKeepAwake(enabled: currentConfig.enabled && currentConfig.keepAwake)
    }

    func handleSceneDidEnterBackground() {
        isBackgroundSuspended = true
        listenerGeneration &+= 1
        // RONDE43_BG_CLEANUP: batalkan SEMUA approval (aktif+antre);
        // cancelCurrentApproval saja mempromosikan waiter berikutnya
        // lewat defer, melahirkan pendingApproval baru di background.
        cancelAllApprovals()
        cancelActiveExecutions { _, _ in true } // RONDE53_DISABLE_CANCELS_EXEC
        if isListening {
            ConnectorSecurityPolicy.activeMCPServerPort = nil
            listener?.cancel()
            listener = nil
            isListening = false
            serverStatusText = "Dijeda di background iOS (otomatis aktif saat kembali)"
        }
        // RONDE43_BG_CLEANUP: relay yang masih connecting
        // (relayConnected false) juga wajib diputus di background.
        if relayConnected || relayTask != nil {
            disconnectRelay()
            relayStatusText = "Dijeda di background"
        }
        updateKeepAwake(enabled: false)
    }

    func panicKillSwitch(rotateAuthToken: Bool = true) -> MCPServerConfig {
        isPanicActive = true
        cancelActiveExecutions { _, _ in true }
        stopServer()
        disconnectRelay()
        cancelAllApprovals()
        showOLEDDimmer = false
        updateKeepAwake(enabled: false)
        // RONDE39_KEYCHAIN_BOOL: audit hanya mengklaim rotasi bila terbukti.
        var didRotate = false
        if rotateAuthToken {
            didRotate = rotateTokenReporting().rotated
        }
        var updated = currentConfig
        updated.enabled = false
        updated.relayEnabled = false
        currentConfig = updated
        recordAudit(source: "LOCAL-KILLSWITCH", toolName: "PANIC_KILL",
                    argsPreview: didRotate ? "Server dimatikan & token dirotasi"
                        : (rotateAuthToken ? "Server dimatikan; rotasi token GAGAL, token lama masih berlaku" : "Server dimatikan"),
                    decision: "killed", durationMs: 0)
        return updated
    }

    private func cancelAllApprovals() {
        cancelCurrentApproval()
        let waiters = approvalWaiters
        approvalWaiters.removeAll()
        for waiter in waiters { waiter.continuation.resume(returning: false) }
    }

    /// Client disconnect sebelum respons: approval antre/aktif koneksi itu batal.
    func abortApprovals(connectionId: String) {
        guard !connectionId.isEmpty else { return }
        abortApprovalsWhere { $0 == connectionId }
    }

    /// RONDE53_RELAY_CONNECTION_ID: pembatalan approval+eksekusi
    /// per predikat connectionId (dipakai relay per generasi).
    private func abortApprovalsWhere(_ matches: (String) -> Bool) {
        cancelActiveExecutions { conn, _ in matches(conn) }
        let dropped = approvalWaiters.filter { matches($0.connectionId) }
        approvalWaiters.removeAll { matches($0.connectionId) }
        for waiter in dropped { waiter.continuation.resume(returning: false) }
        if matches(pendingApprovalConnectionId) {
            cancelCurrentApproval()
        }
    }

    private var mcpKeepAwakeHeld53 = false
    private func updateKeepAwake(enabled: Bool) {
        // RONDE53_IDLE_ONLY: lewat koordinator, tidak menimpa browser/agent.
        if enabled && !mcpKeepAwakeHeld53 {
            KeepAwakeCoordinator.shared.acquireIdleOnly(reason: "server MCP")
            mcpKeepAwakeHeld53 = true
        } else if !enabled && mcpKeepAwakeHeld53 {
            KeepAwakeCoordinator.shared.releaseIdleOnly(reason: "server MCP")
            mcpKeepAwakeHeld53 = false
        }
        if !enabled { showOLEDDimmer = false }
    }

    // MARK: - NWListener HTTP/1.1 Server (Default Loopback 127.0.0.1 + Auto-Fallback Port)

    private func startServer(port: Int, retryOffset: Int = 0) {
        stopServer()
        listenerGeneration &+= 1
        let expectedGen = listenerGeneration
        let candidate = min(max(port + retryOffset, 1024), 65535)
        let clampedPort = UInt16(candidate)
        guard let nwPort = NWEndpoint.Port(rawValue: clampedPort) else {
            serverStatusText = "Port \(candidate) tidak valid"
            return
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 15
            tcp.keepaliveInterval = 5
            tcp.keepaliveCount = 3
        }
        let lanEnabled = false // M-Patch: NWListener loopback 127.0.0.1 saja
        if !lanEnabled {
            // Default ketat sesuai spec MCP 2026-07-28: hanya bind ke loopback 127.0.0.1
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
        }

        do {
            let nwListener: NWListener
            if lanEnabled {
                nwListener = try NWListener(using: params, on: nwPort)
                nwListener.service = NWListener.Service(name: "BAYYBAYS-MCP", type: "_bayybays-mcp._tcp")
            } else {
                nwListener = try NWListener(using: params)
            }
            nwListener.stateUpdateHandler = { [weak self, weak nwListener] state in
                Task { @MainActor in
                    guard let self, expectedGen == self.listenerGeneration,
                          nwListener === self.listener else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                        self.activePort = Int(clampedPort)
                        ConnectorSecurityPolicy.activeMCPServerPort = Int(clampedPort)
                        let scopeLabel = lanEnabled ? "LAN/Tailscale" : "127.0.0.1"
                        let fallbackNote = retryOffset > 0 ? " (port cadangan)" : ""
                        self.serverStatusText = "Aktif di \(scopeLabel):\(clampedPort)\(fallbackNote)"
                    case .failed(let err):
                        self.isListening = false
                        ConnectorSecurityPolicy.activeMCPServerPort = nil // Ronde 26
                        self.activePort = 0
                        if case .posix(let code) = err, code == .EADDRINUSE, retryOffset < 2,
                           self.currentConfig.enabled, !self.isPanicActive,
                           !self.isBackgroundSuspended {
                            self.startServer(port: port, retryOffset: retryOffset + 1)
                        } else {
                            self.serverStatusText = "Gagal: \(err.localizedDescription)"
                        }
                    case .cancelled:
                        self.isListening = false
                        ConnectorSecurityPolicy.activeMCPServerPort = nil // Ronde 26
                        self.activePort = 0
                        self.serverStatusText = "Nonaktif"
                    default:
                        break
                    }
                }
            }
            nwListener.newConnectionHandler = { [weak self] conn in
                self?.handleNewConnection(conn)
            }
            listener = nwListener
            nwListener.start(queue: networkQueue)
        } catch {
            if retryOffset < 2, currentConfig.enabled, !isPanicActive, !isBackgroundSuspended {
                startServer(port: port, retryOffset: retryOffset + 1)
            } else {
                isListening = false
                serverStatusText = "Gagal buka port: \(error.localizedDescription)"
            }
        }
    }

    private func stopServer() {
        listenerGeneration &+= 1
        listener?.cancel()
        listener = nil
        isListening = false
        // Ronde 26: port aktif dikosongkan agar policy konektor tidak
        // memakai port basi sesudah server berhenti.
        ConnectorSecurityPolicy.activeMCPServerPort = nil
        activePort = 0
        serverStatusText = "Nonaktif"
    }

    nonisolated private func handleNewConnection(_ connection: NWConnection) {
        let remoteDesc = "\(connection.endpoint)"
        let connectionId = UUID()
        guard connectionBox.tryAcquire(connectionId, cap: 16) else {
            connection.start(queue: networkQueue)
            sendHTTPResponse(conn: connection, response: HTTPResponsePayload(
                statusCode: 503, statusText: "Service Unavailable",
                contentType: "application/json", extraHeaders: [:],
                body: Data(#"{"error":"Terlalu banyak koneksi MCP bersamaan (maks 16)"}"#.utf8)))
            return
        }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                // RONDE56_MCP_PEER_GONE_TOMBSTONE: tandai mati DULU
                // sebelum abort, agar route yang belum mendaftarkan
                // approval/eksekusi tetap tertolak di dispatch.
                self?.connectionBox.markDead(connectionId)
                self?.connectionBox.release(connectionId)
                Task { @MainActor in self?.abortApprovals(connectionId: connectionId.uuidString) }
            default:
                break
            }
        }
        // RONDE56_MCP_PEER_GONE_TOMBSTONE: jalur tidak viable =
        // peer pergi walau state belum .failed/.cancelled.
        connection.viabilityUpdateHandler = { [weak self] viable in
            guard !viable else { return }
            self?.connectionBox.markDead(connectionId)
            Task { @MainActor in self?.abortApprovals(connectionId: connectionId.uuidString) }
        }
        connection.start(queue: networkQueue)
        // Timeout baca total 15 dtk sampai request di-route (approval sesudahnya bebas).
        networkQueue.asyncAfter(deadline: .now() + 15) { [weak self] in
            if self?.connectionBox.isUnrouted(connectionId) == true {
                connection.cancel()
            }
        }
        // RONDE56_MCP_ROUTED_DEADLINE: batas total ter-route 240 dtk
        // (antre approval 30 + approval 60 + eksekusi 120 + margin)
        // agar slot cap 16 bebas dari send/approval yang menggantung.
        networkQueue.asyncAfter(deadline: .now() + 240) { [weak self] in
            if self?.connectionBox.isActive(connectionId) == true {
                connection.cancel()
            }
        }
        readHTTPRequest(from: connection, accumulated: Data(), remoteDesc: remoteDesc,
                        connectionId: connectionId)
    }

    // MARK: - Parser HTTP/1.1 Defensif (Cap Header 16KB, Body 1MB, Chunked & Content-Length)

    private struct ParsedHTTPRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
        let remoteSource: String
        var connectionId: String = ""
    }

    private struct HTTPResponsePayload: Sendable {
        let statusCode: Int
        let statusText: String
        let contentType: String
        let extraHeaders: [String: String]
        let body: Data
    }

    nonisolated private func readHTTPRequest(from conn: NWConnection, accumulated: Data, remoteDesc: String,
                                             connectionId: UUID) {
        let maxHeaderBytes = 16 * 1024
        let maxBodyBytes = 1024 * 1024

        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if error != nil { conn.cancel(); return }

            var buffer = accumulated
            if let chunk { buffer.append(chunk) }

            let headerDelimiter = Data("\r\n\r\n".utf8)
            guard let delimRange = buffer.range(of: headerDelimiter) else {
                if buffer.count > maxHeaderBytes {
                    self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                        statusCode: 431, statusText: "Request Header Fields Too Large",
                        contentType: "application/json", extraHeaders: [:],
                        body: Data(#"{"error":"Header melebihi 16 KB"}"#.utf8)
                    ))
                    return
                }
                if isComplete {
                    conn.cancel()
                } else {
                    self.readHTTPRequest(from: conn, accumulated: buffer, remoteDesc: remoteDesc, connectionId: connectionId)
                }
                return
            }

            let headerData = buffer[..<delimRange.lowerBound]
            if headerData.count > maxHeaderBytes {
                self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                    statusCode: 431, statusText: "Request Header Fields Too Large",
                    contentType: "application/json", extraHeaders: [:],
                    body: Data(#"{"error":"Header terlalu besar"}"#.utf8)
                ))
                return
            }

            let headerStr = String(decoding: headerData, as: UTF8.self)
            let lines = headerStr.components(separatedBy: "\r\n")
            guard let reqLine = lines.first else { conn.cancel(); return }
            let reqParts = reqLine.split(separator: " ")
            guard reqParts.count >= 2 else { conn.cancel(); return }
            let method = String(reqParts[0]).uppercased()
            let rawTarget = String(reqParts[1])
            let cleanPath = rawTarget.split(separator: "?").first.map(String.init) ?? rawTarget

            if lines.count > 65 {
                self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                    statusCode: 431, statusText: "Request Header Fields Too Large",
                    contentType: "application/json", extraHeaders: [:],
                    body: Data(#"{"error":"Terlalu banyak baris header (maks 64)"}"#.utf8)))
                return
            }
            var headers: [String: String] = [:]
            var duplicateSensitive = false
            for line in lines.dropFirst() {
                if let colon = line.firstIndex(of: ":") {
                    let k = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                    let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if headers[k] != nil,
                       ["content-length", "transfer-encoding", "host"].contains(k) {
                        duplicateSensitive = true
                    }
                    headers[k] = v
                }
            }
            if duplicateSensitive {
                self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                    statusCode: 400, statusText: "Bad Request",
                    contentType: "application/json", extraHeaders: [:],
                    body: Data(#"{"error":"Header Content-Length/Transfer-Encoding/Host duplikat ditolak"}"#.utf8)))
                return
            }

            let bodyBuffer = Data(buffer[delimRange.upperBound...])
            if bodyBuffer.count > maxBodyBytes {
                self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                    statusCode: 413, statusText: "Payload Too Large",
                    contentType: "application/json", extraHeaders: [:],
                    body: Data(#"{"error":"Body melebihi 1 MB"}"#.utf8)
                ))
                return
            }

            let teRaw = headers["transfer-encoding"]?.lowercased().trimmingCharacters(in: .whitespaces)
            let isChunked = teRaw == "chunked"
            if teRaw != nil && (!isChunked || headers["content-length"] != nil) {
                self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                    statusCode: 400, statusText: "Bad Request",
                    contentType: "application/json", extraHeaders: [:],
                    body: Data(#"{"error":"Transfer-Encoding tidak valid atau bersama Content-Length"}"#.utf8)))
                return
            }
            if isChunked {
                switch Self.tryDecodeChunkedBody(bodyBuffer, maxBytes: maxBodyBytes) {
                case .invalid:
                    self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                        statusCode: 400, statusText: "Bad Request",
                        contentType: "application/json", extraHeaders: [:],
                        body: Data(#"{"error":"Chunked body tidak valid"}"#.utf8)))
                    return
                case .needMore:
                    if isComplete {
                        self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                            statusCode: 400, statusText: "Bad Request",
                            contentType: "application/json", extraHeaders: [:],
                            body: Data(#"{"error":"Chunked body terpotong"}"#.utf8)))
                    } else { self.readHTTPRequest(from: conn, accumulated: buffer, remoteDesc: remoteDesc, connectionId: connectionId) }
                    return
                case .tooLarge:
                    self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                        statusCode: 413, statusText: "Payload Too Large",
                        contentType: "application/json", extraHeaders: [:],
                        body: Data(#"{"error":"Chunked body melebihi 1 MB"}"#.utf8)
                    ))
                    return
                case .complete(let decodedBody):
                    var parsed = ParsedHTTPRequest(method: method, path: cleanPath,
                                                   headers: headers, body: decodedBody, remoteSource: "LAN:\(remoteDesc)")
                    parsed.connectionId = connectionId.uuidString
                    self.connectionBox.markRouted(connectionId)
                    Task { @MainActor in
                        let resp = await self.routeRequest(parsed)
                        self.sendHTTPResponse(conn: conn, response: resp)
                        self.connectionBox.clearDead(connectionId) // RONDE56_MCP_PEER_GONE_TOMBSTONE
                    }
                    return
                }
            } else {
                let clRaw = headers["content-length"]
                if let clRaw, clRaw.isEmpty || !clRaw.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                        statusCode: 400, statusText: "Bad Request",
                        contentType: "application/json", extraHeaders: [:],
                        body: Data(#"{"error":"Content-Length harus digit non-negatif"}"#.utf8)))
                    return
                }
                let contentLen = clRaw.flatMap(Int.init) ?? 0
                if contentLen > maxBodyBytes {
                    self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                        statusCode: 413, statusText: "Payload Too Large",
                        contentType: "application/json", extraHeaders: [:],
                        body: Data(#"{"error":"Content-Length melebihi 1 MB"}"#.utf8)
                    ))
                    return
                }
                if bodyBuffer.count < contentLen && !isComplete {
                    self.readHTTPRequest(from: conn, accumulated: buffer, remoteDesc: remoteDesc, connectionId: connectionId)
                    return
                }
                if bodyBuffer.count < contentLen {
                    self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                        statusCode: 400, statusText: "Bad Request",
                        contentType: "application/json", extraHeaders: [:],
                        body: Data(#"{"error":"Body terpotong sebelum Content-Length terpenuhi"}"#.utf8)))
                    return
                }
                let finalBody = bodyBuffer.prefix(contentLen)
                var parsed = ParsedHTTPRequest(method: method, path: cleanPath,
                                               headers: headers, body: Data(finalBody), remoteSource: "LAN:\(remoteDesc)")
                parsed.connectionId = connectionId.uuidString
                self.connectionBox.markRouted(connectionId)
                Task { @MainActor in
                    let resp = await self.routeRequest(parsed)
                    self.sendHTTPResponse(conn: conn, response: resp)
                    self.connectionBox.clearDead(connectionId) // RONDE56_MCP_PEER_GONE_TOMBSTONE
                }
            }
        }
    }

    private enum ChunkedDecodeState {
        case needMore
        case tooLarge
        case invalid
        case complete(Data)
    }

    nonisolated private static func tryDecodeChunkedBody(_ raw: Data, maxBytes: Int) -> ChunkedDecodeState {
        var out = Data()
        var cursor = raw.startIndex
        let crlf = Data("\r\n".utf8)

        while cursor < raw.endIndex {
            guard let lineEnd = raw.range(of: crlf, options: [], in: cursor..<raw.endIndex) else {
                return .needMore
            }
            let sizeLine = String(decoding: raw[cursor..<lineEnd.lowerBound], as: UTF8.self)
            let hexPart = sizeLine.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard (1...6).contains(hexPart.count),
                  hexPart.allSatisfy({ $0.isHexDigit }),
                  let chunkSize = Int(hexPart, radix: 16) else {
                return .invalid
            }
            let dataStart = lineEnd.upperBound
            if chunkSize == 0 {
                let rest = raw[dataStart...]
                if rest.count >= 2 {
                    return rest.prefix(2) == crlf ? .complete(out) : .invalid
                }
                return .needMore
            }
            if out.count + chunkSize > maxBytes {
                return .tooLarge
            }
            guard raw.distance(from: dataStart, to: raw.endIndex) >= chunkSize + 2 else {
                return .needMore
            }
            let dataEnd = raw.index(dataStart, offsetBy: chunkSize)
            guard raw[dataEnd..<raw.index(dataEnd, offsetBy: 2)] == crlf else {
                return .invalid
            }
            out.append(raw[dataStart..<dataEnd])
            cursor = raw.index(dataEnd, offsetBy: 2)
        }
        return .needMore
    }

    nonisolated private func sendHTTPResponse(conn: NWConnection, response: HTTPResponsePayload) {
        var headerLines = [
            "HTTP/1.1 \(response.statusCode) \(response.statusText)",
            "Content-Type: \(response.contentType)",
            "Content-Length: \(response.body.count)",
            "Connection: close",
            "Cache-Control: no-store",
        ]
        for (k, v) in response.extraHeaders {
            headerLines.append("\(k): \(v)")
        }
        let headStr = headerLines.joined(separator: "\r\n") + "\r\n\r\n"
        var fullData = Data(headStr.utf8)
        fullData.append(response.body)
        conn.send(content: fullData, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    // MARK: - HTTP & MCP Router (Dual-Era 2026-07-28 + Legacy 2025-11-25 + REST)

    private func routeRequest(_ req: ParsedHTTPRequest) async -> HTTPResponsePayload {
        // 1. Origin & Host Check (mencegah DNS rebinding / CSRF dari browser)
        if let origin = req.headers["origin"], !origin.isEmpty {
            if !isOriginAllowed(origin) {
                recordAudit(source: req.remoteSource, toolName: "ORIGIN_BLOCK",
                            argsPreview: origin, decision: "forbidden_origin", durationMs: 0)
                return jsonHTTP(403, "Forbidden", ["error": "Origin tidak diizinkan: \(origin)"])
            }
        }
        // Bind selalu loopback (lanEnabled=false): Host wajib ada di jalur langsung
        // dan harus persis loopback; jalur relay Host dievaluasi bila dikirim.
        let rawHostHeader = req.headers["host"]?.trimmingCharacters(in: .whitespaces) ?? ""
        if req.remoteSource.hasPrefix("LAN:"), rawHostHeader.isEmpty {
            return jsonHTTP(400, "Bad Request", ["error": "Header Host wajib ada."])
        }
        if !rawHostHeader.isEmpty {
            let hostOnly = Self.parseHostHeader(rawHostHeader)
            if hostOnly != "127.0.0.1" && hostOnly != "localhost" && hostOnly != "::1" {
                recordAudit(source: req.remoteSource, toolName: "HOST_REBIND_BLOCK",
                            argsPreview: rawHostHeader, decision: "forbidden_host", durationMs: 0)
                return jsonHTTP(403, "Forbidden", ["error": "Host header ditolak (proteksi DNS Rebinding): \(rawHostHeader)"])
            }
        }

        // 2. GET /health (tanpa data sensitif)
        if req.method == "GET" && req.path == "/health" {
            return jsonHTTP(200, "OK", ["ok": true])
        }

        // 3. Validasi Bearer Token 256-bit untuk semua endpoint selain /health
        let expectedToken = ensureToken()
        let authHeader = req.headers["authorization"] ?? ""
        let providedToken: String
        if authHeader.lowercased().hasPrefix("bearer ") {
            providedToken = String(authHeader.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        } else {
            providedToken = ""
        }
        guard Self.constantTimeEquals(providedToken, expectedToken) else {
            recordAudit(source: req.remoteSource, toolName: req.path,
                        argsPreview: "Token tidak valid / kosong", decision: "unauthorized", durationMs: 0)
            return jsonHTTP(401, "Unauthorized", ["error": "Bearer token tidak valid."])
        }

        // 4. Endpoint MCP (/mcp)
        if req.path == "/mcp" {
            if req.method != "POST" {
                return jsonHTTP(405, "Method Not Allowed", ["error": "Gunakan POST /mcp untuk Streamable HTTP MCP."])
            }
            return await handleMCPPost(req)
        }

        // 5. Endpoint REST (/api/v1/tools dan /api/v1/tools/{name})
        if req.path == "/api/v1/tools" && req.method == "GET" {
            let list = exposedToolSpecs().map { spec -> [String: Any] in
                [
                    "name": spec.name,
                    "description": spec.description,
                    "permission": permission(for: spec.name).rawValue,
                    "parameters": PayloadBuilder.jsonObject(spec.parametersJSON),
                ]
            }
            return jsonHTTP(200, "OK", ["ok": true, "tools": list])
        }

        if req.path.hasPrefix("/api/v1/tools/") && req.method == "POST" {
            let toolName = String(req.path.dropFirst("/api/v1/tools/".count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let argsStr = req.body.isEmpty ? "{}" : String(decoding: req.body, as: UTF8.self)
            let (out, isErr, httpCode) = await dispatchExposableTool(
                name: toolName, argumentsJSON: argsStr, source: req.remoteSource,
                connectionId: req.connectionId)
            return jsonHTTP(httpCode, httpCode == 200 ? "OK" : "Forbidden", [
                "ok": !isErr,
                "tool": toolName,
                "result": out,
                "isError": isErr,
            ])
        }

        return jsonHTTP(404, "Not Found", ["error": "Endpoint tidak ditemukan: \(req.method) \(req.path)"])
    }

    private func isOriginAllowed(_ origin: String) -> Bool {
        // Persis, bukan prefix: http://localhost.evil.com harus ditolak.
        if let comps = URLComponents(string: origin),
           let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
           comps.user == nil, comps.password == nil,
           let host = comps.host?.lowercased(),
           ["localhost", "127.0.0.1", "::1"].contains(host) {
            return true
        }
        let allowedList = currentConfig.allowedOrigins
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return allowedList.contains(origin.lowercased())
    }

    /// Parse Host header: "127.0.0.1:8765" -> 127.0.0.1, "[::1]:8765" -> ::1.
    nonisolated static func parseHostHeader(_ raw: String) -> String {
        let h = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if h.hasPrefix("[") {
            guard let close = h.firstIndex(of: "]") else { return "" }
            let inside = String(h[h.index(after: h.startIndex)..<close])
            let rest = String(h[h.index(after: close)...])
            if rest.isEmpty { return inside }
            if rest.hasPrefix(":"), let port = Int(rest.dropFirst()), (1...65535).contains(port) {
                return inside
            }
            return ""
        }
        let parts = h.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 1 { return h }
        if parts.count == 2, let port = Int(parts[1]), (1...65535).contains(port) {
            return String(parts[0])
        }
        return ""
    }

    private func handleMCPPost(_ req: ParsedHTTPRequest) async -> HTTPResponsePayload {
        guard let rawObj = try? CappedJSON.parseObject(with: req.body) else {
            return jsonHTTP(400, "Bad Request", [
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32700, "message": "Parse error: body bukan JSON valid."],
            ])
        }
        guard let rpc = rawObj as? [String: Any] else {
            // Batch array / bukan object: -32600, tidak dieksekusi sebagian.
            return jsonHTTP(400, "Bad Request", [
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32600, "message": "Invalid Request: batch/bukan object tidak didukung."],
            ])
        }

        // Ronde 18 (Carbon): method 1...128 byte; id hanya string
        // <=128 byte atau integer murni (bukan Bool/Double pecahan/
        // array/object). Id ilegal tidak pernah di-echo: -32600 id null.
        let rawID = rpc["id"]
        let hasID = rawID != nil && !(rawID is NSNull)
        guard rpc["jsonrpc"] as? String == "2.0",
              let method = rpc["method"] as? String,
              !method.isEmpty, method.utf8.count <= 128 else {
            return jsonHTTP(400, "Bad Request", [
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32600, "message": "Invalid Request: jsonrpc harus 2.0 dan method string 1...128 byte."],
            ])
        }
        if let rawID, !(rawID is NSNull) {
            let idOK: Bool
            if let s = rawID as? String {
                idOK = s.utf8.count <= 128
            } else if let num = rawID as? NSNumber {
                let d = num.doubleValue
                idOK = CFGetTypeID(num) != CFBooleanGetTypeID()
                    && d.isFinite && d.rounded() == d
                    && d >= -9_223_372_036_854_775_808.0
                    && d < 9_223_372_036_854_775_808.0
            } else {
                idOK = false
            }
            guard idOK else {
                return jsonHTTP(400, "Bad Request", [
                    "jsonrpc": "2.0",
                    "id": NSNull(),
                    "error": ["code": -32600, "message": "Invalid Request: id harus string <=128 byte atau integer."],
                ])
            }
        }
        let rpcID: Any = rawID ?? NSNull()
        let params = rpc["params"] as? [String: Any] ?? [:]
        if method.hasPrefix("notifications/"), hasID {
            return jsonHTTP(400, "Bad Request", [
                "jsonrpc": "2.0",
                "id": rpcID,
                "error": ["code": -32600, "message": "Invalid Request: notification tidak boleh membawa id."],
            ])
        }
        if method == "tools/call" {
            guard hasID else {
                return jsonHTTP(400, "Bad Request", [
                    "jsonrpc": "2.0",
                    "id": rpcID,
                    "error": ["code": -32600, "message": "Invalid Request: tools/call wajib id string/angka."],
                ])
            }
            if let rawArgs = params["arguments"], !(rawArgs is [String: Any]) {
                return jsonHTTP(200, "OK", [
                    "jsonrpc": "2.0",
                    "id": rpcID,
                    "error": ["code": -32602, "message": "Invalid params: arguments harus object JSON."],
                ])
            }
            let wantedTool = params["name"] as? String ?? ""
            if !allControllableMCPTools().contains(where: { $0.name == wantedTool }) {
                return jsonHTTP(200, "OK", [
                    "jsonrpc": "2.0",
                    "id": rpcID,
                    "error": ["code": -32602, "message": "Invalid params: tool tidak dikenal/diblokir: \(PersistenceStore.capUTF8(wantedTool, maxBytes: 64))"],
                ])
            }
        }

        // Validasi header MCP 2026-07-28 bila dikirim klien modern
        if let hdrMethod = req.headers["mcp-method"], !hdrMethod.isEmpty, hdrMethod != method {
            return jsonHTTP(400, "Bad Request", [
                "jsonrpc": "2.0",
                "id": rpcID,
                "error": ["code": -32020, "message": "Header Mcp-Method (\(PersistenceStore.capUTF8(hdrMethod, maxBytes: 64))) tidak cocok dengan body method (\(PersistenceStore.capUTF8(method, maxBytes: 64)))."],
            ])
        }
        if method == "tools/call",
           let hdrName = req.headers["mcp-name"], !hdrName.isEmpty {
            let bodyName = params["name"] as? String ?? ""
            if hdrName != bodyName {
                return jsonHTTP(400, "Bad Request", [
                    "jsonrpc": "2.0",
                    "id": rpcID,
                    "error": ["code": -32020, "message": "Header Mcp-Name (\(PersistenceStore.capUTF8(hdrName, maxBytes: 64))) tidak cocok dengan tool name (\(PersistenceStore.capUTF8(bodyName, maxBytes: 64)))."],
                ])
            }
        }

        // Notification (tanpa id) -> 202 Accepted
        if method == "notifications/initialized" || (!hasID && method.hasPrefix("notifications/")) {
            return HTTPResponsePayload(statusCode: 202, statusText: "Accepted",
                                       contentType: "application/json", extraHeaders: [:], body: Data())
        }

        switch method {
        case "server/discover":
            return jsonHTTP(200, "OK", [
                "jsonrpc": "2.0",
                "id": rpcID,
                "result": [
                    "protocolVersion": "2026-07-28",
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "BAYYBAYS-iOS-MCP", "version": "2.0.0"],
                ],
            ], extraHeaders: ["MCP-Protocol-Version": "2026-07-28"])

        case "initialize":
            let requestedProto = params["protocolVersion"] as? String ?? "2025-11-25"
            let negotiated = requestedProto == "2026-07-28" ? "2026-07-28" : "2025-11-25"
            return jsonHTTP(200, "OK", [
                "jsonrpc": "2.0",
                "id": rpcID,
                "result": [
                    "protocolVersion": negotiated,
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "BAYYBAYS-iOS-MCP", "version": "3.0.0"],
                    "instructions": "bays.Ai Agent di iPhone Bayu. Sebagian tool membutuhkan persetujuan langsung di layar iPhone.",
                ],
            ], extraHeaders: ["MCP-Protocol-Version": negotiated])

        case "ping":
            return jsonHTTP(200, "OK", [
                "jsonrpc": "2.0",
                "id": rpcID,
                "result": [String: Any](),
            ], extraHeaders: ["MCP-Protocol-Version": "2026-07-28"])

        case "tools/list":
            let mcpTools = exposedToolSpecs().map { spec -> [String: Any] in
                [
                    "name": spec.name,
                    "description": spec.description,
                    "inputSchema": PayloadBuilder.jsonObject(spec.parametersJSON),
                    "annotations": [
                        "readOnlyHint": !spec.isMutating,
                        "destructiveHint": spec.isMutating,
                    ],
                ]
            }
            return jsonHTTP(200, "OK", [
                "jsonrpc": "2.0",
                "id": rpcID,
                "result": ["tools": mcpTools],
            ], extraHeaders: ["MCP-Protocol-Version": "2026-07-28"])

        case "tools/call":
            let toolName = params["name"] as? String ?? ""
            let argsObj = params["arguments"] as? [String: Any] ?? [:]
            let argsData = (try? JSONSerialization.data(withJSONObject: argsObj)) ?? Data("{}".utf8)
            let argsJSON = String(decoding: argsData, as: UTF8.self)

            let (output, isErr, _) = await dispatchExposableTool(
                name: toolName, argumentsJSON: argsJSON, source: req.remoteSource,
                connectionId: req.connectionId)
            return jsonHTTP(200, "OK", [
                "jsonrpc": "2.0",
                "id": rpcID,
                "result": [
                    "content": [["type": "text", "text": output]],
                    "isError": isErr,
                ],
            ], extraHeaders: ["MCP-Protocol-Version": "2026-07-28"])

        default:
            return jsonHTTP(200, "OK", [
                "jsonrpc": "2.0",
                "id": rpcID,
                "error": ["code": -32601, "message": "Method tidak ditemukan: \(PersistenceStore.capUTF8(method, maxBytes: 64))"],
            ])
        }
    }

    // MARK: - Tool Filtering, 3-Tier Gate, Approval 60 Detik & Audit Log

    /// Daftar tool aman yang bisa diatur izinnya di MCP Server (Secret/Keychain tidak pernah masuk sini).
    func allControllableMCPTools() -> [ToolSpec] {
        let base = availableToolsProvider?() ?? LocalTools.all
        var result: [ToolSpec] = []
        let blockedNames: Set<String> = Self.hardBlockedTools
        for spec in base {
            if blockedNames.contains(spec.name) { continue }
            if spec.name == "memory" {
                // Di MCP Server hanya ekspos baca memori (memory_read), tidak boleh hapus memori diam-diam
                result.append(ToolSpec(
                    name: "memory_read",
                    label: "Baca memori (read-only)",
                    description: "Baca daftar memori jangka panjang user (read-only).",
                    parametersJSON: #"{"type":"object","properties":{}}"#,
                    isMutating: false
                ))
            } else {
                result.append(spec)
            }
        }
        return result
    }

    /// Tidak pernah diekspos ke MCP sama sekali.
    static let hardBlockedTools: Set<String> = [
        "connector_request", "mcp_call", "pc_exec", "vm_action", "vm_sandbox_exec",
        "shell_exec", "js_eval", "subagent_run", "pc_file", "gmail_pc",
    ]
    /// Hanya tool ini yang boleh dipromosikan user ke .allow; sisanya
    /// (app_control, http_request, clipboard, kontak, lokasi, file_write,
    /// custom JS, tool MCP hasil discovery, dst.) terkunci di .confirm
    /// walau konfigurasi tersimpan bilang .allow.
    static let allowEligibleTools: Set<String> = [
        "get_datetime", "app_knowledge", "agent_plan", "calculator",
        "web_fetch", "web_search", "file_list", "file_read", "memory_read",
        "device_info", "job_list", "browser_read_dom", "browser_snapshot",
        "browser_wait", "browser_find", "browser_scroll", "browser_screenshot",
        "pc_list", "pc_status", "vm_list", "benchmark_core6", "benchmark_apex12",
    ]

    func permission(for toolName: String) -> MCPToolPermission {
        if let explicit = currentConfig.toolPermissions[toolName] {
            if explicit == .allow && !Self.allowEligibleTools.contains(toolName) {
                return .confirm
            }
            return explicit
        }
        // Custom JS tools atau tool baru default-nya wajib Konfirmasi
        return .confirm
    }

    private func exposedToolSpecs() -> [ToolSpec] {
        allControllableMCPTools().filter { permission(for: $0.name) != .deny }
    }

    /// RONDE56_MCP_PEER_GONE_TOMBSTONE: true bila klien LAN koneksi
    /// ini sudah putus (tombstone), walau abort datang sebelum
    /// approval/eksekusi terdaftar. Id relay/bukan-UUID = false.
    private func peerGone56(_ connectionId: String) -> Bool {
        guard let uuid = UUID(uuidString: connectionId) else { return false }
        return connectionBox.isDead(uuid)
    }

    private func dispatchExposableTool(name: String, argumentsJSON: String, source: String,
                                       connectionId: String = "") async -> (String, Bool, Int) {
        let start = Date()
        let epochAtStart = tokenEpoch
        let allowedSpecs = allControllableMCPTools()
        guard allowedSpecs.contains(where: { $0.name == name }) else {
            recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                        decision: "blocked_unknown", durationMs: 0)
            return ("Tool '\(name)' tidak tersedia atau diblokir demi keamanan.", true, 403)
        }

        let perm = permission(for: name)
        if perm == .allow {
            // Token bucket .allow: burst 20, isi ulang 5/dtk.
            let now = Date()
            allowBucketTokens = min(20, allowBucketTokens + now.timeIntervalSince(allowBucketLastRefill) * 5)
            allowBucketLastRefill = now
            if allowBucketTokens < 1 {
                recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                            decision: "rate_limited", durationMs: 0)
                return ("RATE_LIMITED: terlalu banyak panggilan tool bebas.", true, 429)
            }
            allowBucketTokens -= 1
        }
        switch perm {
        case .deny:
            recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                        decision: "denied_policy", durationMs: 0)
            return ("Tool '\(name)' dilarang oleh kebijakan izin konektor di iPhone.", true, 403)

        case .confirm:
            // RONDE56_MCP_PEER_GONE_TOMBSTONE: jangan tampilkan
            // approval untuk klien yang sudah pergi.
            if peerGone56(connectionId) {
                recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                            decision: "client_gone", durationMs: 0)
                return ("CLIENT_GONE: klien MCP sudah putus sebelum approval.", true, 499)
            }
            let (approved, reason) = await requestUserApprovalWithTimeout(
                source: source, toolName: name, argumentsJSON: argumentsJSON,
                connectionId: connectionId)
            if !approved {
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                            decision: reason, durationMs: ms)
                let code = reason == "approval_queue_full" ? 429 : 403
                return ("Eksekusi tool '\(name)' tidak dijalankan (\(reason)).", true, code)
            }

        case .allow:
            break
        }

        // Cek ulang atomik sesudah approval, tanpa await di antaranya (anti-TOCTOU):
        // RONDE53_RELAY_GUARD: approval relay yang relay-nya sudah
        // putus/dimatikan tidak boleh tetap dieksekusi.
        guard currentConfig.enabled, !isPanicActive, !isBackgroundSuspended,
              !peerGone56(connectionId), // RONDE56_MCP_PEER_GONE_TOMBSTONE
              tokenEpoch == epochAtStart, permission(for: name) != .deny,
              source != "RELAY" || (currentConfig.relayEnabled && relayConnected) else {
            recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                        decision: "execution_aborted_state_changed", durationMs: 0)
            return ("EXECUTION_ABORTED_STATE_CHANGED: keadaan MCP berubah sebelum eksekusi.", true, 403)
        }
        guard activeToolExecutions < 4 else {
            return ("Terlalu banyak eksekusi tool MCP bersamaan (maks 4).", true, 429)
        }
        guard let executor = executeToolHandler else {
            return ("Executor tool belum siap.", true, 500)
        }

        let actualToolName: String
        let actualArgs: String
        if name == "memory_read" {
            actualToolName = "memory"
            actualArgs = #"{"action":"list"}"#
        } else {
            actualToolName = name
            actualArgs = argumentsJSON
        }

        // RONDE56_MCP_PEER_GONE_TOMBSTONE: cek terakhir tepat
        // sebelum slot eksekusi diambil.
        guard !peerGone56(connectionId) else {
            recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                        decision: "client_gone", durationMs: 0)
            return ("CLIENT_GONE: klien MCP sudah putus sebelum eksekusi.", true, 499)
        }
        activeToolExecutions += 1
        // RONDE43_TIMEOUT_ORPHAN: slot cap + entri registry TIDAK
        // dilepas saat timeout; executor yang mengabaikan cancellation
        // tetap terjangkau panic/disconnect dan cap 4 tidak ditembus.
        // Keduanya dilepas saat executor benar-benar selesai.
        let execID = UUID()
        let execTask = Task { await executor(actualToolName, actualArgs) }
        activeExecutionTasks[execID] = (connectionId, source, execTask)
        // Race timeout: executor yang mengabaikan cancellation tidak
        // boleh memegang slot selamanya; slot lepas via defer di atas.
        // RONDE56_MCP_EXEC_CANCEL_RESUME: cancel Task dispatch juga
        // membatalkan executor + me-resume race, bukan menunggu 120 dtk.
        let result: (String, Bool)? = await withTaskCancellationHandler {
            await withCheckedContinuation {
                (cont: CheckedContinuation<(String, Bool)?, Never>) in
                let box = MCPOnceBox(cont)
                self.execRaceResumes56[execID] = { box.resumeOnce(with: nil) }
                if Task.isCancelled {
                    self.cancelledExecIDs56.insert(execID)
                    box.resumeOnce(with: nil)
                }
                Task { box.resumeOnce(with: await execTask.value) }
                Task {
                    try? await Task.sleep(
                        nanoseconds: Self.toolExecutionTimeoutSeconds * 1_000_000_000)
                    box.resumeOnce(with: nil)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                execTask.cancel()
                self?.cancelledExecIDs56.insert(execID)
                self?.execRaceResumes56.removeValue(forKey: execID)?()
            }
        }
        execRaceResumes56.removeValue(forKey: execID)
        guard let (output, isErr) = result else {
            execTask.cancel()
            let wasCancelled56 = cancelledExecIDs56.remove(execID) != nil
            // RONDE43_TIMEOUT_ORPHAN: cleanup tertunda sampai executor
            // yatim selesai; registry/slot bertahan selama itu.
            Task { @MainActor [weak self] in
                _ = await execTask.value
                self?.activeExecutionTasks.removeValue(forKey: execID)
                if let self, self.activeToolExecutions > 0 {
                    self.activeToolExecutions -= 1
                }
            }
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            // RONDE56_MCP_EXEC_CANCEL_RESUME: cancel != timeout.
            if wasCancelled56 {
                recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                            decision: "mcp_exec_cancelled", durationMs: ms)
                return ("MCP_EXEC_CANCELLED: eksekusi tool '\(name)' dibatalkan.", true, 499)
            }
            recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                        decision: "tool_timeout", durationMs: ms)
            return ("MCP_TOOL_TIMEOUT: tool '\(name)' melewati batas \(Self.toolExecutionTimeoutSeconds) detik; eksekusi dibatalkan.", true, 504)
        }
        activeExecutionTasks.removeValue(forKey: execID)
        cancelledExecIDs56.remove(execID) // RONDE56_MCP_EXEC_CANCEL_RESUME
        activeToolExecutions -= 1 // RONDE43_TIMEOUT_ORPHAN
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                    decision: perm == .confirm ? "user_approved" : "auto_allowed", durationMs: ms)
        return (output, isErr, 200)
    }

    private func requestUserApprovalWithTimeout(source: String, toolName: String,
                                                argumentsJSON: String,
                                                connectionId: String) async -> (Bool, String) {
        // Cap total pending 8 (1 aktif + 7 antre); antre maks 30 dtk.
        if (isApprovalBusy ? 1 : 0) + approvalWaiters.count >= 8 {
            return (false, "approval_queue_full")
        }
        while isApprovalBusy {
            let waiterId = UUID()
            // RONDE56_MCP_APPROVAL_CANCEL_HANDLER: cancel Task
            // pemanggil mengeluarkan waiter dari antrean.
            let proceed = await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                approvalWaiters.append(ApprovalWaiter(id: waiterId, connectionId: connectionId,
                                                      continuation: cont))
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    guard let self,
                          let idx = self.approvalWaiters.firstIndex(where: { $0.id == waiterId })
                    else { return }
                    let timedOut = self.approvalWaiters.remove(at: idx)
                    timedOut.continuation.resume(returning: false)
                }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.abortApprovals(connectionId: connectionId)
                }
            }
            if !proceed { return (false, "approval_queue_timeout_or_aborted") }
            if !currentConfig.enabled || isPanicActive || isBackgroundSuspended {
                return (false, "mcp_disabled") // RONDE43_BG_CLEANUP
            }
        }
        isApprovalBusy = true
        defer {
            isApprovalBusy = false
            pendingApprovalConnectionId = ""
            if !approvalWaiters.isEmpty {
                let next = approvalWaiters.removeFirst()
                next.continuation.resume(returning: true)
            }
        }

        let item = MCPPendingApproval(source: source, toolName: toolName, argumentsJSON: argumentsJSON)
        pendingApproval = item
        pendingApprovalConnectionId = connectionId
        approvalCountdown = 60

        // RONDE56_MCP_APPROVAL_CANCEL_HANDLER: cancel Task pemanggil
        // menutup sheet approval aktif, bukan menunggu 60 dtk.
        let approved = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            self.approvalContinuation = cont
            self.approvalTimerTask?.cancel()
            self.approvalTimerTask = Task { @MainActor [weak self] in
                for remaining in stride(from: 60, through: 1, by: -1) {
                    if Task.isCancelled { return }
                    self?.approvalCountdown = remaining
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
                if !Task.isCancelled {
                    // Ronde 28 B4: timeout hanya menolak request-nya
                    // sendiri, tidak menyentuh pengganti yang lebih baru.
                    self?.resolvePendingApproval(false, requestID: item.id)
                }
            }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.abortApprovals(connectionId: connectionId)
            }
        }
        return (approved, approved ? "user_approved" : "user_denied_or_timeout")
    }

    /// Ronde 28 B4: persetujuan hanya sah untuk request yang dirender
    /// sheet; id tidak cocok dengan pending saat ini = diabaikan.
    func resolvePendingApproval(_ approved: Bool, requestID: UUID) {
        guard pendingApproval?.id == requestID else { return }
        approvalTimerTask?.cancel()
        approvalTimerTask = nil
        pendingApproval = nil
        if let cont = approvalContinuation {
            approvalContinuation = nil
            cont.resume(returning: approved)
        }
    }

    /// Pembatalan internal (panic/background/rotasi/disconnect): menolak
    /// pending yang ada SAAT pemanggilan, terikat id-nya.
    private func cancelCurrentApproval() {
        guard let current = pendingApproval else {
            approvalTimerTask?.cancel()
            approvalTimerTask = nil
            if let cont = approvalContinuation {
                approvalContinuation = nil
                cont.resume(returning: false)
            }
            return
        }
        resolvePendingApproval(false, requestID: current.id)
    }

    /// RONDE39_SAVE_BOOL: clear dipertahankan di memori; false =
    /// belum persisten, pemanggil wajib memberi tahu user.
    @discardableResult
    func clearAuditLogs() -> Bool {
        auditLogs.removeAll()
        return PersistenceStore.saveMCPAudit([])
    }

    /// RONDE39_RELOAD_ALL_RESTORE
    func reloadAuditAfterRestore() {
        auditLogs = PersistenceStore.loadMCPAudit()
    }

    private func recordAudit(source: String, toolName: String, argsPreview: String, decision: String, durationMs: Int) {
        let redacted = PrivacyGate.redactForDiagnosticExport(argsPreview)
        let cleanPreview = String(redacted.replacingOccurrences(of: "\n", with: " ").prefix(180))
        let entry = MCPAuditEntry(
            timestamp: Date(),
            source: source,
            toolName: toolName,
            argsPreview: cleanPreview,
            decision: decision,
            durationMs: durationMs
        )
        auditLogs.insert(entry, at: 0)
        if auditLogs.count > 300 {
            auditLogs.removeLast(auditLogs.count - 300)
        }
        PersistenceStore.saveMCPAudit(auditLogs)
    }

    private func jsonHTTP(_ code: Int, _ text: String, _ obj: [String: Any],
                          extraHeaders: [String: String] = [:]) -> HTTPResponsePayload {
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        return HTTPResponsePayload(statusCode: code, statusText: text,
                                   contentType: "application/json", extraHeaders: extraHeaders, body: data)
    }

    // MARK: - Outbound WebSocket Relay

    private func connectRelay(urlString: String) {
        disconnectRelay()
        relayGeneration &+= 1
        let expectedGen = relayGeneration
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "wss" else {
            // Fail-closed: ws:// plaintext ditolak, token inbound tidak pernah
            // dikirim ke relay sebagai kredensial transport.
            relayStatusText = "RELAY_TLS_REQUIRED: URL Relay harus wss://"
            return
        }
        // RONDE34_B1_MCP_RELAY_BUCKET_MATCH: hostname relay wajib
        // me-resolve sekelas bucket namanya (publik->publik,
        // .local/LAN->privat, .ts.net->CGNAT); nama publik yang
        // rebinding ke LAN/loopback ditolak sebelum dial.
        // Userinfo ditolak agar host asli tidak tersamar.
        guard let relayHost = url.host, !relayHost.isEmpty,
              url.user == nil, url.password == nil else {
            relayStatusText = "RELAY_RESOLVED_BUCKET_MISMATCH: host relay me-resolve ke kelas jaringan lain (rebinding?) — pakai nama .local/.ts.net untuk relay LAN/Tailscale"
            return
        }
        // RONDE53_DNS_ASYNC: getaddrinfo tidak lagi memblokir MainActor.
        relayStatusText = "Memeriksa DNS relay…"
        Task { @MainActor [weak self] in
            do {
                try await LocalTools.assertResolvedBucketMatches(host: relayHost)
            } catch {
                guard let self, expectedGen == self.relayGeneration else { return }
                self.relayStatusText = "RELAY_RESOLVED_BUCKET_MISMATCH: host relay me-resolve ke kelas jaringan lain (rebinding?) — pakai nama .local/.ts.net untuk relay LAN/Tailscale"
                return
            }
            guard let self, expectedGen == self.relayGeneration,
                  self.currentConfig.enabled, self.currentConfig.relayEnabled,
                  !self.isBackgroundSuspended else { return }
            self.beginRelaySocket53(url: url, trimmed: trimmed, expectedGen: expectedGen)
        }
    }

    private func beginRelaySocket53(url: URL, trimmed: String, expectedGen: UInt64) {
        var req = URLRequest(url: url)
        req.timeoutInterval = 30

        relayStatusText = "Menghubungkan ke relay…"
        let task = URLSession.shared.webSocketTask(with: req)
        relayTask = task
        task.resume()
        relayConnected = false
        relayStatusText = "Menunggu konfirmasi relay…"
        task.sendPing { [weak self] error in
            Task { @MainActor in
                guard let self, expectedGen == self.relayGeneration, error == nil else { return }
                self.relayConnected = true
                self.relayStatusText = "Terhubung ke relay"
            }
        }

        relayLoopTask = Task { [weak self] in
            await self?.runRelayLoop(task: task, urlString: trimmed, generation: expectedGen)
        }
        startRelayHeartbeat(task: task, generation: expectedGen)
    }

    /// RONDE36_A1_RELAY_HEARTBEAT: relay half-open (NAT drop/relay mati
    /// tanpa FIN) membuat receive() menggantung dan relayConnected
    /// bohong selamanya. Ping berkala 20 dtk + timeout callback 10 dtk;
    /// gagal = cancel task agar runRelayLoop throw dan reconnect jalan.
    /// JANGAN disconnectRelay() di sini: generation++ membatalkan
    /// reconnect itu.
    private func startRelayHeartbeat(task: URLSessionWebSocketTask,
                                     generation: UInt64) {
        relayPingTask?.cancel()
        relayPingTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled,
                  generation == relayGeneration, relayTask === task {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, generation == relayGeneration,
                      relayTask === task else { break }
                let alive = await withCheckedContinuation {
                    (cont: CheckedContinuation<Bool, Never>) in
                    let box = MCPOnceBox<Bool>(cont)
                    task.sendPing { box.resumeOnce(with: $0 == nil) }
                    Task {
                        try? await Task.sleep(nanoseconds: 10_000_000_000)
                        box.resumeOnce(with: false)
                    }
                }
                guard !Task.isCancelled, generation == relayGeneration,
                      relayTask === task else { break }
                if !alive {
                    relayConnected = false
                    relayStatusText = "Heartbeat relay terputus, mencoba sambung ulang…"
                    task.cancel(with: .goingAway, reason: nil)
                    break
                }
            }
        }
    }

    private func disconnectRelay() {
        relayGeneration &+= 1
        cancelActiveExecutions { _, source in source == "RELAY" }
        abortApprovalsWhere { $0.hasPrefix("relay:") } // RONDE53_RELAY_CONNECTION_ID
        // Ronde 29 B8a: in-flight generasi lama tidak akan pernah
        // selesai; buang agar reqId tidak terkunci selamanya.
        relaySeenReqIds = relaySeenReqIds.filter { $0.value.reply != nil }
        relayPingTask?.cancel()
        relayPingTask = nil
        relayLoopTask?.cancel()
        relayLoopTask = nil
        relayTask?.cancel(with: .goingAway, reason: nil)
        relayTask = nil
        relayConnected = false
        relayStatusText = "Nonaktif"
    }

    private func runRelayLoop(task: URLSessionWebSocketTask, urlString: String,
                              generation: UInt64) async {
        while !Task.isCancelled {
            do {
                let incoming = try await task.receive()
                if generation != relayGeneration { break }
                if !relayConnected {
                    relayConnected = true
                    relayStatusText = "Terhubung ke relay"
                }
                let rawText: String
                switch incoming {
                case .string(let s): rawText = s
                case .data(let d): rawText = String(decoding: d, as: UTF8.self)
                @unknown default: rawText = ""
                }
                if rawText.utf8.count > 1_048_576 {
                    recordAudit(source: "RELAY", toolName: "RELAY_FRAME_TOO_LARGE",
                                argsPreview: "\(rawText.utf8.count) byte",
                                decision: "rejected", durationMs: 0)
                    continue
                }
                guard let data = rawText.data(using: .utf8),
                      let obj = try? CappedJSON.parseObject(with: data) as? [String: Any] else { continue }

                if let reqId = obj["reqId"] as? String, !reqId.isEmpty {
                    // Mode 1: envelope HTTP tunnel. Header mulai dari kosong:
                    // kredensial client wajib datang di envelope, tidak diinjeksi lokal.
                    let method = (obj["method"] as? String ?? "POST").uppercased()
                    let path = obj["path"] as? String ?? "/mcp"
                    var hdrs: [String: String] = [:]
                    if let incomingHdrs = obj["headers"] as? [String: Any] {
                        for (k, v) in incomingHdrs { hdrs[k.lowercased()] = "\(v)" }
                    }
                    let bodyStr = obj["body"] as? String ?? "{}"
                    // Ronde 29 B8a: kunci dedupe (authFingerprint, reqId)
                    // + payloadHash sha256(method+path+body). reqId sama
                    // dari kredensial sama tetapi payload beda = konflik,
                    // bukan replay diam-diam.
                    let authFingerprint = Self.relaySHA256Hex(
                        (hdrs["authorization"] ?? "") + "|" + (hdrs["x-api-key"] ?? ""))
                    let payloadHash = Self.relaySHA256Hex(method + "\n" + path + "\n" + bodyStr)
                    let dedupeKey = RelayDedupeKey(authFingerprint: authFingerprint,
                                                   reqId: reqId)
                    let now = Date()
                    // Kedaluwarsa hanya completed; in-flight tidak di-evict.
                    relaySeenReqIds = relaySeenReqIds.filter {
                        $0.value.reply == nil
                            || now.timeIntervalSince($0.value.lastUsedAt) < 300
                    }
                    func sendRelayError(status: Int, code: Int, message: String) async {
                        let bodyObj: [String: Any] = [
                            "jsonrpc": "2.0", "id": NSNull(),
                            "error": ["code": code, "message": message],
                        ]
                        let bodyText = (try? JSONSerialization.data(withJSONObject: bodyObj))
                            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                        let envelope: [String: Any] = [
                            "reqId": reqId, "status": status,
                            "headers": ["Content-Type": "application/json"],
                            "body": bodyText,
                        ]
                        if let d = try? JSONSerialization.data(withJSONObject: envelope) {
                            try? await task.send(.string(String(decoding: d, as: UTF8.self)))
                        }
                    }
                    if reqId.utf8.count > Self.relayReqIdMaxBytes {
                        await sendRelayError(
                            status: 400, code: -32600,
                            message: "MCP_REQID_TOO_LONG: reqId melebihi relayReqIdMaxBytes=\(Self.relayReqIdMaxBytes) byte.")
                        continue
                    }
                    if var seen = relaySeenReqIds[dedupeKey] {
                        if seen.payloadHash != payloadHash {
                            await sendRelayError(
                                status: 400, code: -32600,
                                message: "MCP_REQID_PAYLOAD_CONFLICT: reqId sama dengan payload berbeda.")
                        } else if let cachedReply = seen.reply {
                            seen.lastUsedAt = now
                            relaySeenReqIds[dedupeKey] = seen
                            try? await task.send(.string(cachedReply))
                        } else {
                            let busy: [String: Any] = ["reqId": reqId, "status": 409,
                                "headers": ["Content-Type": "application/json"],
                                "body": "{\"error\":\"reqId duplikat sedang diproses\"}"]
                            if let d = try? JSONSerialization.data(withJSONObject: busy) {
                                try? await task.send(.string(String(decoding: d, as: UTF8.self)))
                            }
                        }
                        continue
                    }
                    // In-flight cap 32, tidak pernah di-evict; ke-33 ditolak.
                    let inFlightCount = relaySeenReqIds.values.filter { $0.reply == nil }.count
                    if inFlightCount >= Self.relayInFlightCap {
                        await sendRelayError(
                            status: 503, code: -32000,
                            message: "MCP_INFLIGHT_SATURATED: relay in-flight penuh (maks \(Self.relayInFlightCap)).")
                        continue
                    }
                    // Eviksi LRU hanya completed.
                    while relaySeenReqIds.count >= Self.relayCompletedCap,
                          let oldest = relaySeenReqIds
                            .filter({ $0.value.reply != nil })
                            .min(by: { $0.value.lastUsedAt < $1.value.lastUsedAt })?.key {
                        relaySeenReqIds.removeValue(forKey: oldest)
                    }
                    evictRelayDedupeOverByteCap()
                    relaySeenReqIds[dedupeKey] = RelayDedupeEntry(
                        payloadHash: payloadHash, lastUsedAt: now, reply: nil)
                    // RONDE43_DEDUPE_GENERATION: cap waktu insert agar
                    // dispatch generasi lama tidak menghapus entri
                    // in-flight generasi baru ber-key sama.
                    let insertedAt = now
                    relayDispatchActive += 1
                    // Dispatch di child task: approval 60 dtk tidak memblokir receive loop.
                    Task { [weak self] in
                        guard let self else { return }
                        let parsed = ParsedHTTPRequest(method: method, path: path, headers: hdrs,
                                                       body: Data(bodyStr.utf8), remoteSource: "RELAY",
                                                       connectionId: "relay:\(generation):\(reqId)")
                        let resp = await self.routeRequest(parsed)
                        self.relayDispatchActive -= 1
                        let replyObj: [String: Any] = [
                            "reqId": reqId,
                            "status": resp.statusCode,
                            "headers": ["Content-Type": resp.contentType],
                            "body": String(decoding: resp.body, as: UTF8.self),
                        ]
                        if let replyData = try? JSONSerialization.data(withJSONObject: replyObj) {
                            let replyText = String(decoding: replyData, as: UTF8.self)
                            if generation == self.relayGeneration {
                                self.relaySeenReqIds[dedupeKey] = RelayDedupeEntry(
                                    payloadHash: payloadHash, lastUsedAt: Date(),
                                    reply: replyText)
                                self.evictRelayDedupeOverByteCap()
                                try? await task.send(.string(replyText))
                            } else if self.relaySeenReqIds[dedupeKey]?.reply == nil,
                                      self.relaySeenReqIds[dedupeKey]?.lastUsedAt == insertedAt {
                                // RONDE43_DEDUPE_GENERATION
                                self.relaySeenReqIds.removeValue(forKey: dedupeKey)
                            }
                        }
                    }
                } else if obj["jsonrpc"] as? String == "2.0" {
                    // Mode 2 mentah ditolak fail-closed (melewati auth routeRequest).
                    recordAudit(source: "RELAY-WS", toolName: "RELAY_RAW_MODE_DISABLED",
                                argsPreview: obj["method"] as? String ?? "",
                                decision: "rejected", durationMs: 0)
                    let errObj: [String: Any] = [
                        "jsonrpc": "2.0",
                        "id": obj["id"] ?? NSNull(),
                        "error": ["code": -32000,
                                  "message": "RELAY_RAW_MODE_DISABLED: gunakan envelope reqId dengan kredensial client."],
                    ]
                    if let d = try? JSONSerialization.data(withJSONObject: errObj) {
                        try? await task.send(.string(String(decoding: d, as: UTF8.self)))
                    }
                }
            } catch {
                if Task.isCancelled || generation != relayGeneration { break }
                // RONDE53_RELAY_CONNECTION_ID: putus alami membatalkan
                // approval+eksekusi generasi ini sebelum reconnect.
                abortApprovalsWhere { $0.hasPrefix("relay:\(generation):") }
                relayConnected = false
                relayStatusText = "Terputus, mencoba sambung ulang…"
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if !Task.isCancelled, generation == relayGeneration,
                   currentConfig.enabled, currentConfig.relayEnabled, !isPanicActive,
                   !isBackgroundSuspended { // RONDE43_BG_CLEANUP
                    connectRelay(urlString: urlString)
                }
                break
            }
        }
    }

    // MARK: - Deteksi IP Lokal/Tailscale & Generator QR Pairing

    func refreshLocalAddresses() {
        var found: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            localAddresses = ["127.0.0.1"]
            return
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let interface = cur.pointee
            if let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                // en0 = Wi-Fi, utun* = Tailscale/VPN, bridge100 = Hotspot
                if name == "en0" || name.hasPrefix("utun") || name.hasPrefix("bridge") {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                   &hostname, socklen_t(hostname.count),
                                   nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: hostname)
                        if !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") {
                            let tag = name.hasPrefix("utun") ? "Tailscale/VPN" : "Wi-Fi"
                            found.append("\(ip) (\(tag))")
                        }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        localAddresses = found.isEmpty ? ["127.0.0.1 (Lokal)"] : found
    }

    func primaryEndpointURL(port: Int) -> String {
        // Bind nyata selalu 127.0.0.1 (LAN belum diaktifkan): endpoint/QR/config
        // tidak boleh mengiklankan IP LAN yang tidak dilayani.
        let effectivePort = isListening ? activePort : port
        return "http://127.0.0.1:\(effectivePort)/mcp"
    }

    func openCodeConfigJSON(config: MCPServerConfig) -> String {
        let url = (config.relayEnabled && !config.relayWebSocketURL.isEmpty)
            ? config.relayWebSocketURL
                .replacingOccurrences(of: "wss://", with: "https://")
                .replacingOccurrences(of: "ws://", with: "http://")
            : primaryEndpointURL(port: config.port)
        let tok = ensureToken()
        return """
        {
          "mcp": {
            "servers": {
              "bayybays-iphone": {
                "type": "remote",
                "url": "\(url)",
                "oauth": false,
                "headers": {
                  "Authorization": "Bearer \(tok)"
                }
              }
            }
          }
        }
        """
    }

    func claudeDesktopConfigJSON(config: MCPServerConfig) -> String {
        let url = primaryEndpointURL(port: config.port)
        let tok = ensureToken()
        return """
        {
          "mcpServers": {
            "bayybays-iphone": {
              "command": "npx",
              "args": [
                "-y",
                "mcp-remote",
                "\(url)",
                "--header",
                "Authorization: Bearer \(tok)"
              ]
            }
          }
        }
        """
    }

    func pairingQRImage(config: MCPServerConfig) -> UIImage? {
        let payload: [String: Any] = [
            "name": "BAYYBAYS-iOS-MCP",
            "url": primaryEndpointURL(port: config.port),
            "relay": config.relayWebSocketURL,
            "token": ensureToken(),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cgImg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImg)
    }
}

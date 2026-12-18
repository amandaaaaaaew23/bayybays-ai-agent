import Foundation
import Network
import Observation
import Security
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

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
    private var approvalWaiters: [CheckedContinuation<Void, Never>] = []
    private var isApprovalBusy = false

    // Outbound Relay
    private var relayTask: URLSessionWebSocketTask?
    private var relayLoopTask: Task<Void, Never>?
    private var currentConfig = MCPServerConfig()

    init() {
        auditLogs = PersistenceStore.loadMCPAudit()
        _ = ensureToken()
        refreshLocalAddresses()
    }

    // MARK: - Token 256-bit di Keychain & Constant-Time Compare

    func ensureToken() -> String {
        let existing = KeychainStore.load(account: Self.tokenKeychainAccount)
        if existing.count >= 32 { return existing }
        return rotateToken()
    }

    @discardableResult
    func rotateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        KeychainStore.save(hex, account: Self.tokenKeychainAccount)
        return hex
    }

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
        if isListening {
            listener?.cancel()
            listener = nil
            isListening = false
            serverStatusText = "Dijeda di background iOS (otomatis aktif saat kembali)"
        }
        if relayConnected {
            disconnectRelay()
            relayStatusText = "Dijeda di background"
        }
        updateKeepAwake(enabled: false)
    }

    func panicKillSwitch(rotateAuthToken: Bool = true) -> MCPServerConfig {
        stopServer()
        disconnectRelay()
        resolvePendingApproval(false)
        for waiter in approvalWaiters { waiter.resume() }
        approvalWaiters.removeAll()
        showOLEDDimmer = false
        updateKeepAwake(enabled: false)
        if rotateAuthToken {
            rotateToken()
        }
        var updated = currentConfig
        updated.enabled = false
        updated.relayEnabled = false
        currentConfig = updated
        recordAudit(source: "LOCAL-KILLSWITCH", toolName: "PANIC_KILL",
                    argsPreview: rotateAuthToken ? "Server dimatikan & token dirotasi" : "Server dimatikan",
                    decision: "killed", durationMs: 0)
        return updated
    }

    private func updateKeepAwake(enabled: Bool) {
        UIApplication.shared.isIdleTimerDisabled = enabled
        if !enabled { showOLEDDimmer = false }
    }

    // MARK: - NWListener HTTP/1.1 Server (Default Loopback 127.0.0.1 + Auto-Fallback Port)

    private func startServer(port: Int, retryOffset: Int = 0) {
        stopServer()
        let candidate = min(max(port + retryOffset, 1024), 65535)
        let clampedPort = UInt16(candidate)
        guard let nwPort = NWEndpoint.Port(rawValue: clampedPort) else {
            serverStatusText = "Port \(candidate) tidak valid"
            return
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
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
            nwListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                        self.activePort = Int(clampedPort)
                        let scopeLabel = lanEnabled ? "LAN/Tailscale" : "127.0.0.1"
                        let fallbackNote = retryOffset > 0 ? " (port cadangan)" : ""
                        self.serverStatusText = "Aktif di \(scopeLabel):\(clampedPort)\(fallbackNote)"
                    case .failed(let err):
                        self.isListening = false
                        if case .posix(let code) = err, code == .EADDRINUSE, retryOffset < 3 {
                            self.startServer(port: port, retryOffset: retryOffset + 1)
                        } else {
                            self.serverStatusText = "Gagal: \(err.localizedDescription)"
                        }
                    case .cancelled:
                        self.isListening = false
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
            if retryOffset < 3 {
                startServer(port: port, retryOffset: retryOffset + 1)
            } else {
                isListening = false
                serverStatusText = "Gagal buka port: \(error.localizedDescription)"
            }
        }
    }

    private func stopServer() {
        listener?.cancel()
        listener = nil
        isListening = false
        serverStatusText = "Nonaktif"
    }

    nonisolated private func handleNewConnection(_ connection: NWConnection) {
        let remoteDesc = "\(connection.endpoint)"
        connection.start(queue: networkQueue)
        readHTTPRequest(from: connection, accumulated: Data(), remoteDesc: remoteDesc)
    }

    // MARK: - Parser HTTP/1.1 Defensif (Cap Header 16KB, Body 1MB, Chunked & Content-Length)

    private struct ParsedHTTPRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
        let remoteSource: String
    }

    private struct HTTPResponsePayload: Sendable {
        let statusCode: Int
        let statusText: String
        let contentType: String
        let extraHeaders: [String: String]
        let body: Data
    }

    nonisolated private func readHTTPRequest(from conn: NWConnection, accumulated: Data, remoteDesc: String) {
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
                    self.readHTTPRequest(from: conn, accumulated: buffer, remoteDesc: remoteDesc)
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

            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                if let colon = line.firstIndex(of: ":") {
                    let k = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                    let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    headers[k] = v
                }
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

            let isChunked = headers["transfer-encoding"]?.lowercased().contains("chunked") == true
            if isChunked {
                switch Self.tryDecodeChunkedBody(bodyBuffer, maxBytes: maxBodyBytes) {
                case .needMore:
                    if isComplete { conn.cancel() }
                    else { self.readHTTPRequest(from: conn, accumulated: buffer, remoteDesc: remoteDesc) }
                    return
                case .tooLarge:
                    self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                        statusCode: 413, statusText: "Payload Too Large",
                        contentType: "application/json", extraHeaders: [:],
                        body: Data(#"{"error":"Chunked body melebihi 1 MB"}"#.utf8)
                    ))
                    return
                case .complete(let decodedBody):
                    let parsed = ParsedHTTPRequest(method: method, path: cleanPath,
                                                   headers: headers, body: decodedBody, remoteSource: "LAN:\(remoteDesc)")
                    Task { @MainActor in
                        let resp = await self.routeRequest(parsed)
                        self.sendHTTPResponse(conn: conn, response: resp)
                    }
                    return
                }
            } else {
                let contentLen = headers["content-length"].flatMap(Int.init) ?? 0
                if contentLen > maxBodyBytes {
                    self.sendHTTPResponse(conn: conn, response: HTTPResponsePayload(
                        statusCode: 413, statusText: "Payload Too Large",
                        contentType: "application/json", extraHeaders: [:],
                        body: Data(#"{"error":"Content-Length melebihi 1 MB"}"#.utf8)
                    ))
                    return
                }
                if bodyBuffer.count < contentLen && !isComplete {
                    self.readHTTPRequest(from: conn, accumulated: buffer, remoteDesc: remoteDesc)
                    return
                }
                let finalBody = bodyBuffer.prefix(contentLen)
                let parsed = ParsedHTTPRequest(method: method, path: cleanPath,
                                               headers: headers, body: Data(finalBody), remoteSource: "LAN:\(remoteDesc)")
                Task { @MainActor in
                    let resp = await self.routeRequest(parsed)
                    self.sendHTTPResponse(conn: conn, response: resp)
                }
            }
        }
    }

    private enum ChunkedDecodeState {
        case needMore
        case tooLarge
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
            guard let chunkSize = Int(hexPart, radix: 16), chunkSize >= 0 else {
                return .complete(out)
            }
            let dataStart = lineEnd.upperBound
            if chunkSize == 0 {
                return .complete(out)
            }
            if out.count + chunkSize > maxBytes {
                return .tooLarge
            }
            guard raw.distance(from: dataStart, to: raw.endIndex) >= chunkSize + 2 else {
                return .needMore
            }
            let dataEnd = raw.index(dataStart, offsetBy: chunkSize)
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
        if req.remoteSource.hasPrefix("LAN:"),
           let rawHostHeader = req.headers["host"], !rawHostHeader.isEmpty {
            let hostOnly = rawHostHeader.split(separator: ":").first.map(String.init)?.lowercased() ?? ""
            if !currentConfig.allowLANAccess {
                if hostOnly != "127.0.0.1" && hostOnly != "localhost" && hostOnly != "[::1]" {
                    recordAudit(source: req.remoteSource, toolName: "HOST_REBIND_BLOCK",
                                argsPreview: rawHostHeader, decision: "forbidden_host", durationMs: 0)
                    return jsonHTTP(403, "Forbidden", ["error": "Host header ditolak (proteksi DNS Rebinding): \(rawHostHeader)"])
                }
            }
        }

        // 2. GET /health (tanpa data sensitif)
        if req.method == "GET" && req.path == "/health" {
            let exposedCount = exposedToolSpecs().count
            return jsonHTTP(200, "OK", [
                "ok": true,
                "server": "BAYYBAYS-iOS-MCP",
                "version": "2.0.0",
                "mode": "foreground",
                "exposedTools": exposedCount,
            ])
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
                name: toolName, argumentsJSON: argsStr, source: req.remoteSource)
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
        let lower = origin.lowercased()
        if lower.hasPrefix("http://localhost") || lower.hasPrefix("http://127.0.0.1") ||
           lower.hasPrefix("https://localhost") || lower.hasPrefix("https://127.0.0.1") {
            return true
        }
        let allowedList = currentConfig.allowedOrigins
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return allowedList.contains(lower)
    }

    private func handleMCPPost(_ req: ParsedHTTPRequest) async -> HTTPResponsePayload {
        guard let rpc = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
            return jsonHTTP(400, "Bad Request", [
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32700, "message": "Parse error: body bukan JSON object valid."],
            ])
        }

        let rpcID: Any = rpc["id"] ?? NSNull()
        let hasID = rpc["id"] != nil
        let method = rpc["method"] as? String ?? ""
        let params = rpc["params"] as? [String: Any] ?? [:]

        // Validasi header MCP 2026-07-28 bila dikirim klien modern
        if let hdrMethod = req.headers["mcp-method"], !hdrMethod.isEmpty, hdrMethod != method {
            return jsonHTTP(400, "Bad Request", [
                "jsonrpc": "2.0",
                "id": rpcID,
                "error": ["code": -32020, "message": "Header Mcp-Method (\(hdrMethod)) tidak cocok dengan body method (\(method))."],
            ])
        }
        if method == "tools/call",
           let hdrName = req.headers["mcp-name"], !hdrName.isEmpty {
            let bodyName = params["name"] as? String ?? ""
            if hdrName != bodyName {
                return jsonHTTP(400, "Bad Request", [
                    "jsonrpc": "2.0",
                    "id": rpcID,
                    "error": ["code": -32020, "message": "Header Mcp-Name (\(hdrName)) tidak cocok dengan tool name (\(bodyName))."],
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
                name: toolName, argumentsJSON: argsJSON, source: req.remoteSource)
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
                "error": ["code": -32601, "message": "Method tidak ditemukan: \(method)"],
            ])
        }
    }

    // MARK: - Tool Filtering, 3-Tier Gate, Approval 60 Detik & Audit Log

    /// Daftar tool aman yang bisa diatur izinnya di MCP Server (Secret/Keychain tidak pernah masuk sini).
    func allControllableMCPTools() -> [ToolSpec] {
        let base = availableToolsProvider?() ?? LocalTools.all
        var result: [ToolSpec] = []
        let blockedNames: Set<String> = ["connector_request", "mcp_call", "pc_exec", "vm_action", "vm_sandbox_exec"]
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

    func permission(for toolName: String) -> MCPToolPermission {
        if let explicit = currentConfig.toolPermissions[toolName] {
            return explicit
        }
        // Custom JS tools atau tool baru default-nya wajib Konfirmasi
        return .confirm
    }

    private func exposedToolSpecs() -> [ToolSpec] {
        allControllableMCPTools().filter { permission(for: $0.name) != .deny }
    }

    private func dispatchExposableTool(name: String, argumentsJSON: String, source: String) async -> (String, Bool, Int) {
        let start = Date()
        let allowedSpecs = allControllableMCPTools()
        guard allowedSpecs.contains(where: { $0.name == name }) else {
            recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                        decision: "blocked_unknown", durationMs: 0)
            return ("Tool '\(name)' tidak tersedia atau diblokir demi keamanan.", true, 403)
        }

        let perm = permission(for: name)
        switch perm {
        case .deny:
            recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                        decision: "denied_policy", durationMs: 0)
            return ("Tool '\(name)' dilarang oleh kebijakan izin konektor di iPhone.", true, 403)

        case .confirm:
            let approved = await requestUserApprovalWithTimeout(
                source: source, toolName: name, argumentsJSON: argumentsJSON)
            if !approved {
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                            decision: "user_denied_or_timeout", durationMs: ms)
                return ("Eksekusi tool '\(name)' ditolak atau melewati batas waktu konfirmasi 60 detik di iPhone.", true, 403)
            }

        case .allow:
            break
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

        let (output, isErr) = await executor(actualToolName, actualArgs)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        recordAudit(source: source, toolName: name, argsPreview: argumentsJSON,
                    decision: perm == .confirm ? "user_approved" : "auto_allowed", durationMs: ms)
        return (output, isErr, 200)
    }

    private func requestUserApprovalWithTimeout(source: String, toolName: String, argumentsJSON: String) async -> Bool {
        // Antre satu per satu bila ada beberapa request bersamaan
        while isApprovalBusy {
            await withCheckedContinuation { (waitCont: CheckedContinuation<Void, Never>) in
                approvalWaiters.append(waitCont)
            }
            if !currentConfig.enabled { return false }
        }
        isApprovalBusy = true
        defer {
            isApprovalBusy = false
            if !approvalWaiters.isEmpty {
                let next = approvalWaiters.removeFirst()
                next.resume()
            }
        }

        let item = MCPPendingApproval(source: source, toolName: toolName, argumentsJSON: argumentsJSON)
        pendingApproval = item
        approvalCountdown = 60

        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            self.approvalContinuation = cont
            self.approvalTimerTask?.cancel()
            self.approvalTimerTask = Task { @MainActor [weak self] in
                for remaining in stride(from: 60, through: 1, by: -1) {
                    if Task.isCancelled { return }
                    self?.approvalCountdown = remaining
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
                if !Task.isCancelled {
                    self?.resolvePendingApproval(false)
                }
            }
        }
    }

    func resolvePendingApproval(_ approved: Bool) {
        approvalTimerTask?.cancel()
        approvalTimerTask = nil
        pendingApproval = nil
        if let cont = approvalContinuation {
            approvalContinuation = nil
            cont.resume(returning: approved)
        }
    }

    func clearAuditLogs() {
        auditLogs.removeAll()
        PersistenceStore.saveMCPAudit([])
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
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), (scheme == "wss" || scheme == "ws") else {
            relayStatusText = "URL Relay harus ws:// atau wss://"
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue("Bearer \(ensureToken())", forHTTPHeaderField: "Authorization")

        relayStatusText = "Menghubungkan ke relay…"
        let task = URLSession.shared.webSocketTask(with: req)
        relayTask = task
        task.resume()
        relayConnected = true
        relayStatusText = "Terhubung ke relay"

        relayLoopTask = Task { [weak self] in
            await self?.runRelayLoop(task: task, urlString: trimmed)
        }
    }

    private func disconnectRelay() {
        relayLoopTask?.cancel()
        relayLoopTask = nil
        relayTask?.cancel(with: .goingAway, reason: nil)
        relayTask = nil
        relayConnected = false
        relayStatusText = "Nonaktif"
    }

    private func runRelayLoop(task: URLSessionWebSocketTask, urlString: String) async {
        while !Task.isCancelled {
            do {
                let incoming = try await task.receive()
                let rawText: String
                switch incoming {
                case .string(let s): rawText = s
                case .data(let d): rawText = String(decoding: d, as: UTF8.self)
                @unknown default: rawText = ""
                }
                guard let data = rawText.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                // Mode 1: Envelope HTTP Tunnel { reqId, method, path, headers, body }
                if let reqId = obj["reqId"] as? String {
                    let method = (obj["method"] as? String ?? "POST").uppercased()
                    let path = obj["path"] as? String ?? "/mcp"
                    var hdrs: [String: String] = ["authorization": "Bearer \(ensureToken())"]
                    if let incomingHdrs = obj["headers"] as? [String: Any] {
                        for (k, v) in incomingHdrs { hdrs[k.lowercased()] = "\(v)" }
                    }
                    let bodyStr = obj["body"] as? String ?? "{}"
                    let parsed = ParsedHTTPRequest(method: method, path: path, headers: hdrs,
                                                   body: Data(bodyStr.utf8), remoteSource: "RELAY")
                    let resp = await routeRequest(parsed)
                    let replyObj: [String: Any] = [
                        "reqId": reqId,
                        "status": resp.statusCode,
                        "headers": ["Content-Type": resp.contentType],
                        "body": String(decoding: resp.body, as: UTF8.self),
                    ]
                    if let replyData = try? JSONSerialization.data(withJSONObject: replyObj) {
                        try? await task.send(.string(String(decoding: replyData, as: UTF8.self)))
                    }
                }
                // Mode 2: Envelope JSON-RPC MCP langsung di atas WebSocket
                else if obj["jsonrpc"] as? String == "2.0" {
                    let parsed = ParsedHTTPRequest(
                        method: "POST",
                        path: "/mcp",
                        headers: ["authorization": "Bearer \(ensureToken())"],
                        body: data,
                        remoteSource: "RELAY-WS"
                    )
                    let resp = await handleMCPPost(parsed)
                    if !resp.body.isEmpty {
                        try? await task.send(.string(String(decoding: resp.body, as: UTF8.self)))
                    }
                }
            } catch {
                if Task.isCancelled { break }
                relayConnected = false
                relayStatusText = "Terputus, mencoba sambung ulang…"
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if !Task.isCancelled && currentConfig.enabled && currentConfig.relayEnabled {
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
        let effectivePort = isListening ? activePort : port
        if !currentConfig.allowLANAccess {
            return "http://127.0.0.1:\(effectivePort)/mcp"
        }
        let firstIP = localAddresses.first?.split(separator: " ").first.map(String.init) ?? "127.0.0.1"
        return "http://\(firstIP):\(effectivePort)/mcp"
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

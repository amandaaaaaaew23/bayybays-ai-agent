import Foundation

// MARK: - Integration layer client (ronde152)
//
// Typed client untuk integration layer lokal (Python stdlib, bind
// 127.0.0.1:18787 di PC/VM; lihat ~/workspace/ronde152/integration).
// Protokol JSON versi 1: task_id + execution_id + context (trace/parent/
// conversation) diteruskan utuh, evidence bersama, permission gate,
// timeout/cancel/retry di sisi server, audit log tanpa isi prompt/token.
//
// Konfigurasi (belum ada UI pengaturan; fail-closed bila kosong):
// - UserDefaults "bays_integration_base_url": mis. "http://127.0.0.1:18787"
//   (simulator) atau URL tunnel/forwarder milik operator ke loopback PC.
//   Server TIDAK pernah bind non-loopback, jadi iPhone fisik wajib lewat
//   forwarder yang operator kendalikan sendiri.
// - Keychain account "integration-layer-token": salinan token dari file
//   <data-dir>/token di PC (0600). Token tidak pernah dilog/ditampilkan.

struct IntegrationContext: Codable, Equatable {
    var traceID: String = ""
    var parentTaskID: String = ""
    var conversationID: String = ""
    var locale: String = "id-ID"
    var origin: String = "bays"

    enum CodingKeys: String, CodingKey {
        case traceID = "trace_id"
        case parentTaskID = "parent_task_id"
        case conversationID = "conversation_id"
        case locale, origin
    }
}

struct IntegrationRetryPolicy: Codable, Equatable {
    var maxAttempts: Int = 1
    var backoffMs: Int = 250

    enum CodingKeys: String, CodingKey {
        case maxAttempts = "max_attempts"
        case backoffMs = "backoff_ms"
    }
}

struct IntegrationTaskRequest: Encodable {
    var version: Int = 1
    var taskID: String = ""
    var idempotencyKey: String = ""
    var adapter: String            // local | hermes | deepseek
    var operation: String = "chat"
    var prompt: String
    var context: IntegrationContext = IntegrationContext()
    var permissions: [String] = []
    var timeoutMs: Int = 60_000
    var retry: IntegrationRetryPolicy = IntegrationRetryPolicy()
    var evidenceRefs: [String] = []

    enum CodingKeys: String, CodingKey {
        case version
        case taskID = "task_id"
        case idempotencyKey = "idempotency_key"
        case adapter, operation, prompt, context, permissions
        case timeoutMs = "timeout_ms"
        case retry
        case evidenceRefs = "evidence_refs"
    }
}

struct IntegrationEvidence: Decodable, Equatable {
    var evidenceID: String
    var taskID: String
    var executionID: String
    var traceID: String
    var kind: String
    var source: String
    var title: String
    var content: String
    var uri: String
    var sha256: String
    var createdAtMs: Int

    enum CodingKeys: String, CodingKey {
        case evidenceID = "evidence_id"
        case taskID = "task_id"
        case executionID = "execution_id"
        case traceID = "trace_id"
        case kind, source, title, content, uri, sha256
        case createdAtMs = "created_at_ms"
    }
}

struct IntegrationErrorBody: Decodable, Equatable {
    var code: String
    var message: String
    var retryable: Bool
}

struct IntegrationResult: Decodable, Equatable {
    var text: String
    var evidenceIDs: [String]?

    enum CodingKeys: String, CodingKey {
        case text
        case evidenceIDs = "evidence_ids"
    }
}

struct IntegrationTiming: Decodable, Equatable {
    var createdAtMs: Int
    var startedAtMs: Int?
    var finishedAtMs: Int?
    var durationMs: Int?

    enum CodingKeys: String, CodingKey {
        case createdAtMs = "created_at_ms"
        case startedAtMs = "started_at_ms"
        case finishedAtMs = "finished_at_ms"
        case durationMs = "duration_ms"
    }
}

struct IntegrationTaskRecord: Decodable, Equatable {
    var version: Int
    var taskID: String
    var executionID: String
    var adapter: String
    var operation: String
    /// queued|running|succeeded|failed|cancelled|timed_out|
    /// blocked_permission|adapter_unavailable|interrupted
    var status: String
    var attempt: Int
    var context: IntegrationContext
    var result: IntegrationResult?
    var error: IntegrationErrorBody?
    var timing: IntegrationTiming
    var evidence: [IntegrationEvidence]?

    enum CodingKeys: String, CodingKey {
        case version
        case taskID = "task_id"
        case executionID = "execution_id"
        case adapter, operation, status, attempt, context, result, error
        case timing, evidence
    }

    var isTerminal: Bool { status != "queued" && status != "running" }
    var isError: Bool { isTerminal && status != "succeeded" }
}

struct IntegrationMemoryEntry: Codable, Equatable {
    var id: String
    var text: String
    var tags: [String] = []
    var origin: String = "bays"
    var updatedAtMs: Int
    var deleted: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, text, tags, origin
        case updatedAtMs = "updated_at_ms"
        case deleted
    }
}

enum IntegrationClientError: Error, Equatable {
    case notConfigured
    case http(status: Int, code: String, message: String)
    case transport(String)
    case decode(String)

    var message: String {
        switch self {
        case .notConfigured:
            return "INTEGRATION_NOT_CONFIGURED: base URL/token integration "
                + "layer belum diisi (UserDefaults bays_integration_base_url "
                + "+ Keychain integration-layer-token); tidak dijalankan."
        case .http(let status, let code, let message):
            return "INTEGRATION_HTTP_\(status) \(code): \(message)"
        case .transport(let detail):
            return "INTEGRATION_TRANSPORT: \(detail)"
        case .decode(let detail):
            return "INTEGRATION_DECODE: \(detail)"
        }
    }
}

final class IntegrationLayerClient {
    static let baseURLDefaultsKey = "bays_integration_base_url"
    static let tokenKeychainAccount = "integration-layer-token"

    private let baseURL: URL
    private let token: String
    private let session: URLSession

    init(baseURL: URL, token: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
    }

    /// nil bila belum dikonfigurasi (fail-closed, bukan tebakan alamat).
    static func fromStoredConfiguration() -> IntegrationLayerClient? {
        let raw = UserDefaults.standard
            .string(forKey: baseURLDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty, let url = URL(string: raw),
              url.scheme == "https"
                || (url.scheme == "http"
                    && ["127.0.0.1", "localhost", "::1"]
                        .contains(url.host ?? "")) else {
            return nil
        }
        let token = KeychainStore
            .loadStatus(account: tokenKeychainAccount).value ?? ""
        guard !token.isEmpty else { return nil }
        return IntegrationLayerClient(baseURL: url, token: token)
    }

    func submit(_ request: IntegrationTaskRequest) async throws
        -> IntegrationTaskRecord {
        try await call(method: "POST", path: "v1/tasks", body: request)
    }

    func record(id: String) async throws -> IntegrationTaskRecord {
        try await call(method: "GET", path: "v1/tasks/\(id)",
                       body: EmptyBody?.none)
    }

    func cancel(id: String) async throws -> IntegrationTaskRecord {
        try await call(method: "POST", path: "v1/tasks/\(id)/cancel",
                       body: EmptyBody())
    }

    func retry(executionID: String) async throws -> IntegrationTaskRecord {
        try await call(method: "POST",
                       path: "v1/tasks/\(executionID)/retry",
                       body: EmptyBody())
    }

    /// Submit lalu polling sampai terminal / deadline lokal habis.
    /// Deadline lokal = timeout server + margin; status server tetap
    /// sumber kebenaran (timed_out/cancelled tidak ditebak di klien).
    func runAndWait(_ request: IntegrationTaskRequest) async throws
        -> IntegrationTaskRecord {
        var record = try await submit(request)
        let deadline = Date().addingTimeInterval(
            Double(request.timeoutMs) / 1000.0 + 30.0)
        while !record.isTerminal {
            if Task.isCancelled {
                _ = try? await cancel(id: record.executionID)
                throw IntegrationClientError.transport("dibatalkan pemanggil")
            }
            if Date() > deadline {
                return record
            }
            try await Task.sleep(nanoseconds: 300_000_000)
            record = try await self.record(id: record.executionID)
        }
        return record
    }

    private struct EmptyBody: Encodable {}
    private struct ErrorEnvelope: Decodable {
        var error: IntegrationErrorBody
    }

    private func call<T: Decodable, B: Encodable>(
        method: String, path: String, body: B?
    ) async throws -> T {
        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = 35
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpBody = try JSONEncoder().encode(body)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw IntegrationClientError.transport(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !(200...299).contains(status) {
            if let envelope = try? CappedJSON.decode(ErrorEnvelope.self, from: data) {
                throw IntegrationClientError.http(
                    status: status, code: envelope.error.code,
                    message: envelope.error.message)
            }
            throw IntegrationClientError.http(
                status: status, code: "HTTP",
                message: "respons bukan envelope error integration")
        }
        do {
            return try CappedJSON.decode(T.self, from: data)
        } catch {
            throw IntegrationClientError.decode(error.localizedDescription)
        }
    }
}

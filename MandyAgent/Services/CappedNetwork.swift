import Foundation

/// Ronde 12: fetch jaringan ber-cap byte (anti-OOM respons raksasa).
///
/// Sebelumnya banyak jalur memakai `URLSession.shared.data(for:)` yang
/// memuat SELURUH respons ke RAM sebelum kode sempat memotongnya
/// (`data.prefix(...)` sesudah unduh tidak menolong). Helper ini memakai
/// delegate data task: byte diterima per chunk, akumulasi berhenti di cap,
/// task dibatalkan begitu cap terlampaui — memori terikat cap, bukan
/// ukuran respons server.
///
/// Dua mode:
/// - strict (`data(for:maxBytes:)`): respons > cap = throw
///   `RESPONSE_TOO_LARGE` (untuk JSON yang rusak bila dipotong).
/// - truncating (`truncatedData(for:maxBytes:)`): kembalikan prefix
///   sebesar cap (untuk jalur yang memang memotong: fetch tool, XHR
///   userscript, probe health, unduh userscript).
///
/// Sesi dibuat per request dengan konfigurasi `.default` (cookie/cache
/// storage bersama tetap sama seperti `URLSession.shared`), lalu
/// di-invalidate sesudah selesai. Timeout tetap milik `URLRequest`
/// pemanggil; helper ini tidak mengubahnya.
enum CappedNetwork {
    /// RONDE33_C2_CAPPEDNETWORK_HOST_POLICY: kebijakan DNS host awal +
    /// tiap hop redirect. .any = perilaku lama (pemanggil lama utuh).
    enum HostPolicy { case publicOnly, bucketMatch, any }
    // Cap per kelas jalur (byte). Longgar untuk pemakaian normal,
    // cukup kecil untuk mencegah OOM di iPhone.
    static let llmResponseMaxBytes = 16 * 1024 * 1024        // singleRequest non-stream
    static let llmStreamMaxBytes = 32 * 1024 * 1024          // total stream SSE
    static let llmStreamLineMaxBytes = 2 * 1024 * 1024       // satu baris SSE (data: JSON)
    static let modelsMaxBytes = 4 * 1024 * 1024              // GET /models, katalog gratis
    static let probeMaxBytes = 256 * 1024                    // health probe (body dibuang)
    static let pcJSONMaxBytes = 16 * 1024 * 1024             // PC sendJSON (termasuk base64 download/screenshot)
    static let pcStatusMaxBytes = 2 * 1024 * 1024            // PC /status
    static let voiceJSONMaxBytes = 2 * 1024 * 1024           // transkripsi STT
    static let voiceAudioMaxBytes = 16 * 1024 * 1024         // TTS (JSON base64 / audio mentah)
    static let browserXHRMaxBytes = 512 * 1024               // GM_xmlhttpRequest (prefix lama)
    static let browserRPCMaxBytes = 4 * 1024 * 1024          // JSON-RPC Web3 read
    static let userscriptMaxBytes = 512 * 1024               // installer userscript (prefix lama)
    static let googleJSONMaxBytes = 4 * 1024 * 1024          // token/profil/Drive list
    static let googleSmallMaxBytes = 1 * 1024 * 1024         // respons upload/delete Drive
    static let driveDownloadMaxBytes = 64 * 1024 * 1024      // file restore (sqlite/media bisa besar)

    static func tooLargeError(maxBytes: Int) -> NSError {
        NSError(domain: "bays.network", code: 413,
                userInfo: [NSLocalizedDescriptionKey:
                    "RESPONSE_TOO_LARGE: respons jaringan melebihi cap \(maxBytes / 1024)KB, dibatalkan demi keamanan memori."])
    }

    /// Mode strict: throw bila respons melebihi `maxBytes`.
    static func data(for req: URLRequest, maxBytes: Int,
                     maxRedirectHops: Int? = nil,
                     hostPolicy: HostPolicy = .any) async throws -> (Data, URLResponse) {
        try await run(req: req, maxBytes: max(1, maxBytes), truncating: false,
                      maxRedirectHops: maxRedirectHops, hostPolicy: hostPolicy)
    }

    /// Mode truncating: kembalikan prefix `maxBytes` pertama.
    static func truncatedData(for req: URLRequest, maxBytes: Int,
                              blockPrivateRedirects: Bool = false,
                              maxRedirectHops: Int? = nil,
                              hostPolicy: HostPolicy = .any) async throws -> (Data, URLResponse) {
        try await run(req: req, maxBytes: max(1, maxBytes), truncating: true,
                      blockPrivateRedirects: blockPrivateRedirects,
                      maxRedirectHops: maxRedirectHops, hostPolicy: hostPolicy)
    }


    /// Ronde 13: baris stream ber-cap per baris + total.
    ///
    /// Properti lines AsyncBytes membuffer satu baris UTUH sebelum
    /// menyerahkannya, jadi cap total sesudah baris diterima tidak
    /// menolong melawan satu baris SSE raksasa tanpa newline (server
    /// nakal bisa memaksa alokasi tak terbatas). Helper ini membaca
    /// byte demi byte, berhenti tepat di cap, dan membatalkan task
    /// produsen saat konsumen berhenti (break/[DONE]/cancel).
    /// - strict (`truncateOnCap == false`): cap terlampaui = throw
    ///   `RESPONSE_TOO_LARGE`.
    /// - truncating: baris parsial terakhir diserahkan lalu stream
    ///   selesai normal (jalur body error HTTP, supaya status HTTP
    ///   tidak tertutup error cap).
    static func cappedLines(bytes: URLSession.AsyncBytes,
                            maxLineBytes: Int, maxTotalBytes: Int,
                            truncateOnCap: Bool = false) -> AsyncThrowingStream<String, Error> {
        let lineCap = max(1, maxLineBytes)
        let totalCap = max(1, maxTotalBytes)
        return AsyncThrowingStream { continuation in
            let task = Task {
                var line = Data()
                line.reserveCapacity(min(lineCap, 64 * 1024))
                var total = 0
                do {
                    for try await byte in bytes {
                        total += 1
                        if total > totalCap {
                            if truncateOnCap {
                                if !line.isEmpty {
                                    continuation.yield(String(decoding: line, as: UTF8.self))
                                }
                                continuation.finish()
                            } else {
                                continuation.finish(throwing: tooLargeError(maxBytes: totalCap))
                            }
                            return
                        }
                        if byte == 10 { // \n
                            continuation.yield(String(decoding: line, as: UTF8.self))
                            line.removeAll(keepingCapacity: true)
                        } else if byte != 13 { // abaikan \r (CRLF)
                            line.append(byte)
                            if line.count > lineCap {
                                if truncateOnCap {
                                    continuation.yield(String(decoding: line.prefix(lineCap), as: UTF8.self))
                                    continuation.finish()
                                } else {
                                    continuation.finish(throwing: tooLargeError(maxBytes: lineCap))
                                }
                                return
                            }
                        }
                    }
                    if !line.isEmpty {
                        continuation.yield(String(decoding: line, as: UTF8.self))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func run(req: URLRequest, maxBytes: Int,
                            truncating: Bool,
                            blockPrivateRedirects: Bool = false,
                            maxRedirectHops: Int? = nil,
                            hostPolicy: HostPolicy = .any) async throws -> (Data, URLResponse) {
        // RONDE33_C2_CAPPEDNETWORK_HOST_POLICY: preflight DNS sebelum
        // task dibuat/resume; gagal = throw, request tidak pernah keluar.
        if hostPolicy != .any {
            guard let host = req.url?.host, !host.isEmpty else {
                throw NSError(domain: "bays.dns", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "DNS_SSRF_BLOCKED: URL tanpa host ditolak hostPolicy."])
            }
            switch hostPolicy {
            case .publicOnly: try await LocalTools.assertHostResolvesPublic(host)
            case .bucketMatch: try await LocalTools.assertResolvedBucketMatches(host: host)
            case .any: break
            }
        }
        let box = CappedTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Data, URLResponse), Error>) in
                let delegate = CappedDataDelegate(
                    maxBytes: maxBytes, truncating: truncating,
                    blockPrivateRedirects: blockPrivateRedirects,
                    maxRedirectHops: maxRedirectHops,
                    hostPolicy: hostPolicy,
                    originalHost: req.url?.host) { result in
                    cont.resume(with: result)
                }
                // RONDE55_RESOURCE_DEADLINE: timeoutInterval request
                // hanya idle antar-byte; server slow-drip 1 byte berkala
                // menggantung tanpa batas. Deadline total sumber dibatasi
                // 6x timeout request, lantai 120 dtk, langit 900 dtk.
                let config55 = URLSessionConfiguration.default
                let idle55 = req.timeoutInterval > 0 ? req.timeoutInterval : 60
                config55.timeoutIntervalForResource = min(max(idle55 * 6, 120), 900)
                let session = URLSession(configuration: config55, delegate: delegate, delegateQueue: nil)
                delegate.session = session
                let task = session.dataTask(with: req)
                box.attach(task)
                if box.isCancelled {
                    task.cancel()
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// Kotak task untuk pembatalan dari luar (Task cancellation Swift).
private final class CappedTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private(set) var isCancelled = false

    func attach(_ task: URLSessionDataTask) {
        lock.lock(); defer { lock.unlock() }
        self.task = task
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}

private final class CappedDataDelegate: NSObject, URLSessionDataDelegate {
    private let maxBytes: Int
    private let truncating: Bool
    private let blockPrivateRedirects: Bool
    private let maxRedirectHops: Int?
    private let hostPolicy: CappedNetwork.HostPolicy
    private let originalHost: String?
    private var redirectHops = 0
    private let finish: (Result<(Data, URLResponse), Error>) -> Void
    var session: URLSession?

    private var buffer = Data()
    private var response: URLResponse?
    private var finished = false

    init(maxBytes: Int, truncating: Bool,
         blockPrivateRedirects: Bool = false,
         maxRedirectHops: Int? = nil,
         hostPolicy: CappedNetwork.HostPolicy = .any,
         originalHost: String? = nil,
         finish: @escaping (Result<(Data, URLResponse), Error>) -> Void) {
        self.maxBytes = maxBytes
        self.truncating = truncating
        self.blockPrivateRedirects = blockPrivateRedirects
        self.maxRedirectHops = maxRedirectHops
        self.hostPolicy = hostPolicy
        self.originalHost = originalHost
        self.finish = finish
    }

    /// Ronde 20: redirect ke host privat/LAN/loopback ditolak bila
    /// pemanggil meminta (curl mini-shell); respons 3xx diteruskan
    /// apa adanya, body tujuan privat tidak pernah diambil.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if blockPrivateRedirects,
           let host = request.url?.host,
           LocalTools.isPrivateHost(host) {
            completionHandler(nil)
            return
        }
        // RONDE33_C2_CAPPEDNETWORK_HOST_POLICY: cek DNS sync per hop
        // (delegate queue background, getaddrinfo sync di sini aman).
        // bucketMatch: bucket host tujuan wajib sama bucket host awal
        // DAN resolusinya sekelas bucket itu (publik->nama LAN ditolak
        // walau nama LAN itu konsisten privat).
        if hostPolicy != .any {
            guard let host = request.url?.host, !host.isEmpty else {
                completionHandler(nil)
                return
            }
            let ok: Bool
            switch hostPolicy {
            case .publicOnly:
                ok = LocalTools.hostResolvesPublicSync(host)
            case .bucketMatch:
                ok = ModelEndpointPolicy.classifyHost(host)
                        == ModelEndpointPolicy.classifyHost(originalHost ?? host)
                    && LocalTools.resolvedBucketMatchesSync(host: host)
            case .any:
                ok = true
            }
            if !ok {
                completionHandler(nil) // DNS_SSRF_BLOCKED per hop
                return
            }
        }
        // Ronde 22: redirect LLM same-origin saja, maks maxRedirectHops.
        if let maxRedirectHops {
            redirectHops += 1
            let from = response.url, to = request.url
            guard redirectHops <= maxRedirectHops,
                  from?.scheme?.lowercased() == to?.scheme?.lowercased(),
                  from?.host?.lowercased() == to?.host?.lowercased(),
                  (from?.port ?? (from?.scheme == "https" ? 443 : 80))
                    == (to?.port ?? (to?.scheme == "https" ? 443 : 80))
            else {
                completionHandler(nil) // ENDPOINT_REDIRECT_BLOCKED
                return
            }
        }
        completionHandler(request)
    }

    private func complete(_ result: Result<(Data, URLResponse), Error>) {
        guard !finished else { return }
        finished = true
        session?.finishTasksAndInvalidate()
        session = nil
        finish(result)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response
        // Content-Length jujur yang sudah > cap: strict langsung gagal
        // tanpa mengunduh body; truncating tetap jalan sampai cap.
        if !truncating, response.expectedContentLength > Int64(maxBytes) {
            completionHandler(.cancel)
            complete(.failure(CappedNetwork.tooLargeError(maxBytes: maxBytes)))
            return
        }
        buffer.reserveCapacity(min(maxBytes, 256 * 1024))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !finished else { return }
        let remaining = maxBytes - buffer.count
        if data.count <= remaining {
            buffer.append(data)
            return
        }
        if truncating {
            if remaining > 0 { buffer.append(data.prefix(remaining)) }
            dataTask.cancel()
            if let response {
                complete(.success((buffer, response)))
            } else {
                complete(.failure(CappedNetwork.tooLargeError(maxBytes: maxBytes)))
            }
        } else {
            dataTask.cancel()
            complete(.failure(CappedNetwork.tooLargeError(maxBytes: maxBytes)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard !finished else { return }
        if let error {
            // Pembatalan sesudah cap truncating sudah di-complete di
            // didReceive; error lain (termasuk cancel user/timeout)
            // diteruskan apa adanya.
            complete(.failure(error))
            return
        }
        guard let response else {
            complete(.failure(NSError(domain: "bays.network", code: 0,
                                      userInfo: [NSLocalizedDescriptionKey: "Respons jaringan kosong."])))
            return
        }
        complete(.success((buffer, response)))
    }
}

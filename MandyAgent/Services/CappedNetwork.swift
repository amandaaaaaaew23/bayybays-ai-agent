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

    /// RONDE60_REDIRECT_ALLOWLIST: normalisasi host untuk allowlist
    /// redirect lintas host (download Drive alt=media). Lowercase,
    /// satu trailing dot dibuang, label kosong/karakter asing ditolak.
    static func normalizedHost60(_ host: String) -> String? {
        var h = host.lowercased()
        if h.hasSuffix(".") { h = String(h.dropLast()) }
        guard !h.isEmpty, !h.hasPrefix("."), !h.hasSuffix("."),
              !h.contains(".."),
              h.unicodeScalars.allSatisfy({
                  CharacterSet.alphanumerics.contains($0)
                      || $0 == "-" || $0 == "."
              }) else { return nil }
        return h
    }

    /// Entri ".suffix" = subdomain sejati saja (bare suffix ditolak,
    /// batas titik wajib: evilgoogleusercontent.com tidak lolos,
    /// googleusercontent.com.evil.com tidak lolos). Entri lain =
    /// host persis sesudah normalisasi.
    static func hostAllowed60(_ host: String, allowlist: [String]) -> Bool {
        guard let h = normalizedHost60(host) else { return false }
        for entry in allowlist {
            let e = entry.lowercased()
            if e.hasPrefix(".") {
                if h.count > e.count, h.hasSuffix(e),
                   normalizedHost60(String(e.dropFirst())) != nil {
                    return true
                }
            } else if let exact = normalizedHost60(e), h == exact {
                return true
            }
        }
        return false
    }

    /// Target redirect mode allowlist: https saja, port nil/443,
    /// tanpa userinfo, host di allowlist.
    static func redirectTargetAllowed60(_ url: URL?,
                                        allowlist: [String]) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              url.port == nil || url.port == 443,
              url.user == nil, url.password == nil,
              let host = url.host, !host.isEmpty else { return false }
        return hostAllowed60(host, allowlist: allowlist)
    }

    /// Mode strict: throw bila respons melebihi `maxBytes`.
    // RONDE60_REDIRECT_DEFAULT_LOCKED: default maxRedirectHops 0,
    // bukan nil=bebas. Semua pemanggil lama mengisi eksplisit
    // (terverifikasi grep ronde60); pemanggil baru yang lupa kini
    // terkunci same-origin 0 hop, bukan redirect bebas berkredensial.
    // redirectAllowlist60 non-nil = mode lintas host terbatas
    // (hanya pemanggil tanpa header rahasia kustom; Authorization/
    // Cookie/Proxy-Authorization di-strip saat host berubah).
    static func data(for req: URLRequest, maxBytes: Int,
                     maxRedirectHops: Int? = 0,
                     hostPolicy: HostPolicy = .any,
                     redirectAllowlist60: [String]? = nil) async throws -> (Data, URLResponse) {
        try await run(req: req, maxBytes: max(1, maxBytes), truncating: false,
                      maxRedirectHops: maxRedirectHops, hostPolicy: hostPolicy,
                      redirectAllowlist60: redirectAllowlist60)
    }

    /// Mode truncating: kembalikan prefix `maxBytes` pertama.
    static func truncatedData(for req: URLRequest, maxBytes: Int,
                              blockPrivateRedirects: Bool = false,
                              maxRedirectHops: Int? = 0,
                              hostPolicy: HostPolicy = .any,
                              preSend: (@MainActor () throws -> Void)? = nil,
                              isolateCookies: Bool = false) async throws -> (Data, URLResponse) {
        // RONDE59_PRESEND_HOOK: preSend jalan sesudah gate DNS
        // hostPolicy, sebelum task dibuat/resume (revalidasi GM).
        // RONDE63_COOKIE_ISOLATION: isolateCookies = sesi tanpa
        // cookie storage bersama (JS tool tidak menumpang/menanam
        // cookie ambient fitur lain; header Cookie eksplisit JS
        // tetap miliknya dan tetap terkirim).
        try await run(req: req, maxBytes: max(1, maxBytes), truncating: true,
                      blockPrivateRedirects: blockPrivateRedirects,
                      maxRedirectHops: maxRedirectHops, hostPolicy: hostPolicy,
                      preSend: preSend, isolateCookies: isolateCookies)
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
                            maxRedirectHops: Int? = 0,
                            hostPolicy: HostPolicy = .any,
                            preSend: (@MainActor () throws -> Void)? = nil,
                            redirectAllowlist60: [String]? = nil,
                            isolateCookies: Bool = false) async throws -> (Data, URLResponse) {
        // RONDE60_REDIRECT_ALLOWLIST: mode allowlist wajib GET/HEAD,
        // hop 1...3 eksplisit, URL awal sendiri lolos allowlist.
        // Gagal = throw sebelum DNS/task, request tidak keluar.
        if let allowlist60 = redirectAllowlist60 {
            let method60 = (req.httpMethod ?? "GET").uppercased()
            guard !allowlist60.isEmpty,
                  let hops60 = maxRedirectHops, (1...3).contains(hops60),
                  method60 == "GET" || method60 == "HEAD",
                  redirectTargetAllowed60(req.url, allowlist: allowlist60)
            else {
                throw NSError(domain: "bays.network", code: 460, userInfo: [
                    NSLocalizedDescriptionKey: "REDIRECT_ALLOWLIST_INVALID60: mode allowlist butuh GET/HEAD, maxRedirectHops 1-3, dan URL awal https di allowlist."])
            }
        }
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
        // RONDE59_PRESEND_HOOK: otorisasi pemanggil dicek ulang di
        // momen terakhir sebelum kirim; throw = request tidak keluar.
        if let preSend { try await preSend() }
        let box = CappedTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Data, URLResponse), Error>) in
                let delegate = CappedDataDelegate(
                    maxBytes: maxBytes, truncating: truncating,
                    blockPrivateRedirects: blockPrivateRedirects,
                    maxRedirectHops: maxRedirectHops,
                    hostPolicy: hostPolicy,
                    redirectAllowlist60: redirectAllowlist60,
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
                // RONDE60_REDIRECT_ALLOWLIST: sesi .default berbagi
                // cookie storage; mode allowlist tidak boleh mengirim
                // atau menerima cookie sama sekali.
                if redirectAllowlist60 != nil || isolateCookies { // RONDE63_COOKIE_ISOLATION
                    config55.httpCookieAcceptPolicy = .never
                    config55.httpShouldSetCookies = false
                }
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
    private let redirectAllowlist60: [String]?
    private let originalHost: String?
    private var redirectHops = 0
    // RONDE58_REDIRECT_DNS_ASYNC: completion redirect kini bisa
    // dipanggil dari Task DNS; state bersama wajib di bawah lock.
    private let stateLock58 = NSLock()
    private var redirectToken58 = 0
    private let finish: (Result<(Data, URLResponse), Error>) -> Void
    var session: URLSession?

    private var buffer = Data()
    private var response: URLResponse?
    private var finished = false

    init(maxBytes: Int, truncating: Bool,
         blockPrivateRedirects: Bool = false,
         maxRedirectHops: Int? = 0,
         hostPolicy: CappedNetwork.HostPolicy = .any,
         redirectAllowlist60: [String]? = nil,
         originalHost: String? = nil,
         finish: @escaping (Result<(Data, URLResponse), Error>) -> Void) {
        self.maxBytes = maxBytes
        self.truncating = truncating
        self.blockPrivateRedirects = blockPrivateRedirects
        self.maxRedirectHops = maxRedirectHops
        self.hostPolicy = hostPolicy
        self.redirectAllowlist60 = redirectAllowlist60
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
        // RONDE57_REDIRECT_HOP_BEFORE_DNS: cek murah hop/same-origin
        // DULU; redirect yang pasti ditolak tidak lagi membayar
        // getaddrinfo sinkron per hop (server jahat bisa memicu
        // berulang). Semantik penolakan tidak berubah.
        var nextRequest60 = request
        if let allowlist60 = redirectAllowlist60 {
            // RONDE60_REDIRECT_ALLOWLIST: lintas host hanya ke
            // allowlist https port 443 tanpa userinfo, hop ter-cap;
            // host berubah = kredensial di-strip dan tidak pernah
            // dipasang ulang (bounce-back tanpa Bearer, gagal
            // terang di pemanggil). Host sama mempertahankan header.
            redirectHops += 1
            guard let cap60 = maxRedirectHops, redirectHops <= cap60,
                  CappedNetwork.redirectTargetAllowed60(
                      request.url, allowlist: allowlist60) else {
                completionHandler(nil) // ENDPOINT_REDIRECT_BLOCKED
                return
            }
            let fromHost60 = response.url?.host
                .flatMap(CappedNetwork.normalizedHost60)
            let toHost60 = request.url?.host
                .flatMap(CappedNetwork.normalizedHost60)
            if fromHost60 != toHost60 {
                nextRequest60.setValue(nil, forHTTPHeaderField: "Authorization")
                nextRequest60.setValue(nil, forHTTPHeaderField: "Cookie")
                nextRequest60.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
                nextRequest60.httpShouldHandleCookies = false
            }
        } else {
            // Ronde 22: redirect same-origin saja, maks maxRedirectHops.
            // RONDE63_NIL_REDIRECT_LOCKED: nil = 0 hop terkunci,
            // bukan redirect bebas lintas host (jebakan pemanggil baru).
            redirectHops += 1
            let from = response.url, to = request.url
            guard redirectHops <= (maxRedirectHops ?? 0),
                  from?.scheme?.lowercased() == to?.scheme?.lowercased(),
                  from?.host?.lowercased() == to?.host?.lowercased(),
                  (from?.port ?? (from?.scheme == "https" ? 443 : 80))
                    == (to?.port ?? (to?.scheme == "https" ? 443 : 80))
            else {
                completionHandler(nil) // ENDPOINT_REDIRECT_BLOCKED
                return
            }
        }
        // RONDE58_REDIRECT_DNS_ASYNC: cek DNS per hop async timeout
        // 5 dtk (resolveWithTimeout56, fail-closed); sebelumnya
        // getaddrinfo sinkron tanpa timeout di delegate queue —
        // resolver macet memblokir sesi tanpa batas dan cancel
        // Task tidak menolong. completionHandler redirect boleh
        // asinkron; wajib tepat sekali di semua cabang: timeout/
        // gagal/token basi/finished -> nil (3xx diteruskan, sama
        // seperti blokir DNS lama), lolos -> request.
        // bucketMatch: bucket host tujuan wajib sama bucket host
        // awal DAN resolusinya sekelas bucket itu.
        guard hostPolicy != .any else {
            completionHandler(nextRequest60)
            return
        }
        guard let host = request.url?.host, !host.isEmpty else {
            completionHandler(nil)
            return
        }
        let policy58 = hostPolicy
        let original58 = originalHost
        stateLock58.lock()
        redirectToken58 += 1
        let token58 = redirectToken58
        stateLock58.unlock()
        Task { [weak self] in
            let ok58 = await LocalTools.resolveWithTimeout56 {
                switch policy58 {
                case .publicOnly:
                    return LocalTools.hostResolvesPublicSync(host)
                case .bucketMatch:
                    return ModelEndpointPolicy.classifyHost(host)
                            == ModelEndpointPolicy.classifyHost(original58 ?? host)
                        && LocalTools.resolvedBucketMatchesSync(host: host)
                case .any:
                    return true
                }
            }
            guard let self else {
                completionHandler(nil)
                return
            }
            self.stateLock58.lock()
            let stale58 = self.finished || token58 != self.redirectToken58
            self.stateLock58.unlock()
            completionHandler(!stale58 && ok58 ? nextRequest60 : nil)
        }
    }

    private func complete(_ result: Result<(Data, URLResponse), Error>) {
        // RONDE58_REDIRECT_DNS_ASYNC: finished dibaca Task DNS
        // redirect dari thread lain; tulis di bawah lock sama.
        stateLock58.lock()
        guard !finished else {
            stateLock58.unlock()
            return
        }
        finished = true
        stateLock58.unlock()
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

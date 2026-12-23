import Foundation

enum StreamEvent {
    /// Ronde 27: kandidat router gratis gagal sebelum output bermakna dan
    /// fallback ke kandidat berikutnya; konsumen wajib membersihkan
    /// reasoning/teks-whitespace/tool-call rusak kandidat gagal.
    /// Idempoten: boleh diterima walau belum ada event apa pun.
    case resetAttempt
    case text(String)
    case usage(TokenUsage)
    case reasoning(String)
    case toolCall(ToolCallRecord)
    case thinkingBlock(ThinkingBlock)
    case thoughtSignature(String)
}

struct LLMError: LocalizedError {
    let message: String
    var statusCode: Int? = nil
    var retryAfterSeconds: Int? = nil
    var limitHeaderInfo: String? = nil
    var limitResetAt: Date? = nil
    var errorDescription: String? { message }
}

/// Parse header limit provider apa adanya; tidak mengarang kuota.
enum RateLimitHeaders {
    static func parse(_ resp: HTTPURLResponse?) -> (info: String?, resetAt: Date?, retryAfter: Int?) {
        guard let resp else { return (nil, nil, nil) }
        var parts: [String] = []
        var resetAt: Date? = nil
        let retryAfterRaw = resp.value(forHTTPHeaderField: "Retry-After")
        let retryAfter = retryAfterRaw.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let keys = [
            "x-ratelimit-limit-requests", "x-ratelimit-remaining-requests",
            "x-ratelimit-limit-tokens", "x-ratelimit-remaining-tokens",
            "x-ratelimit-limit", "x-ratelimit-remaining",
            "anthropic-ratelimit-requests-limit", "anthropic-ratelimit-requests-remaining",
            "anthropic-ratelimit-tokens-limit", "anthropic-ratelimit-tokens-remaining",
        ]
        for k in keys {
            if let v = resp.value(forHTTPHeaderField: k), !v.isEmpty {
                let short = k.replacingOccurrences(of: "x-ratelimit-", with: "")
                    .replacingOccurrences(of: "anthropic-ratelimit-", with: "")
                parts.append("\(short)=\(v)")
            }
        }
        for k in ["x-ratelimit-reset-requests", "x-ratelimit-reset-tokens", "x-ratelimit-reset",
                  "anthropic-ratelimit-requests-reset", "anthropic-ratelimit-tokens-reset"] {
            if let v = resp.value(forHTTPHeaderField: k), let d = parseReset(v) {
                resetAt = d
                break
            }
        }
        if resetAt == nil, let retryAfter, retryAfter > 0 {
            resetAt = Date().addingTimeInterval(TimeInterval(retryAfter))
        }
        if resetAt == nil, let retryAfterRaw, let d = parseReset(retryAfterRaw) {
            resetAt = d
        }
        return (parts.isEmpty ? nil : parts.joined(separator: " "), resetAt, retryAfter)
    }

    private static func parseReset(_ raw: String) -> Date? {
        let v = raw.trimmingCharacters(in: .whitespaces)
        if let epoch = Double(v), epoch > 1_000_000_000 {
            // Epoch bisa detik, milidetik, atau mikrodetik tergantung provider.
            var seconds = epoch
            if seconds > 100_000_000_000_000 { seconds /= 1_000_000 }
            else if seconds > 100_000_000_000 { seconds /= 1_000 }
            let date = Date(timeIntervalSince1970: seconds)
            // Tolak nilai di luar jendela wajar agar tidak tampil tahun ngawur.
            let now = Date()
            guard date > now.addingTimeInterval(-86_400),
                  date < now.addingTimeInterval(366 * 86_400) else { return nil }
            return date
        }
        if let d = ISO8601DateFormatter().date(from: v) { return d }
        let httpDate = DateFormatter()
        httpDate.locale = Locale(identifier: "en_US_POSIX")
        httpDate.timeZone = TimeZone(secondsFromGMT: 0)
        httpDate.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let d = httpDate.date(from: v) { return d }
        // Format durasi OpenAI: "6m0s", "1h2m3s", "30s", "500ms"
        var total: Double = 0
        var num = ""
        var matched = false
        var i = v.startIndex
        while i < v.endIndex {
            let c = v[i]
            if c.isNumber || c == "." {
                num.append(c)
                i = v.index(after: i)
            } else if c == "h" || c == "m" || c == "s" {
                guard let n = Double(num) else { return nil }
                let next = v.index(after: i)
                if c == "m", next < v.endIndex, v[next] == "s" {
                    total += n / 1000
                    i = v.index(after: next)
                } else {
                    total += n * (c == "h" ? 3600 : c == "m" ? 60 : 1)
                    i = next
                }
                num = ""
                matched = true
            } else {
                return nil
            }
        }
        return matched && total > 0 ? Date().addingTimeInterval(total) : nil
    }
}

/// Pemisah tag inline <think>...</think> & <reasoning>...</reasoning> menjadi event .reasoning dan .text bersih.
struct ThinkTagStreamFilter {
    private var inThink = false
    private var activeCloseTag = "</think>"
    private var buffer = ""
    private var emittedTextChars = 0
    private var sawAnyOpenTag = false

    mutating func feed(_ chunk: String) -> [StreamEvent] {
        guard !chunk.isEmpty else { return [] }
        buffer += chunk
        var out: [StreamEvent] = []

        while !buffer.isEmpty {
            if inThink {
                if let closeRange = buffer.range(of: activeCloseTag, options: .caseInsensitive) {
                    let thought = String(buffer[..<closeRange.lowerBound])
                    if !thought.isEmpty { out.append(.reasoning(thought)) }
                    buffer = String(buffer[closeRange.upperBound...])
                    inThink = false
                } else if let partialIdx = Self.trailingTagPrefixIndex(in: buffer, tag: activeCloseTag) {
                    let safePart = String(buffer[..<partialIdx])
                    if !safePart.isEmpty { out.append(.reasoning(safePart)) }
                    buffer = String(buffer[partialIdx...])
                    break
                } else {
                    out.append(.reasoning(buffer))
                    buffer = ""
                }
            } else {
                // Tangani kasus server prefill <think> (tidak ada tag pembuka, langsung muncul </think> di awal)
                if !sawAnyOpenTag && emittedTextChars == 0,
                   let orphanClose = buffer.range(of: "</think>", options: .caseInsensitive),
                   buffer.range(of: "<think>", options: .caseInsensitive) == nil {
                    let prefilledThought = String(buffer[..<orphanClose.lowerBound])
                    if !prefilledThought.isEmpty { out.append(.reasoning(prefilledThought)) }
                    buffer = String(buffer[orphanClose.upperBound...])
                    sawAnyOpenTag = true
                    continue
                }

                let thinkOpen = buffer.range(of: "<think>", options: .caseInsensitive)
                let reasonOpen = buffer.range(of: "<reasoning>", options: .caseInsensitive)
                let chosenOpen: (range: Range<String.Index>, closeTag: String)? = {
                    switch (thinkOpen, reasonOpen) {
                    case let (t?, r?):
                        return t.lowerBound <= r.lowerBound ? (t, "</think>") : (r, "</reasoning>")
                    case let (t?, nil):
                        return (t, "</think>")
                    case let (nil, r?):
                        return (r, "</reasoning>")
                    case (nil, nil):
                        return nil
                    }
                }()

                if let open = chosenOpen {
                    let before = String(buffer[..<open.range.lowerBound])
                    if !before.isEmpty {
                        out.append(.text(before))
                        emittedTextChars += before.count
                    }
                    buffer = String(buffer[open.range.upperBound...])
                    inThink = true
                    sawAnyOpenTag = true
                    activeCloseTag = open.closeTag
                } else {
                    let p1 = Self.trailingTagPrefixIndex(in: buffer, tag: "<think>")
                    let p2 = Self.trailingTagPrefixIndex(in: buffer, tag: "<reasoning>")
                    let p3 = (!sawAnyOpenTag && emittedTextChars == 0)
                        ? Self.trailingTagPrefixIndex(in: buffer, tag: "</think>")
                        : nil
                    let partialCandidates = [p1, p2, p3].compactMap { $0 }
                    if let earliestPartial = partialCandidates.min() {
                        // Jika masih berpotensi prefill yatim </think> di awal (< 2500 chars), tahan sementara sampai pasti
                        if !sawAnyOpenTag && emittedTextChars == 0 && p3 != nil && buffer.count < 2500 {
                            break
                        }
                        let safePart = String(buffer[..<earliestPartial])
                        if !safePart.isEmpty {
                            out.append(.text(safePart))
                            emittedTextChars += safePart.count
                        }
                        buffer = String(buffer[earliestPartial...])
                        break
                    } else if !sawAnyOpenTag && emittedTextChars == 0 && buffer.count < 32 && !buffer.contains("\n\n") {
                        // Tahan buffer sangat pendek di awal untuk berjaga jika </think> datang di chunk berikutnya
                        break
                    } else {
                        out.append(.text(buffer))
                        emittedTextChars += buffer.count
                        buffer = ""
                    }
                }
            }
        }
        return out
    }

    mutating func flush() -> [StreamEvent] {
        guard !buffer.isEmpty else { return [] }
        let rem = buffer
        buffer = ""
        return [inThink ? .reasoning(rem) : .text(rem)]
    }

    private static func trailingTagPrefixIndex(in text: String, tag: String) -> String.Index? {
        let lowerText = text.lowercased()
        let lowerTag = tag.lowercased()
        let maxCheck = min(lowerTag.count - 1, lowerText.count)
        guard maxCheck >= 1 else { return nil }
        for len in stride(from: maxCheck, through: 1, by: -1) {
            let suffix = lowerText.suffix(len)
            if lowerTag.hasPrefix(suffix) {
                return text.index(text.endIndex, offsetBy: -len)
            }
        }
        return nil
    }
}

enum PayloadBuilder {
    static func endpoint(profile: ProviderProfile, stream: Bool = true) -> String {
        let base = profile.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if !profile.customPath.isEmpty {
            let path = profile.customPath.hasPrefix("/") ? profile.customPath : "/" + profile.customPath
            return base + path.replacingOccurrences(
                of: "{model}", with: ModelEndpointPolicy.encodedModelPath(profile.model))
        }
        switch profile.kind {
        case .openAI: return base + "/chat/completions"
        case .anthropic: return base + "/messages"
        case .gemini:
            var m = profile.model
            if m.hasPrefix("models/") { m = String(m.dropFirst(7)) }
            return base + "/models/\(ModelEndpointPolicy.encodedModelPath(m)):\(stream ? "streamGenerateContent?alt=sse" : "generateContent")"
        }
    }

    static func enabledTools(settings: AppSettings, activeSkills: [AgentSkill] = [], focusText: String = "") -> [ToolSpec] {
        guard settings.toolsEnabled else { return [] }
        // Ronde 29 (A1): tawaran dirakit dari daftar izin yang sama
        // dengan yang dicek executor (computePermittedToolNames):
        // registry ∩ !disabled ∩ phoneOnly ∩ skill restrictTools.
        // Sub-agen mengikat lewat disabledTools workerSettings +
        // konteks executor, jadi di sini subagentAllowedTools nil.
        let permittedNames = LocalTools.computePermittedToolNames(
            context: LocalTools.ToolPermissionContext(
                settings: settings, activeSkills: activeSkills))
        var filtered = LocalTools.allAvailableSpecs(settings: settings)
            .filter { permittedNames.contains($0.name) }

        // Gate target perangkat deterministik (pruning tawaran saja;
        // izin executor tidak menyempit karena PC belum terdaftar)
        if settings.pcTargetMode != "phoneOnly" && settings.pcProfiles.isEmpty {
            filtered.removeAll {
                ($0.name.hasPrefix("pc_") && $0.name != "pc_list") || $0.name.hasPrefix("vm_")
            }
        }

        // Pruning overhead: kirim tool relevan saja berdasarkan maksud pesan
        // terakhir + tool yang sudah dipakai di riwayat. Tanpa sinyal domain
        // yang jelas, semua tool tetap dikirim (aman).
        let focus = focusText.lowercased()
        // Ronde164 V4: toolset inti stabil + seleksi AgentLoopV4,
        // bukan pruning domain kata-kunci yang bisa membuang tool
        // yang dibutuhkan model.
        if settings.agentLoopV4Enabled {
            let order164 = AgentLoopV4.selectToolNames(
                available: filtered.map(\.name), focusText: focusText)
            return order164.compactMap { name in
                filtered.first(where: { $0.name == name })
            }
        }
        if !focus.isEmpty {
            let domainTools: [(keywords: [String], tools: [String])] = [
                (["browser", "buka situs", "website", "gemini", "hacker news", "wikipedia", "klik", "login", "halaman web"],
                 ["browser_open","browser_navigate","browser_snapshot","browser_read_dom","browser_click","browser_type","browser_select","browser_fill_form","browser_scroll","browser_find","browser_wait","browser_screenshot","browser_tabs","browser_chat_turn"]),
                (["file", "terminal", "shell", "javascript", "js_eval", "plugin", "tool baru", "install tool", "workspace", "kode", "script"],
                 ["file_list","file_read","file_write","shell_exec","js_eval"]),
                (["memori", "ingat", "memory"], ["memory"]),
                (["job", "rutinitas", "pengingat", "jadwal", "otomasi", "cron"],
                 ["job_create","job_list","job_delete","reminder_create","calendar_events","calendar_create","notify"]),
                (["kalender", "kontak", "lokasi", "clipboard", "notifikasi"],
                 ["calendar_events","calendar_create","contacts_search","location_current","clipboard_read","clipboard_write","notify","open_url","device_info"]),
                (["konektor", "github", "telegram", "discord", "notion", "mcp"],
                 ["connector_request","mcp_call"]),
                (["pc ", "ubuntu", "vm", "docker", "gmail"],
                 ["pc_list","pc_status","pc_exec","pc_file","pc_screenshot","vm_list","vm_action","vm_sandbox_exec","gmail_pc"]),
                (["tema", "model", "persona", "skill", "pengaturan", "setting", "nav bar", "suara", "avatar"],
                 ["app_control","app_knowledge"]),
                (["benchmark", "apex12", "apex 12", "core6", "core 6"],
                 ["benchmark_apex12","benchmark_core6"]),
            ]
            let matched = domainTools.filter { entry in entry.keywords.contains { focus.contains($0) } }
            if !matched.isEmpty {
                var keep: Set<String> = ["get_datetime","calculator","agent_plan","app_control","app_knowledge","memory","web_search","web_fetch"]
                for entry in matched { keep.formUnion(entry.tools) }
                keep.formUnion(settings.customJSTools.filter(\.enabled).map(\.sanitizedName))
                for spec in filtered where focus.contains(spec.name) { keep.insert(spec.name) }
                filtered = filtered.filter { keep.contains($0.name) }
            }
        }

        // restrictTools skill sudah diterapkan computePermittedToolNames.
        return ToolRouterService.prune(filtered, focus: focusText)
    }


    /// Teks fokus untuk pruning tool: pesan user terakhir + nama tool di riwayat.
    static func focusText(_ messages: [Message]) -> String {
        var parts: [String] = []
        if let lastUser = messages.last(where: { $0.role == .user }) {
            parts.append(lastUser.content)
        }
        for m in messages.suffix(12) {
            if let name = m.toolName { parts.append(name) }
            for tc in m.toolCalls { parts.append(tc.name) }
        }
        return parts.joined(separator: " ")
    }

    static func jsonObject(_ string: String) -> [String: Any] {
        guard let data = string.data(using: .utf8),
              let obj = try? CappedJSON.parseObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    static func isOpenAIReasoningModel(_ model: String) -> Bool {
        let lower = model.lowercased()
        let leaf = lower.split(separator: "/").last.map(String.init) ?? lower
        return leaf.hasPrefix("o1") || leaf.hasPrefix("o3") || leaf.hasPrefix("o4") || leaf.hasPrefix("gpt-5")
    }

    static func buildRequest(settings: AppSettings, profile: ProviderProfile, apiKey: String,
                             systemPrompt: String, messages: [Message],
                             activeSkills: [AgentSkill] = [],
                             isFreeGateway: Bool = false,
                             dummyBearerToken: Bool = false,
                             supportsVision: Bool = true,
                             forceDisableTools: Bool = false) throws -> (URLRequest, String) {
        // Ronde 22: endpoint/model/path divalidasi fail-closed sebelum
        // body/key apa pun disusun.
        if let code = ModelEndpointPolicy.validateBaseURL(
            profile.baseURL, apiKey: isFreeGateway ? "" : apiKey,
            allowInsecureLocalHTTP: profile.allowInsecureLocalHTTP,
            freeCandidate: isFreeGateway) {
            throw LLMError(message: "\(code): endpoint model ditolak policy ronde 22.")
        }
        if let code = ModelEndpointPolicy.validateModelID(profile.model, gemini: profile.kind == .gemini) {
            throw LLMError(message: "\(code): nama model tidak valid.")
        }
        if let code = ModelEndpointPolicy.validateCustomPath(profile.customPath) {
            throw LLMError(message: "\(code): custom path tidak valid.")
        }
        guard let url = URL(string: endpoint(profile: profile, stream: settings.streamEnabled)) else {
            throw LLMError(message: "ENDPOINT_URL_INVALID: Base URL / endpoint tidak valid.")
        }
        var body: [String: Any]
        switch profile.kind {
        case .openAI:
            body = openAIBody(
                settings: settings, profile: profile, systemPrompt: systemPrompt, messages: messages,
                activeSkills: activeSkills, isFreeGateway: isFreeGateway,
                supportsVision: supportsVision, forceDisableTools: forceDisableTools)
        case .anthropic:
            body = anthropicBody(settings: settings, profile: profile, systemPrompt: systemPrompt,
                                 messages: messages, activeSkills: activeSkills,
                                 forceDisableTools: forceDisableTools)
        case .gemini:
            body = geminiBody(settings: settings, profile: profile, systemPrompt: systemPrompt,
                              messages: messages, activeSkills: activeSkills,
                              forceDisableTools: forceDisableTools)
        }
        if !isFreeGateway {
            let (extra, extraError) = ModelEndpointPolicy.validatedExtraBody(settings.extraBodyJSON)
            if let extraError {
                throw LLMError(message: "\(extraError): extra body JSON ditolak policy ronde 22.")
            }
            for (k, v) in extra { body[k] = v }
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = settings.timeoutSeconds
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if isFreeGateway {
            if dummyBearerToken {
                req.setValue("Bearer unused", forHTTPHeaderField: "Authorization")
            } else if !apiKey.isEmpty {
                req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
        } else {
            try applyAuthAndCustomHeaders(to: &req, settings: settings, profile: profile, apiKey: apiKey)
        }
        var bodyData = try SafeJSON103.data(withJSONObject: body)
        // Sentinel ronde 11 + RONDE96_SENTINEL_EXAMPLE_GATE: body LLM
        // TIDAK PERNAH di-inject secret. Placeholder nama nyata/rusak
        // ditolak keras; placeholder contoh/redaksi (dari instruksi
        // sistem lama/hasil tool) dinetralkan ber-spasi agar prompt
        // normal tidak terblokir. Nilai Keychain tidak pernah disubstitusi.
        if let bodyText = String(data: bodyData, encoding: .utf8),
           bodyText.contains("{{SECRET:") {
            guard let cleaned = LocalSentinel
                .sanitizeExamplePlaceholdersForLLM(bodyText) else {
                throw LLMError(message: "SENTINEL_LLM_INJECT_BLOCKED: placeholder sentinel nama nyata di body request LLM ditolak; secret tidak pernah disuntik ke prompt/body provider.")
            }
            bodyData = Data(cleaned.utf8)
        }
        req.httpBody = bodyData

        let debug: String
        if settings.debugShowRawPayload {
            let debugData = (try? SafeJSON103.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            let rawDebug = "POST \(url.absoluteString)\nModel: \(profile.model)\n\n" + String(decoding: debugData, as: UTF8.self)
            debug = LocalSentinel.censor(PrivacyGate.redactForDiagnosticExport(rawDebug))
        } else {
            debug = ""
        }
        return (req, debug)
    }

    static func applyAuthAndCustomHeaders(to req: inout URLRequest, settings: AppSettings,
                                          profile: ProviderProfile, apiKey: String) throws {
        // Ronde 22: header kustom tervalidasi & dipasang DULU; header
        // auth/sistem ditulis sesudahnya dan tidak bisa ditimpa.
        let (customHeaders, headerError) = ModelEndpointPolicy.validatedCustomHeaders(settings.customHeadersJSON)
        if let headerError {
            throw LLMError(message: "\(headerError): header kustom ditolak policy ronde 22.")
        }
        let isHTTPS = req.url?.scheme?.lowercased() == "https"
        for (k, raw) in customHeaders {
            if raw.contains("{{SECRET:") {
                guard isHTTPS else { continue }
                req.setValue(LocalSentinel.inject(into: raw), forHTTPHeaderField: k)
            } else {
                req.setValue(raw, forHTTPHeaderField: k)
            }
        }
        let adv = settings.advanced
        switch profile.kind {
        case .openAI:
            if !apiKey.isEmpty {
                let header = adv.authHeaderName.isEmpty ? "Authorization" : adv.authHeaderName
                let scheme = adv.authScheme.isEmpty ? "Bearer" : adv.authScheme
                req.setValue(scheme == "-" ? apiKey : "\(scheme) \(apiKey)", forHTTPHeaderField: header)
            }
            if !adv.organizationID.isEmpty { req.setValue(adv.organizationID, forHTTPHeaderField: "OpenAI-Organization") }
            if !adv.projectID.isEmpty { req.setValue(adv.projectID, forHTTPHeaderField: "OpenAI-Project") }
        case .anthropic:
            if !apiKey.isEmpty {
                let header = adv.authHeaderName.isEmpty ? "x-api-key" : adv.authHeaderName
                req.setValue(apiKey, forHTTPHeaderField: header)
            }
            req.setValue(settings.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        case .gemini:
            if !apiKey.isEmpty {
                let header = adv.authHeaderName.isEmpty ? "x-goog-api-key" : adv.authHeaderName
                req.setValue(apiKey, forHTTPHeaderField: header)
            }
        }
    }

    // MARK: OpenAI-compatible

    private static func openAIBody(settings: AppSettings, profile: ProviderProfile,
                                   systemPrompt: String, messages: [Message],
                                   activeSkills: [AgentSkill],
                                   isFreeGateway: Bool,
                                   supportsVision: Bool,
                                   forceDisableTools: Bool) -> [String: Any] {
        let doEgressRedact = isFreeGateway && settings.egressRedactFreeGateway
        let safeSys = doEgressRedact ? PrivacyGate.redactForFreeGatewayEgress(systemPrompt) : systemPrompt
        var msgs: [[String: Any]] = [["role": "system", "content": safeSys]]
        for m in messages {
            switch m.role {
            case .system: continue
            case .user:
                let images = m.attachments.filter(\.hasImagePayload)
                var text = doEgressRedact ? PrivacyGate.redactForFreeGatewayEgress(m.content) : m.content
                for a in m.attachments where a.kind == "text" {
                    let rawAtt = a.textContent ?? ""
                    let safeAtt = doEgressRedact ? PrivacyGate.redactForFreeGatewayEgress(rawAtt) : rawAtt
                    text += "\n\n[Lampiran \(a.fileName)]\n\(safeAtt)"
                }
                if images.isEmpty {
                    msgs.append(["role": "user", "content": text])
                } else if !supportsVision {
                    let note = text.isEmpty ? "[User melampirkan gambar, tetapi model teks ini tidak mendukung vision]" :
                        text + "\n\n[Catatan: gambar terlampir dilewati karena model ini teks-saja]"
                    msgs.append(["role": "user", "content": note])
                } else {
                    var parts: [[String: Any]] = []
                    if !text.isEmpty {
                        parts.append(["type": "text", "text": text])
                    }
                    for img in images {
                        if let b64 = img.resolvedImageBase64() {
                            parts.append(["type": "image_url",
                                          "image_url": ["url": "data:image/jpeg;base64,\(b64)"]])
                        }
                    }
                    msgs.append(["role": "user", "content": parts.isEmpty ? text : parts])
                }
            case .assistant:
                var msg: [String: Any] = ["role": "assistant", "content": m.content]
                if !m.toolCalls.isEmpty && !forceDisableTools {
                    msg["tool_calls"] = m.toolCalls.map { tc in
                        let cleanArgs = tc.argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
                        let safeArgs = doEgressRedact ? PrivacyGate.redactForFreeGatewayEgress(tc.argumentsJSON) : tc.argumentsJSON
                        return [
                            "id": tc.id,
                            "type": "function",
                            "function": [
                                "name": tc.name,
                                "arguments": cleanArgs.isEmpty ? "{}" : safeArgs,
                            ],
                        ] as [String: Any]
                    }
                    if m.content.isEmpty { msg["content"] = NSNull() }
                }
                msgs.append(msg)
            case .tool:
                if !forceDisableTools {
                    let safeToolOut = doEgressRedact ? PrivacyGate.redactForFreeGatewayEgress(m.content) : m.content
                    msgs.append(["role": "tool", "tool_call_id": m.toolCallID ?? "", "content": safeToolOut])
                }
            }
        }
        let isReasoning = isOpenAIReasoningModel(profile.model)
        var body: [String: Any] = [
            "model": profile.model,
            "messages": msgs,
            "stream": settings.streamEnabled,
        ]
        if settings.streamEnabled {
            body["stream_options"] = ["include_usage": true]
        }
        if isReasoning && !isFreeGateway {
            if settings.useMaxTokens { body["max_completion_tokens"] = settings.maxTokens }
        } else {
            if settings.useTemperature { body["temperature"] = settings.temperature }
            if settings.useTopP { body["top_p"] = settings.topP }
            if settings.useMaxTokens {
                body["max_tokens"] = isFreeGateway ? min(settings.maxTokens, 4096) : settings.maxTokens
            }
        }
        if !isFreeGateway {
            if settings.usePenalties {
                body["frequency_penalty"] = settings.frequencyPenalty
                body["presence_penalty"] = settings.presencePenalty
            }
            if !settings.reasoningEffort.isEmpty { body["reasoning_effort"] = settings.reasoningEffort }
            let stops = settings.stopSequences.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            if !stops.isEmpty { body["stop"] = stops }
            if let seed = Int(settings.seed) { body["seed"] = seed }
            let adv = settings.advanced
            if adv.useTopK { body["top_k"] = adv.topK }
            if adv.useMinP { body["min_p"] = adv.minP }
            if adv.useRepetitionPenalty { body["repetition_penalty"] = adv.repetitionPenalty }
            let logitBias = jsonObject(adv.logitBiasJSON)
            if !logitBias.isEmpty { body["logit_bias"] = logitBias }
            if !adv.responseFormatJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let rf = jsonObject(adv.responseFormatJSON)
                if !rf.isEmpty { body["response_format"] = rf }
            }
        }
        if !forceDisableTools {
            let tools = enabledTools(settings: settings, activeSkills: activeSkills, focusText: focusText(messages))
            if !tools.isEmpty {
                body["tools"] = tools.map { t in
                    ["type": "function",
                     "function": ["name": t.name, "description": t.description,
                                  "parameters": jsonObject(t.parametersJSON)]] as [String: Any]
                }
                let adv = settings.advanced
                if !isFreeGateway || adv.toolChoice != "auto" {
                    body["tool_choice"] = adv.toolChoice
                }
                if !isFreeGateway {
                    body["parallel_tool_calls"] = adv.parallelToolCalls
                }
            }
        }
        return body
    }

    // MARK: Anthropic

    private static func anthropicBody(settings: AppSettings, profile: ProviderProfile,
                                      systemPrompt: String, messages: [Message],
                                      activeSkills: [AgentSkill],
                                      forceDisableTools: Bool = false) -> [String: Any] {
        // ronde30-force-disable-tools: flag diteruskan dari buildRequest;
        // blok tools/tool_choice di bawah dilewati bila aktif.
        var rawMsgs: [[String: Any]] = []
        var pendingToolResults: [[String: Any]] = []
        func flushToolResults() {
            if !pendingToolResults.isEmpty {
                rawMsgs.append(["role": "user", "content": pendingToolResults])
                pendingToolResults = []
            }
        }
        for m in messages {
            switch m.role {
            case .system: continue
            case .tool:
                pendingToolResults.append([
                    "type": "tool_result",
                    "tool_use_id": m.toolCallID ?? "",
                    "content": m.content,
                    "is_error": m.isError,
                ])
            case .user:
                flushToolResults()
                var blocks: [[String: Any]] = []
                for img in m.attachments where img.hasImagePayload {
                    if let b64 = img.resolvedImageBase64() {
                        blocks.append(["type": "image",
                                       "source": ["type": "base64", "media_type": "image/jpeg", "data": b64]])
                    }
                }
                var text = m.content
                for a in m.attachments where a.kind == "text" {
                    text += "\n\n[Lampiran \(a.fileName)]\n\(a.textContent ?? "")"
                }
                if !text.isEmpty || blocks.isEmpty {
                    blocks.append(["type": "text", "text": text.isEmpty ? "(kosong)" : text])
                }
                rawMsgs.append(["role": "user", "content": blocks])
            case .assistant:
                flushToolResults()
                var blocks: [[String: Any]] = []
                if let tBlocks = m.thinkingBlocks {
                    for tb in tBlocks {
                        if tb.type == "redacted_thinking", let d = tb.data, !d.isEmpty {
                            blocks.append(["type": "redacted_thinking", "data": d])
                        } else if tb.type == "thinking", let sig = tb.signature, !sig.isEmpty {
                            blocks.append([
                                "type": "thinking",
                                "thinking": tb.thinking ?? "",
                                "signature": sig,
                            ])
                        }
                    }
                }
                if !m.content.isEmpty { blocks.append(["type": "text", "text": m.content]) }
                for tc in m.toolCalls {
                    blocks.append(["type": "tool_use", "id": tc.id, "name": tc.name,
                                   "input": jsonObject(tc.argumentsJSON)])
                }
                if blocks.isEmpty { blocks.append(["type": "text", "text": "(kosong)"]) }
                rawMsgs.append(["role": "assistant", "content": blocks])
            }
        }
        flushToolResults()

        var msgs: [[String: Any]] = []
        for item in rawMsgs {
            let role = item["role"] as? String ?? ""
            let blocks = item["content"] as? [[String: Any]] ?? []
            if let lastRole = msgs.last?["role"] as? String, lastRole == role,
               var prevBlocks = msgs.last?["content"] as? [[String: Any]] {
                prevBlocks.append(contentsOf: blocks)
                msgs[msgs.count - 1]["content"] = prevBlocks
            } else {
                msgs.append(item)
            }
        }

        let adv = settings.advanced
        var body: [String: Any] = [
            "model": profile.model,
            "max_tokens": settings.maxTokens,
            "system": systemPrompt,
            "messages": msgs,
            "stream": settings.streamEnabled,
        ]
        let thinkingBudget: Int? = ["low": 2048, "medium": 8192, "high": 16384][settings.reasoningEffort]
        if let budget = thinkingBudget {
            body["thinking"] = ["type": "enabled", "budget_tokens": budget]
            if settings.maxTokens <= budget { body["max_tokens"] = budget + 4096 }
        } else {
            if settings.useTemperature {
                body["temperature"] = settings.temperature
            } else if settings.useTopP {
                body["top_p"] = settings.topP
            }
            if adv.useTopK {
                body["top_k"] = adv.topK
            }
        }
        let stops = settings.stopSequences.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        if !stops.isEmpty { body["stop_sequences"] = stops }
        let tools = forceDisableTools ? [] :
            enabledTools(settings: settings, activeSkills: activeSkills, focusText: focusText(messages))
        if !tools.isEmpty {
            body["tools"] = tools.map { t in
                ["name": t.name, "description": t.description,
                 "input_schema": jsonObject(t.parametersJSON)] as [String: Any]
            }
            switch adv.toolChoice {
            case "none":
                body["tool_choice"] = ["type": "none"]
            case "required":
                let choiceType = (thinkingBudget != nil) ? "auto" : "any"
                body["tool_choice"] = [
                    "type": choiceType,
                    "disable_parallel_tool_use": !adv.parallelToolCalls,
                ]
            default:
                body["tool_choice"] = [
                    "type": "auto",
                    "disable_parallel_tool_use": !adv.parallelToolCalls,
                ]
            }
        }
        return body
    }

    // MARK: Gemini

    private static func geminiBody(settings: AppSettings, profile: ProviderProfile,
                                   systemPrompt: String, messages: [Message],
                                   activeSkills: [AgentSkill],
                                   forceDisableTools: Bool = false) -> [String: Any] {
        // ronde30-force-disable-tools: flag diteruskan dari buildRequest;
        // blok tools/toolConfig di bawah dilewati bila aktif.
        var providerIDByCallID: [String: String] = [:]
        for m in messages where m.role == .assistant {
            for tc in m.toolCalls {
                if let pid = tc.providerCallID, !pid.isEmpty {
                    providerIDByCallID[tc.id] = pid
                }
            }
        }

        var rawContents: [[String: Any]] = []
        var pendingFunctionResponses: [[String: Any]] = []

        func flushFunctionResponses() {
            if !pendingFunctionResponses.isEmpty {
                rawContents.append(["role": "user", "parts": pendingFunctionResponses])
                pendingFunctionResponses = []
            }
        }

        for m in messages {
            switch m.role {
            case .system: continue
            case .tool:
                var fr: [String: Any] = [
                    "name": m.toolName ?? "tool",
                    "response": ["result": m.content],
                ]
                if let cid = m.toolCallID, let pid = providerIDByCallID[cid], !pid.isEmpty {
                    fr["id"] = pid
                }
                pendingFunctionResponses.append(["functionResponse": fr])
            case .user:
                flushFunctionResponses()
                var parts: [[String: Any]] = []
                var text = m.content
                for a in m.attachments where a.kind == "text" {
                    text += "\n\n[Lampiran \(a.fileName)]\n\(a.textContent ?? "")"
                }
                if !text.isEmpty { parts.append(["text": text]) }
                for img in m.attachments where img.hasImagePayload {
                    if let b64 = img.resolvedImageBase64(), !b64.isEmpty {
                        parts.append(["inlineData": ["mimeType": "image/jpeg", "data": b64]])
                    }
                }
                if parts.isEmpty { parts.append(["text": "(kosong)"]) }
                rawContents.append(["role": "user", "parts": parts])
            case .assistant:
                flushFunctionResponses()
                var parts: [[String: Any]] = []
                if !m.content.isEmpty {
                    var textPart: [String: Any] = ["text": m.content]
                    if m.toolCalls.isEmpty, let sig = m.thoughtSignature, !sig.isEmpty {
                        textPart["thoughtSignature"] = sig
                    }
                    parts.append(textPart)
                }
                for tc in m.toolCalls {
                    var fc: [String: Any] = [
                        "name": tc.name,
                        "args": jsonObject(tc.argumentsJSON),
                    ]
                    if let pid = tc.providerCallID, !pid.isEmpty {
                        fc["id"] = pid
                    }
                    var part: [String: Any] = ["functionCall": fc]
                    if let sig = tc.thoughtSignature, !sig.isEmpty {
                        part["thoughtSignature"] = sig
                    }
                    parts.append(part)
                }
                if parts.isEmpty { parts.append(["text": "(kosong)"]) }
                rawContents.append(["role": "model", "parts": parts])
            }
        }
        flushFunctionResponses()

        var contents: [[String: Any]] = []
        for item in rawContents {
            let role = item["role"] as? String ?? ""
            let parts = item["parts"] as? [[String: Any]] ?? []
            if let lastRole = contents.last?["role"] as? String, lastRole == role,
               var prevParts = contents.last?["parts"] as? [[String: Any]] {
                prevParts.append(contentsOf: parts)
                contents[contents.count - 1]["parts"] = prevParts
            } else {
                contents.append(item)
            }
        }

        let adv = settings.advanced
        var gen: [String: Any] = [:]
        if settings.useTemperature { gen["temperature"] = settings.temperature }
        if settings.useTopP { gen["topP"] = settings.topP }
        if adv.useTopK { gen["topK"] = adv.topK }
        if settings.useMaxTokens { gen["maxOutputTokens"] = settings.maxTokens }
        if settings.usePenalties {
            gen["frequencyPenalty"] = settings.frequencyPenalty
            gen["presencePenalty"] = settings.presencePenalty
        }
        let stops = settings.stopSequences.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        if !stops.isEmpty { gen["stopSequences"] = stops }
        if let seed = Int(settings.seed) { gen["seed"] = seed }

        if !settings.reasoningEffort.isEmpty {
            let ml = profile.model.lowercased()
            if ml.contains("gemini-3") || ml.contains("gemini-4") {
                let level: String
                switch settings.reasoningEffort {
                case "low": level = "LOW"
                case "high": level = "HIGH"
                default: level = "MEDIUM"
                }
                gen["thinkingConfig"] = ["includeThoughts": true, "thinkingLevel": level]
            } else if ml.contains("2.5") || ml.contains("thinking") {
                let budget: Int
                switch settings.reasoningEffort {
                case "low": budget = 1024
                case "high": budget = 16384
                default: budget = 8192
                }
                gen["thinkingConfig"] = ["includeThoughts": true, "thinkingBudget": budget]
            }
        }

        let rfTrimmed = adv.responseFormatJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rfTrimmed.isEmpty {
            let rfObj = jsonObject(rfTrimmed)
            if rfObj["type"] as? String != "text" {
                gen["responseMimeType"] = (rfObj["responseMimeType"] as? String) ?? "application/json"
                if let schema = rfObj["responseJsonSchema"] as? [String: Any] {
                    gen["responseJsonSchema"] = schema
                } else if let schema = rfObj["schema"] as? [String: Any] {
                    gen["responseJsonSchema"] = schema
                }
            }
        }

        var body: [String: Any] = [
            "contents": contents,
            "systemInstruction": ["parts": [["text": systemPrompt]]],
            "generationConfig": gen,
        ]
        let tools = forceDisableTools ? [] :
            enabledTools(settings: settings, activeSkills: activeSkills, focusText: focusText(messages))
        if !tools.isEmpty {
            body["tools"] = [[
                "functionDeclarations": tools.map { t in
                    ["name": t.name, "description": t.description,
                     "parametersJsonSchema": jsonObject(t.parametersJSON)] as [String: Any]
                },
            ]]
            let mode: String
            switch adv.toolChoice {
            case "none": mode = "NONE"
            case "required": mode = "ANY"
            default: mode = "AUTO"
            }
            body["toolConfig"] = ["functionCallingConfig": ["mode": mode]]
        }
        return body
    }
}

// MARK: - Streaming client

enum LLMClient {
    static func stream(settings: AppSettings, profile: ProviderProfile, apiKey: String,
                       systemPrompt: String, messages: [Message],
                       activeSkills: [AgentSkill] = [],
                       isFreeGateway: Bool = false,
                       dummyBearerToken: Bool = false,
                       supportsVision: Bool = true,
                       forceDisableTools: Bool = false,
                       onDebugPayload: @escaping (String) -> Void,
                       onRawStreamLine: ((String) -> Void)? = nil) -> AsyncThrowingStream<StreamEvent, Error> {
        // RONDE139_MODEL_RESTORE_GATE: generasi ditangkap di pintu
        // stream (sebelum task jalan) agar pencatatan usage request
        // pra-restore gugur sesudah swap, bukan masuk dunia baru.
        let generation139 = PersistenceStore.currentRestoreGeneration
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (req, debug) = try PayloadBuilder.buildRequest(
                        settings: settings, profile: profile, apiKey: apiKey,
                        systemPrompt: systemPrompt, messages: messages,
                        activeSkills: activeSkills,
                        isFreeGateway: isFreeGateway,
                        dummyBearerToken: dummyBearerToken,
                        supportsVision: supportsVision,
                        forceDisableTools: forceDisableTools)
                    if settings.debugShowRawPayload {
                        onDebugPayload(debug)
                    }
                    let rawLogger: ((String) -> Void)? = settings.showRawStreamLog ? onRawStreamLine : nil
                    if settings.streamEnabled {
                        try await streamRequest(req: req, profile: profile,
                                                isFreeGateway: isFreeGateway,
                                                idleTimeout99: settings.timeoutSeconds,
                                                generation139: generation139,
                                                continuation: continuation, onRawLine: rawLogger)
                    } else {
                        try await singleRequest(req: req, profile: profile,
                                                isFreeGateway: isFreeGateway,
                                                generation139: generation139,
                                                continuation: continuation, onRawLine: rawLogger)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Ronde 27 — hardening parsing SSE

    /// Slot akumulator tool-call streaming. Satu index provider bisa punya
    /// beberapa slot bila id berubah di tengah stream (anti-tabrakan).
    private struct ToolSlot {
        var index: Int
        var record: ToolCallRecord
        /// True bila id berasal dari provider (bukan sintetis kita).
        var explicitID: Bool
        var closed = false
        /// Argumen datang dalam bentuk bukan JSON object (mis. Gemini args non-dict).
        var argsInvalid = false
    }

    private static let filteredFinishReasons: Set<String> = [
        "CONTENT_FILTER", "SAFETY", "RECITATION", "PROHIBITED_CONTENT",
        "PROHIBITED", "BLOCKLIST", "MALFORMED_FUNCTION_CALL", "REFUSAL",
    ]
    private static let truncatedFinishReasons: Set<String> = [
        "LENGTH", "MAX_TOKENS", "MAX_OUTPUT_TOKENS",
    ]

    private static func normalizedReason(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return v.isEmpty ? nil : v
    }

    private static func throwIfFiltered(reason: String?) throws {
        if let reason, filteredFinishReasons.contains(reason) {
            throw LLMError(message: "SSE_CONTENT_FILTERED: respons dihentikan filter provider (\(reason)); tool call tidak dieksekusi.")
        }
    }

    /// Ronde 28 (A3): kebijakan terminal BERSAMA streaming + single.
    /// Filter = throw; length/max_tokens bersama tool call = throw
    /// (tool belum utuh). Nol tool dieksekusi pada kedua kasus.
    private static func throwIfTerminalPolicy(reason: String?,
                                              hasToolCalls: Bool) throws {
        try throwIfFiltered(reason: reason)
        if let reason, truncatedFinishReasons.contains(reason), hasToolCalls {
            throw LLMError(message: "SSE_TRUNCATED_TOOL_CALL: respons terpotong batas token (\(reason)) saat tool call belum utuh; tool call tidak dieksekusi.")
        }
    }

    /// Validasi SEMUA tool-call sebelum satu pun di-flush: nama wajib
    /// non-kosong, argumen wajib JSON object valid ("" = "{}" sah untuk
    /// tool tanpa argumen).
    /// RONDE61_TOOL_CALL_CAPS: jumlah/nama/id/argumen tool-call
    /// respons model ber-cap; provider rusak/jahat tidak bisa
    /// mengamplify persist/konteks dengan ratusan ribu call.
    static let maxToolCalls61 = 32

    /// RONDE99_STREAM_TOOL_GATE: cap dicek SEBELUM slot baru
    /// ditambah, bukan di awal baris SSE / validasi akhir. Satu
    /// baris/respons berisi puluhan ribu tool_calls ber-id beda
    /// dulu terakumulasi O(n^2) (firstIndex per elemen) sebelum
    /// cek cap mana pun sempat jalan; Stop pun tidak menghentikan
    /// loop non-streaming.
    private static func guardToolSlotCap99(_ slots: [ToolSlot]) throws {
        guard slots.count < maxToolCalls61 else {
            throw LLMError(message: "SSE_TOO_MANY_TOOL_CALLS: tool call melewati cap \(maxToolCalls61); tidak dieksekusi.")
        }
    }

    /// RONDE99: cap dini akumulasi nama/argumen per slot; hasil
    /// akhirnya sama dengan validasi akhir (throw), hanya jauh
    /// lebih awal agar slot tunggal tidak menahan puluhan MB.
    private static func guardToolSlotSize99(_ slot: ToolSlot) throws {
        guard slot.record.name.utf8.count <= 128,
              slot.record.argumentsJSON.utf8.count <= 262_144 else {
            throw LLMError(message: "SSE_TOOL_CALL_TOO_LARGE: nama/argumen tool call melewati cap; tidak dieksekusi.")
        }
    }

    private static func validatedToolCalls(_ slots: [ToolSlot]) throws -> [ToolCallRecord] {
        guard slots.count <= maxToolCalls61 else {
            throw LLMError(message: "SSE_TOO_MANY_TOOL_CALLS: \(slots.count) tool call melewati cap \(maxToolCalls61); tidak dieksekusi.")
        }
        var out: [ToolCallRecord] = []
        var totalArgsBytes61 = 0
        // RONDE99: keunikan ID final untuk SEMUA slot, termasuk
        // tabrakan ID sintetis kita (call_0/toolu_0) dengan ID
        // eksplisit provider berikutnya. ID duplikat mengorupsi
        // pairing tool_call/result permanen di chat itu.
        var seenIDs99 = Set<String>()
        for slot in slots {
            guard seenIDs99.insert(slot.record.id).inserted else {
                throw LLMError(message: "SSE_DUPLICATE_TOOL_CALL_ID: id tool call \(slot.record.id) dipakai berulang; tidak dieksekusi.")
            }
            guard slot.record.name.utf8.count <= 128,
                  slot.record.id.utf8.count <= 256,
                  slot.record.argumentsJSON.utf8.count <= 262_144 else {
                throw LLMError(message: "SSE_TOOL_CALL_TOO_LARGE: nama/id/argumen tool call melewati cap; tidak dieksekusi.")
            }
            totalArgsBytes61 += slot.record.argumentsJSON.utf8.count
            guard totalArgsBytes61 <= 1_048_576 else {
                throw LLMError(message: "SSE_TOOL_CALL_TOO_LARGE: total argumen tool call melewati cap 1MB; tidak dieksekusi.")
            }
            var rec = slot.record
            let args = rec.argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
            let argsValid = !slot.argsInvalid && (args.isEmpty ||
                ((try? CappedJSON.parseObject(with: Data(args.utf8))) as? [String: Any]) != nil)
            guard !rec.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, argsValid else {
                throw LLMError(message: "SSE_INVALID_TOOL_CALL: tool call rusak (nama kosong atau argumen bukan JSON object valid) tidak dieksekusi.")
            }
            if args.isEmpty { rec.argumentsJSON = "{}" }
            out.append(rec)
        }
        return out
    }

    private static func streamRequest(req: URLRequest, profile: ProviderProfile,
                                      isFreeGateway: Bool = false,
                                      idleTimeout99: Double = 120,
                                      generation139: Int,
                                      continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation,
                                      onRawLine: ((String) -> Void)?) async throws {
        let kind = profile.kind
        // RONDE33_C13_LLM_BUCKET_MATCH: sebelum prompt/key keluar,
        // gratis wajib publik murni, profil user wajib sekelas bucket
        // (publik->privat rebinding ditolak; LAN/ts.net sah tetap jalan).
        // Redirect per hop dijaga LLMRedirectGuard same-origin di bawah.
        if let host = req.url?.host {
            if isFreeGateway { try await LocalTools.assertHostResolvesPublic(host) }
            else { try await LocalTools.assertResolvedBucketMatches(host: host) }
        }
        // Ronde 22: redirect gratis 0 hop, profil user maks 2 same-origin.
        let redirectGuard = LLMRedirectGuard(maxHops: isFreeGateway ? 0 : 2)
        let (bytes, response) = try await URLSession.shared.bytes(for: req, delegate: redirectGuard)
        let httpResp = response as? HTTPURLResponse
        let status = httpResp?.statusCode ?? 0
        let limitHeaders = RateLimitHeaders.parse(httpResp)
        if !(200...299).contains(status) {
            var body = ""
            // Ronde 13: body error dibaca ber-cap truncating (baris +
            // total 8KB) supaya status HTTP tidak tertutup cap dan
            // baris raksasa tidak dibuffer utuh.
            for try await line in CappedNetwork.cappedLines(
                bytes: bytes, maxLineBytes: 8192, maxTotalBytes: 8192,
                truncateOnCap: true) {
                body += line + "\n"
                if body.count > 4000 { break }
            }
            let msg = "HTTP \(status)\n\(String(body.prefix(2000)))"
            await ModelUsageStore.shared.recordError(
                provider: profile.name, model: profile.model, statusCode: status,
                message: msg, retryAfterSeconds: limitHeaders.retryAfter,
                limitHeaderInfo: limitHeaders.info, limitResetAt: limitHeaders.resetAt,
                generation139: generation139)
            throw LLMError(message: msg, statusCode: status,
                           retryAfterSeconds: limitHeaders.retryAfter,
                           limitHeaderInfo: limitHeaders.info,
                           limitResetAt: limitHeaders.resetAt)
        }
        var collectedUsage: TokenUsage? = nil
        // Ronde 27: akumulator tool-call terpadu berbentuk slot agar index
        // sama dengan id berbeda tidak saling menimpa/menggabung.
        var toolSlots: [ToolSlot] = []
        var anthropicThinking: [Int: ThinkingBlock] = [:]
        var pendingGeminiSig: String?
        var currentEvent = ""
        var thinkFilter = ThinkTagStreamFilter()
        // Sinyal selesai terminal: OpenAI [DONE]/finish_reason non-nil,
        // Anthropic message_stop, Gemini finishReason terminal.
        var sawTerminalSignal = false
        // Ronde 28 (A3): sesudah chunk terminal, delta teks/reasoning/
        // tool chunk berikutnya diabaikan; usage tetap dicatat.
        var terminalContentClosed = false
        var truncated = false
        var sawMeaningfulText = false
        func noteYieldedText(_ events: [StreamEvent]) {
            for ev in events {
                if case .text(let t) = ev,
                   !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    sawMeaningfulText = true
                }
            }
        }

        // Ronde 13: cap per baris 2MB + total 32MB ditegakkan SEBELUM
        // baris utuh terbentuk (jalur .lines lama membuffer baris
        // raksasa tanpa newline ke RAM tanpa batas).
        // RONDE99_STREAM_IDLE_GATE: timeoutInterval URLSession
        // adalah timer idle transport; komentar keepalive SSE
        // berkala membuatnya tidak pernah tercapai dan run macet
        // tak terbatas (isGenerating + keep-alive baterai).
        // Deadline idle-data (hanya baris data: yang me-reset,
        // ping Anthropic sah ikut me-reset) + cap total 30 menit
        // menutup drip komentar maupun drip data.
        let streamStart99 = Date()
        var lastDataAt99 = streamStart99
        let idleLimit99 = min(max(idleTimeout99, 30), 600)
        for try await line in CappedNetwork.cappedLines(
            bytes: bytes,
            maxLineBytes: CappedNetwork.llmStreamLineMaxBytes,
            maxTotalBytes: CappedNetwork.llmStreamMaxBytes) {
            try Task.checkCancellation()
            if line.hasPrefix("data:") { lastDataAt99 = Date() }
            if Date().timeIntervalSince(lastDataAt99) > idleLimit99
                || Date().timeIntervalSince(streamStart99) > 1_800 {
                throw LLMError(message: "SSE_IDLE_TIMEOUT: stream tidak menghasilkan data bermakna; dihentikan.", statusCode: 408)
            }
            // RONDE61_TOOL_CALL_CAPS: berhenti dini, akumulasi slot
            // + cek duplikat O(n^2) tidak tumbuh tanpa batas.
            if toolSlots.count > Self.maxToolCalls61 {
                throw LLMError(message: "SSE_TOO_MANY_TOOL_CALLS: tool call stream melewati cap \(Self.maxToolCalls61); tidak dieksekusi.")
            }
            if !line.isEmpty { onRawLine?(String(line.prefix(600))) }
            // Baris komentar SSE (": ...") dan baris kosong diabaikan.
            if line.hasPrefix(":") { continue }
            if line.hasPrefix("event:") {
                currentEvent = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard line.hasPrefix("data:") else { continue }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload.isEmpty { continue }
            if payload == "[DONE]" {
                if kind == .openAI { sawTerminalSignal = true }
                break
            }
            // A3: chunk sesudah terminal hanya boleh menyumbang usage
            // (dan message_stop Anthropic); delta apa pun diabaikan,
            // termasuk chunk rusak/error sesudah terminal.
            if terminalContentClosed {
                if let data = payload.data(using: .utf8),
                   let obj = try? CappedJSON.parseObject(with: data) as? [String: Any] {
                    if let u = Self.parseUsage(obj: obj, kind: kind) {
                        if kind == .anthropic, var prev = collectedUsage {
                            if u.inputTokens > 0 { prev.inputTokens = u.inputTokens }
                            if u.outputTokens > 0 { prev.outputTokens = u.outputTokens }
                            prev.totalTokens = min(prev.inputTokens + prev.outputTokens, 4_000_000)
                            collectedUsage = prev
                        } else {
                            collectedUsage = u
                        }
                    }
                    if kind == .anthropic,
                       (obj["type"] as? String ?? currentEvent) == "message_stop" {
                        sawTerminalSignal = true
                    }
                }
                continue
            }
            // Ronde 27: chunk data non-kosong yang gagal parse adalah
            // stream rusak, bukan chunk yang boleh dibuang diam-diam.
            guard let data = payload.data(using: .utf8),
                  let obj = try? CappedJSON.parseObject(with: data) as? [String: Any] else {
                throw LLMError(message: "SSE_MALFORMED_JSON_CHUNK: chunk data SSE bukan JSON object valid; stream dihentikan, tool call tidak dieksekusi.")
            }
            if let err = obj["error"] as? [String: Any] {
                let errCode = (err["code"] as? NSNumber)?.intValue
                throw LLMError(message: "Error dari provider: \(err["message"] as? String ?? "\(err)")",
                               statusCode: errCode)
            }
            if let errText = obj["error"] as? String, !errText.isEmpty {
                throw LLMError(message: "Error dari provider: \(errText)")
            }
            if let u = Self.parseUsage(obj: obj, kind: kind) {
                // Anthropic: input di message_start, output di message_delta -> gabung.
                // OpenAI/Gemini: nilai kumulatif terakhir menang.
                if kind == .anthropic, var prev = collectedUsage {
                    if u.inputTokens > 0 { prev.inputTokens = u.inputTokens }
                    if u.outputTokens > 0 { prev.outputTokens = u.outputTokens }
                    prev.totalTokens = min(prev.inputTokens + prev.outputTokens, 4_000_000)
                    collectedUsage = prev
                } else {
                    collectedUsage = u
                }
            }
            switch kind {
            case .openAI:
                let choice = (obj["choices"] as? [[String: Any]])?.first
                let finish = Self.normalizedReason(choice?["finish_reason"] as? String)
                // Filter dicek sebelum delta chunk ini di-yield/diakumulasi.
                try Self.throwIfFiltered(reason: finish)
                if let finish {
                    sawTerminalSignal = true
                    // Delta chunk terminal ini tetap diproses; chunk
                    // sesudahnya hanya usage (A3).
                    terminalContentClosed = true
                    if Self.truncatedFinishReasons.contains(finish) { truncated = true }
                }
                // Chunk usage-only / finish-only tanpa delta tetap sah;
                // stream lanjut dibaca sampai [DONE]/EOF (usage menyusul).
                guard let delta = choice?["delta"] as? [String: Any] else { continue }
                if let refusal = delta["refusal"] as? String, !refusal.isEmpty {
                    throw LLMError(message: "SSE_CONTENT_FILTERED: provider menolak permintaan (refusal); tool call tidak dieksekusi.")
                }
                for key in ["reasoning_content", "reasoning"] {
                    if let r = delta[key] as? String, !r.isEmpty {
                        continuation.yield(.reasoning(r))
                        break
                    }
                }
                if let text = delta["content"] as? String, !text.isEmpty {
                    let events = thinkFilter.feed(text)
                    noteYieldedText(events)
                    for ev in events {
                        continuation.yield(ev)
                    }
                }
                if let calls = delta["tool_calls"] as? [[String: Any]] {
                    for call in calls {
                        let idx = (call["index"] as? NSNumber)?.intValue ?? 0
                        let incomingID = (call["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        let slotPos: Int
                        if let incomingID {
                            if let existing = toolSlots.firstIndex(where: {
                                $0.explicitID && $0.record.id == incomingID
                            }) {
                                // Id yang sama di index berbeda = tabrakan.
                                guard toolSlots[existing].index == idx else {
                                    throw LLMError(message: "SSE_DUPLICATE_TOOL_CALL_ID: id tool call \(incomingID) dipakai di index berbeda; tool call tidak dieksekusi.")
                                }
                                slotPos = existing
                            } else if let synthetic = toolSlots.lastIndex(where: {
                                $0.index == idx && !$0.explicitID
                            }) {
                                // Slot sintetis di index ini mengadopsi id asli.
                                toolSlots[synthetic].record.id = incomingID
                                toolSlots[synthetic].explicitID = true
                                slotPos = synthetic
                            } else {
                                // Index sama, id berbeda dari slot aktif:
                                // buka slot baru, jangan gabung nama/argumen.
                                try Self.guardToolSlotCap99(toolSlots) // RONDE99
                                toolSlots.append(ToolSlot(
                                    index: idx,
                                    record: ToolCallRecord(id: incomingID, name: "", argumentsJSON: ""),
                                    explicitID: true))
                                slotPos = toolSlots.count - 1
                            }
                        } else if let active = toolSlots.lastIndex(where: { $0.index == idx }) {
                            slotPos = active
                        } else {
                            try Self.guardToolSlotCap99(toolSlots) // RONDE99
                            toolSlots.append(ToolSlot(
                                index: idx,
                                record: ToolCallRecord(id: "call_\(idx)", name: "", argumentsJSON: ""),
                                explicitID: false))
                            slotPos = toolSlots.count - 1
                        }
                        if let fn = call["function"] as? [String: Any] {
                            if let n = fn["name"] as? String, !n.isEmpty {
                                toolSlots[slotPos].record.name += n
                            }
                            if let a = fn["arguments"] as? String {
                                toolSlots[slotPos].record.argumentsJSON += a
                            } else if let aDict = fn["arguments"] as? [String: Any],
                                      let aData = try? SafeJSON103.data(withJSONObject: aDict) {
                                toolSlots[slotPos].record.argumentsJSON += String(decoding: aData, as: UTF8.self)
                            }
                            try Self.guardToolSlotSize99(toolSlots[slotPos]) // RONDE99
                        }
                    }
                }
            case .anthropic:
                let type = obj["type"] as? String ?? currentEvent
                switch type {
                case "message_start":
                    let stop = Self.normalizedReason(
                        (obj["message"] as? [String: Any])?["stop_reason"] as? String)
                    try Self.throwIfFiltered(reason: stop)
                case "message_delta":
                    let stop = Self.normalizedReason(
                        (obj["delta"] as? [String: Any])?["stop_reason"] as? String)
                    try Self.throwIfFiltered(reason: stop)
                    if let stop {
                        if Self.truncatedFinishReasons.contains(stop) {
                            truncated = true
                        }
                        // A3: konten sesudah stop_reason diabaikan,
                        // tetapi message_stop tetap wajib (sawTerminal
                        // hanya dari message_stop/[DONE] jalur ini).
                        terminalContentClosed = true
                    }
                case "message_stop":
                    sawTerminalSignal = true
                    terminalContentClosed = true
                case "content_block_start":
                    let idx = (obj["index"] as? NSNumber)?.intValue ?? 0
                    if let block = obj["content_block"] as? [String: Any] {
                        switch block["type"] as? String {
                        case "tool_use":
                            let incomingID = (block["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                            if let incomingID,
                               let existing = toolSlots.firstIndex(where: {
                                   $0.explicitID && $0.record.id == incomingID
                               }) {
                                guard toolSlots[existing].index == idx else {
                                    throw LLMError(message: "SSE_DUPLICATE_TOOL_CALL_ID: id tool call \(incomingID) dipakai di index berbeda; tool call tidak dieksekusi.")
                                }
                                // Start ulang slot yang sama: argumen yang
                                // sudah terakumulasi tidak direset.
                                if toolSlots[existing].record.name.isEmpty {
                                    toolSlots[existing].record.name = block["name"] as? String ?? ""
                                }
                                toolSlots[existing].closed = false
                            } else {
                                // Index sama id berbeda = slot baru; slot
                                // lama dipertahankan untuk di-flush.
                                let syntheticID = toolSlots.contains(where: { $0.record.id == "toolu_\(idx)" })
                                    ? "toolu_\(idx)_\(toolSlots.count)" : "toolu_\(idx)"
                                try Self.guardToolSlotCap99(toolSlots) // RONDE99
                                toolSlots.append(ToolSlot(
                                    index: idx,
                                    record: ToolCallRecord(
                                        id: incomingID ?? syntheticID,
                                        name: block["name"] as? String ?? "",
                                        argumentsJSON: ""),
                                    explicitID: incomingID != nil))
                            }
                        case "thinking":
                            let initialThinking = block["thinking"] as? String ?? ""
                            let initialSig = block["signature"] as? String ?? ""
                            anthropicThinking[idx] = ThinkingBlock(
                                type: "thinking",
                                thinking: initialThinking,
                                signature: initialSig)
                            if !initialThinking.isEmpty {
                                continuation.yield(.reasoning(initialThinking))
                            }
                        case "redacted_thinking":
                            anthropicThinking[idx] = ThinkingBlock(
                                type: "redacted_thinking",
                                data: block["data"] as? String ?? "")
                        default:
                            break
                        }
                    }
                case "content_block_delta":
                    guard let delta = obj["delta"] as? [String: Any] else { continue }
                    switch delta["type"] as? String {
                    case "text_delta":
                        if let t = delta["text"] as? String, !t.isEmpty {
                            noteYieldedText([.text(t)])
                            continuation.yield(.text(t))
                        }
                    case "thinking_delta":
                        let idx = (obj["index"] as? NSNumber)?.intValue ?? 0
                        if let t = delta["thinking"] as? String, !t.isEmpty {
                            // RONDE99: append in-place; pola
                            // (lama ?? "") + chunk menyalin ulang
                            // seluruh reasoning tiap token (O(n^2)).
                            var tb = anthropicThinking.removeValue(forKey: idx)
                                ?? ThinkingBlock(type: "thinking", thinking: "", signature: "")
                            if tb.thinking == nil { tb.thinking = "" }
                            tb.thinking?.append(t)
                            anthropicThinking[idx] = tb
                            continuation.yield(.reasoning(t))
                        }
                    case "signature_delta":
                        let idx = (obj["index"] as? NSNumber)?.intValue ?? 0
                        if let sig = delta["signature"] as? String, !sig.isEmpty {
                            var tb = anthropicThinking.removeValue(forKey: idx) // RONDE99
                                ?? ThinkingBlock(type: "thinking", thinking: "", signature: "")
                            if tb.signature == nil { tb.signature = "" }
                            tb.signature?.append(sig)
                            anthropicThinking[idx] = tb
                        }
                    case "input_json_delta":
                        let partial = delta["partial_json"] as? String ?? ""
                        if obj["index"] != nil {
                            let idx = (obj["index"] as? NSNumber)?.intValue ?? 0
                            // Index eksplisit tak dikenal: jangan tempel
                            // ke slot lain (mengorupsi argumen), gagal keras.
                            guard let pos = toolSlots.lastIndex(where: { $0.index == idx }) else {
                                throw LLMError(message: "SSE_UNKNOWN_TOOL_BLOCK_INDEX: input_json_delta index \(idx) tanpa content_block tool_use yang cocok; tool call tidak dieksekusi.")
                            }
                            toolSlots[pos].record.argumentsJSON += partial
                            try Self.guardToolSlotSize99(toolSlots[pos]) // RONDE99
                        } else if let pos = toolSlots.lastIndex(where: { !$0.closed }) {
                            // Index hilang dari gateway: slot tool aktif
                            // terakhir adalah satu-satunya yang cocok.
                            toolSlots[pos].record.argumentsJSON += partial
                            try Self.guardToolSlotSize99(toolSlots[pos]) // RONDE99
                        } else {
                            throw LLMError(message: "SSE_UNKNOWN_TOOL_BLOCK_INDEX: input_json_delta tanpa index dan tanpa slot tool aktif; tool call tidak dieksekusi.")
                        }
                    default: break
                    }
                case "content_block_stop":
                    if let idx = (obj["index"] as? NSNumber)?.intValue,
                       let pos = toolSlots.lastIndex(where: { $0.index == idx }) {
                        toolSlots[pos].closed = true
                    }
                case "error":
                    throw LLMError(message: "Error Anthropic: \(obj)")
                default: break
                }
            case .gemini:
                if let feedback = obj["promptFeedback"] as? [String: Any],
                   let block = Self.normalizedReason(feedback["blockReason"] as? String),
                   block != "BLOCK_REASON_UNSPECIFIED" {
                    throw LLMError(message: "SSE_CONTENT_FILTERED: prompt diblokir filter provider (\(block)); tool call tidak dieksekusi.")
                }
                let candidate = (obj["candidates"] as? [[String: Any]])?.first
                let finish = Self.normalizedReason(candidate?["finishReason"] as? String)
                // Filter dicek sebelum parts chunk ini di-yield/diakumulasi,
                // termasuk kandidat tanpa content (blokir safety).
                try Self.throwIfFiltered(reason: finish)
                if let finish, finish != "FINISH_REASON_UNSPECIFIED" {
                    sawTerminalSignal = true
                    terminalContentClosed = true
                    if Self.truncatedFinishReasons.contains(finish) { truncated = true }
                }
                guard let content = candidate?["content"] as? [String: Any],
                      let parts = content["parts"] as? [[String: Any]] else { continue }
                for part in parts {
                    let partSig = part["thoughtSignature"] as? String
                    if let text = part["text"] as? String, !text.isEmpty {
                        if (part["thought"] as? Bool) == true {
                            continuation.yield(.reasoning(text))
                            if let sig = partSig, !sig.isEmpty { pendingGeminiSig = sig }
                        } else {
                            noteYieldedText([.text(text)])
                            continuation.yield(.text(text))
                            if let sig = partSig ?? pendingGeminiSig, !sig.isEmpty {
                                continuation.yield(.thoughtSignature(sig))
                                pendingGeminiSig = nil
                            }
                        }
                    } else if part["functionCall"] == nil, let sig = partSig, !sig.isEmpty {
                        if (part["thought"] as? Bool) == true {
                            pendingGeminiSig = sig
                        } else {
                            continuation.yield(.thoughtSignature(sig))
                            pendingGeminiSig = nil
                        }
                    }
                    if let fc = part["functionCall"] as? [String: Any] {
                        // Ronde 27: functionCall Gemini DIBUFFER, tidak
                        // langsung di-yield, agar filter/truncation/EOF
                        // sesudahnya tidak mengeksekusi call yang belum sah.
                        var argsInvalid = false
                        let argsJSON: String
                        if let rawArgs = fc["args"] {
                            if let args = rawArgs as? [String: Any],
                               let argsData = try? SafeJSON103.data(withJSONObject: args) {
                                argsJSON = String(decoding: argsData, as: UTF8.self)
                            } else {
                                argsInvalid = true
                                argsJSON = ""
                            }
                        } else {
                            argsJSON = "{}"
                        }
                        let rawID = fc["id"] as? String
                        let providerID = (rawID?.isEmpty == false) ? rawID : nil
                        if let providerID,
                           toolSlots.contains(where: { $0.explicitID && $0.record.id == providerID }) {
                            throw LLMError(message: "SSE_DUPLICATE_TOOL_CALL_ID: id tool call \(providerID) dipakai berulang; tool call tidak dieksekusi.")
                        }
                        let callID = providerID ?? "gemini_\(UUID().uuidString.prefix(8))"
                        let effectiveSig = partSig ?? pendingGeminiSig
                        pendingGeminiSig = nil
                        try Self.guardToolSlotCap99(toolSlots) // RONDE99
                        toolSlots.append(ToolSlot(
                            index: toolSlots.count,
                            record: ToolCallRecord(
                                id: callID,
                                name: fc["name"] as? String ?? "",
                                argumentsJSON: argsJSON,
                                providerCallID: providerID,
                                thoughtSignature: effectiveSig),
                            explicitID: providerID != nil,
                            argsInvalid: argsInvalid))
                    }
                }
            }
        }
        // Ronde 27: EOF tanpa sinyal selesai = stream terpotong di tengah;
        // tool-call yang terakumulasi tidak boleh di-flush/dieksekusi.
        guard sawTerminalSignal else {
            throw LLMError(message: "SSE_UNEXPECTED_EOF: stream berakhir tanpa sinyal selesai provider; tool call tidak dieksekusi.")
        }
        if truncated {
            try Self.throwIfTerminalPolicy(reason: "LENGTH",
                                           hasToolCalls: !toolSlots.isEmpty)
        }
        // Validasi semua tool-call dulu; satu rusak = tidak ada yang di-flush.
        let validatedCalls = try Self.validatedToolCalls(toolSlots)
        let flushedThink = thinkFilter.flush()
        noteYieldedText(flushedThink)
        for ev in flushedThink {
            continuation.yield(ev)
        }
        for (_, tb) in anthropicThinking.sorted(by: { $0.key < $1.key }) {
            if tb.type == "redacted_thinking", !(tb.data ?? "").isEmpty {
                continuation.yield(.thinkingBlock(tb))
            } else if tb.type == "thinking", !(tb.signature ?? "").isEmpty {
                continuation.yield(.thinkingBlock(tb))
            }
        }
        for rec in validatedCalls {
            continuation.yield(.toolCall(rec))
        }
        if truncated && sawMeaningfulText {
            continuation.yield(.text("\n\n⚠️ [Respons terpotong batas token]"))
        }
        if let collectedUsage, !collectedUsage.isEmpty {
            continuation.yield(.usage(collectedUsage))
        }
        await ModelUsageStore.shared.recordSuccess(
            provider: profile.name, model: profile.model, usage: collectedUsage,
            limitHeaderInfo: limitHeaders.info, limitResetAt: limitHeaders.resetAt,
            generation139: generation139)
    }

    private static func parseUsage(obj: [String: Any], kind: ProviderKind) -> TokenUsage? {
        func intVal(_ dict: [String: Any]?, _ key: String) -> Int {
            // Ronde 22: delta token per respons di-clamp 0...2.000.000.
            min(max((dict?[key] as? NSNumber)?.intValue ?? 0, 0), 2_000_000)
        }
        switch kind {
        case .openAI:
            guard let u = obj["usage"] as? [String: Any] else { return nil }
            let usage = TokenUsage(inputTokens: intVal(u, "prompt_tokens"),
                                   outputTokens: intVal(u, "completion_tokens"),
                                   totalTokens: intVal(u, "total_tokens"))
            return usage.isEmpty ? nil : usage
        case .anthropic:
            let u = (obj["usage"] as? [String: Any])
                ?? ((obj["message"] as? [String: Any])?["usage"] as? [String: Any])
            guard let u else { return nil }
            let usage = TokenUsage(inputTokens: intVal(u, "input_tokens"),
                                   outputTokens: intVal(u, "output_tokens"),
                                   totalTokens: 0)
            return usage.isEmpty ? nil : usage
        case .gemini:
            guard let u = obj["usageMetadata"] as? [String: Any] else { return nil }
            let usage = TokenUsage(inputTokens: intVal(u, "promptTokenCount"),
                                   outputTokens: intVal(u, "candidatesTokenCount"),
                                   totalTokens: intVal(u, "totalTokenCount"))
            return usage.isEmpty ? nil : usage
        }
    }

    private static func singleRequest(req: URLRequest, profile: ProviderProfile,
                                      isFreeGateway: Bool = false,
                                      generation139: Int,
                                      continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation,
                                      onRawLine: ((String) -> Void)?) async throws {
        let kind = profile.kind
        // RONDE58_DNS_NO_DOUBLE_PREFLIGHT: gate DNS tunggal di
        // CappedNetwork hostPolicy di bawah (kebijakan sama persis,
        // sebelum request keluar); preflight pemanggil dihapus.
        // Ronde 12: cap 16MB strict, respons raksasa tidak OOM.
        let (data, response) = try await CappedNetwork.data(for: req, maxBytes: CappedNetwork.llmResponseMaxBytes,
            maxRedirectHops: isFreeGateway ? 0 : 2,
            hostPolicy: isFreeGateway ? .publicOnly : .bucketMatch) // RONDE33_C13_LLM_BUCKET_MATCH
        let httpResp = response as? HTTPURLResponse
        let status = httpResp?.statusCode ?? 0
        let rawText = String(decoding: data, as: UTF8.self)
        if !rawText.isEmpty { onRawLine?(String(rawText.prefix(1000))) }
        let limitHeaders = RateLimitHeaders.parse(httpResp)
        guard (200...299).contains(status) else {
            let msg = "HTTP \(status)\n\(String(rawText.prefix(2000)))"
            await ModelUsageStore.shared.recordError(
                provider: profile.name, model: profile.model, statusCode: status,
                message: msg, retryAfterSeconds: limitHeaders.retryAfter,
                limitHeaderInfo: limitHeaders.info, limitResetAt: limitHeaders.resetAt,
                generation139: generation139)
            throw LLMError(message: msg, statusCode: status,
                           retryAfterSeconds: limitHeaders.retryAfter,
                           limitHeaderInfo: limitHeaders.info,
                           limitResetAt: limitHeaders.resetAt)
        }
        guard let obj = try? CappedJSON.parseObject(with: data) as? [String: Any] else {
            throw LLMError(message: "Respons bukan JSON valid.")
        }
        if let err = obj["error"] as? [String: Any] {
            throw LLMError(message: "Error dari provider: \(err["message"] as? String ?? "\(err)")",
                           statusCode: (err["code"] as? NSNumber)?.intValue)
        }
        if let errText = obj["error"] as? String, !errText.isEmpty {
            throw LLMError(message: "Error dari provider: \(errText)")
        }

        // Ronde 28 (A3): finish/stop reason dibaca dan kebijakan
        // terminal bersama ditegakkan SEBELUM yield teks/tool/usage
        // apa pun. Filter atau length/max_tokens+tool = throw, nol
        // tool dieksekusi. Respons normal + tool tetap jalan.
        var toolSlots: [ToolSlot] = []
        var textEvents: [StreamEvent] = []
        switch kind {
        case .openAI:
            let choice = (obj["choices"] as? [[String: Any]])?.first
            let finish = Self.normalizedReason(choice?["finish_reason"] as? String)
            let msg = choice?["message"] as? [String: Any]
            if let refusal = msg?["refusal"] as? String, !refusal.isEmpty {
                throw LLMError(message: "SSE_CONTENT_FILTERED: provider menolak permintaan (refusal); tool call tidak dieksekusi.")
            }
            let rawCalls = (msg?["tool_calls"] as? [[String: Any]]) ?? []
            try Self.throwIfTerminalPolicy(reason: finish,
                                           hasToolCalls: !rawCalls.isEmpty)
            for key in ["reasoning_content", "reasoning"] {
                if let r = msg?[key] as? String, !r.isEmpty {
                    textEvents.append(.reasoning(r))
                    break
                }
            }
            if let text = msg?["content"] as? String, !text.isEmpty {
                var filter = ThinkTagStreamFilter()
                textEvents.append(contentsOf: filter.feed(text) + filter.flush())
            }
            for (idx, call) in rawCalls.enumerated() {
                let fn = call["function"] as? [String: Any]
                let rawArgs = (fn?["arguments"] as? String) ?? ""
                let providerID = (call["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                if let providerID,
                   toolSlots.contains(where: { $0.explicitID && $0.record.id == providerID }) {
                    throw LLMError(message: "SSE_DUPLICATE_TOOL_CALL_ID: id tool call \(providerID) dipakai berulang; tool call tidak dieksekusi.")
                }
                try Self.guardToolSlotCap99(toolSlots) // RONDE99
                toolSlots.append(ToolSlot(
                    index: idx,
                    record: ToolCallRecord(
                        id: providerID ?? UUID().uuidString,
                        name: fn?["name"] as? String ?? "",
                        argumentsJSON: rawArgs),
                    explicitID: providerID != nil))
            }
        case .anthropic:
            let stop = Self.normalizedReason(obj["stop_reason"] as? String)
            let blocks = (obj["content"] as? [[String: Any]]) ?? []
            let hasTools = blocks.contains { ($0["type"] as? String) == "tool_use" }
            try Self.throwIfTerminalPolicy(reason: stop, hasToolCalls: hasTools)
            for block in blocks {
                switch block["type"] as? String {
                case "text":
                    if let t = block["text"] as? String, !t.isEmpty {
                        textEvents.append(.text(t))
                    }
                case "thinking":
                    let t = block["thinking"] as? String ?? ""
                    let sig = block["signature"] as? String ?? ""
                    if !t.isEmpty { textEvents.append(.reasoning(t)) }
                    if !sig.isEmpty {
                        textEvents.append(.thinkingBlock(
                            ThinkingBlock(type: "thinking", thinking: t, signature: sig)))
                    }
                case "redacted_thinking":
                    if let d = block["data"] as? String, !d.isEmpty {
                        textEvents.append(.thinkingBlock(
                            ThinkingBlock(type: "redacted_thinking", data: d)))
                    }
                case "tool_use":
                    var argsInvalid = false
                    let argsJSON: String
                    if let rawInput = block["input"] {
                        if let input = rawInput as? [String: Any],
                           let d = try? SafeJSON103.data(withJSONObject: input) {
                            argsJSON = String(decoding: d, as: UTF8.self)
                        } else {
                            argsInvalid = true
                            argsJSON = ""
                        }
                    } else {
                        argsJSON = "{}"
                    }
                    let providerID = (block["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    if let providerID,
                       toolSlots.contains(where: { $0.explicitID && $0.record.id == providerID }) {
                        throw LLMError(message: "SSE_DUPLICATE_TOOL_CALL_ID: id tool call \(providerID) dipakai berulang; tool call tidak dieksekusi.")
                    }
                    try Self.guardToolSlotCap99(toolSlots) // RONDE99
                    toolSlots.append(ToolSlot(
                        index: toolSlots.count,
                        record: ToolCallRecord(
                            id: providerID ?? UUID().uuidString,
                            name: block["name"] as? String ?? "",
                            argumentsJSON: argsJSON),
                        explicitID: providerID != nil,
                        argsInvalid: argsInvalid))
                default: break
                }
            }
        case .gemini:
            if let feedback = obj["promptFeedback"] as? [String: Any],
               let block = Self.normalizedReason(feedback["blockReason"] as? String),
               block != "BLOCK_REASON_UNSPECIFIED" {
                throw LLMError(message: "SSE_CONTENT_FILTERED: prompt diblokir filter provider (\(block)); tool call tidak dieksekusi.")
            }
            let candidate = (obj["candidates"] as? [[String: Any]])?.first
            let finish = Self.normalizedReason(candidate?["finishReason"] as? String)
            let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            let hasTools = parts.contains { $0["functionCall"] != nil }
            try Self.throwIfTerminalPolicy(
                reason: finish == "FINISH_REASON_UNSPECIFIED" ? nil : finish,
                hasToolCalls: hasTools)
            var pendingGeminiSig: String?
            for part in parts {
                let partSig = part["thoughtSignature"] as? String
                if let t = part["text"] as? String, !t.isEmpty {
                    if (part["thought"] as? Bool) == true {
                        textEvents.append(.reasoning(t))
                        if let sig = partSig, !sig.isEmpty { pendingGeminiSig = sig }
                    } else {
                        textEvents.append(.text(t))
                        if let sig = partSig ?? pendingGeminiSig, !sig.isEmpty {
                            textEvents.append(.thoughtSignature(sig))
                            pendingGeminiSig = nil
                        }
                    }
                } else if part["functionCall"] == nil, let sig = partSig, !sig.isEmpty {
                    if (part["thought"] as? Bool) == true {
                        pendingGeminiSig = sig
                    } else {
                        textEvents.append(.thoughtSignature(sig))
                        pendingGeminiSig = nil
                    }
                }
                if let fc = part["functionCall"] as? [String: Any] {
                    var argsInvalid = false
                    let argsJSON: String
                    if let rawArgs = fc["args"] {
                        if let args = rawArgs as? [String: Any],
                           let d = try? SafeJSON103.data(withJSONObject: args) {
                            argsJSON = String(decoding: d, as: UTF8.self)
                        } else {
                            argsInvalid = true
                            argsJSON = ""
                        }
                    } else {
                        argsJSON = "{}"
                    }
                    let rawID = fc["id"] as? String
                    let providerID = (rawID?.isEmpty == false) ? rawID : nil
                    if let providerID,
                       toolSlots.contains(where: { $0.explicitID && $0.record.id == providerID }) {
                        throw LLMError(message: "SSE_DUPLICATE_TOOL_CALL_ID: id tool call \(providerID) dipakai berulang; tool call tidak dieksekusi.")
                    }
                    let effectiveSig = partSig ?? pendingGeminiSig
                    pendingGeminiSig = nil
                    try Self.guardToolSlotCap99(toolSlots) // RONDE99
                    toolSlots.append(ToolSlot(
                        index: toolSlots.count,
                        record: ToolCallRecord(
                            id: providerID ?? "gemini_\(UUID().uuidString.prefix(8))",
                            name: fc["name"] as? String ?? "",
                            argumentsJSON: argsJSON,
                            providerCallID: providerID,
                            thoughtSignature: effectiveSig),
                        explicitID: providerID != nil,
                        argsInvalid: argsInvalid))
                }
            }
        }

        // Semua tool divalidasi dulu; satu rusak = tidak ada yield.
        let validatedCalls = try Self.validatedToolCalls(toolSlots)
        for ev in textEvents {
            continuation.yield(ev)
        }
        for rec in validatedCalls {
            continuation.yield(.toolCall(rec))
        }
        if let usage = Self.parseUsage(obj: obj, kind: kind), !usage.isEmpty {
            continuation.yield(.usage(usage))
            await ModelUsageStore.shared.recordSuccess(
                provider: profile.name, model: profile.model, usage: usage,
                limitHeaderInfo: limitHeaders.info, limitResetAt: limitHeaders.resetAt,
                generation139: generation139)
        } else {
            await ModelUsageStore.shared.recordSuccess(
                provider: profile.name, model: profile.model, usage: nil,
                limitHeaderInfo: limitHeaders.info, limitResetAt: limitHeaders.resetAt,
                generation139: generation139)
        }
    }

    /// Adaptor normalizer fallback untuk model yang mengeluarkan `<tool_call>{"name":...,"arguments":...}</tool_call>` di teks.
    static func extractInlineXMLToolCalls(from content: String) -> (cleanedContent: String, calls: [ToolCallRecord]) {
        // RONDE99_INLINE_TOOL_GATE: cap ukuran SEBELUM regex;
        // pola lazy tanpa tag penutup backtracking kuadratik di
        // MainActor (UI + tombol Stop membeku). Fail-closed:
        // teks raksasa tampil apa adanya, tidak dieksekusi.
        guard content.utf8.count <= 262_144 else { return (content, []) }
        guard content.range(of: "<tool_call>", options: .caseInsensitive) != nil else {
            return (content, [])
        }
        guard let regex = try? NSRegularExpression(
            pattern: #"<tool_call>\s*(\{[\s\S]*?\})\s*</tool_call>"#,
            options: [.caseInsensitive]
        ) else {
            return (content, [])
        }
        let nsRange = NSRange(content.startIndex..<content.endIndex, in: content)
        let matches = regex.matches(in: content, options: [], range: nsRange)
        guard !matches.isEmpty else { return (content, []) }

        // RONDE61_TOOL_CALL_CAPS: inline XML juga ber-cap.
        guard matches.count <= maxToolCalls61 else { return (content, []) }
        var extracted: [ToolCallRecord] = []
        for (idx, m) in matches.enumerated() where m.numberOfRanges >= 2 {
            guard let jsonRange = Range(m.range(at: 1), in: content) else { continue }
            let rawJSON = String(content[jsonRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = rawJSON.data(using: .utf8),
                  let obj = try? CappedJSON.parseObject(with: data) as? [String: Any],
                  let fnName = (obj["name"] as? String) ?? ((obj["function"] as? [String: Any])?["name"] as? String),
                  !fnName.isEmpty else {
                continue
            }
            let rawArgsAny = obj["arguments"] ?? obj["parameters"] ?? (obj["function"] as? [String: Any])?["arguments"]
            let argsJSON: String
            if let str = rawArgsAny as? String {
                argsJSON = str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : str
            } else if let dict = rawArgsAny as? [String: Any],
                      let d = try? SafeJSON103.data(withJSONObject: dict) {
                argsJSON = String(decoding: d, as: UTF8.self)
            } else {
                argsJSON = "{}"
            }
            guard fnName.utf8.count <= 128, argsJSON.utf8.count <= 262_144 else { continue }
            extracted.append(ToolCallRecord(
                id: "xmlcall_\(idx)_\(UUID().uuidString.prefix(6))",
                name: fnName,
                argumentsJSON: argsJSON
            ))
        }
        guard !extracted.isEmpty else { return (content, []) }
        let cleaned = regex.stringByReplacingMatches(in: content, options: [], range: nsRange, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned, extracted)
    }

    /// Ambil daftar model dari provider (GET /models).
    static func fetchModels(settings: AppSettings, profile: ProviderProfile, apiKey: String) async throws -> [String] {
        if let code = ModelEndpointPolicy.validateBaseURL(
            profile.baseURL, apiKey: apiKey,
            allowInsecureLocalHTTP: profile.allowInsecureLocalHTTP,
            freeCandidate: false) {
            throw LLMError(message: "\(code): endpoint model ditolak policy ronde 22.")
        }
        let base = profile.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: base + "/models") else { throw LLMError(message: "ENDPOINT_URL_INVALID: Base URL tidak valid.") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        try PayloadBuilder.applyAuthAndCustomHeaders(to: &req, settings: settings, profile: profile, apiKey: apiKey)
        // RONDE58_DNS_NO_DOUBLE_PREFLIGHT: /models bawa key;
        // gate bucketMatch tunggal di CappedNetwork di bawah.
        let (data, response) = try await CappedNetwork.data(for: req, maxBytes: min(CappedNetwork.modelsMaxBytes, 2_097_152),
            maxRedirectHops: 2, hostPolicy: .bucketMatch) // RONDE33_C13_LLM_BUCKET_MATCH
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw LLMError(message: "HTTP \(status): \(String(String(decoding: data, as: UTF8.self).prefix(500)))",
                           statusCode: status)
        }
        guard let obj = try? CappedJSON.parseObject(with: data) as? [String: Any] else {
            throw LLMError(message: "Respons /models bukan JSON.")
        }
        // Ronde 22: maks 2.000 ID valid (<=128B) agar UI tidak membeku.
        if let arr = obj["data"] as? [[String: Any]] {
            return Array(arr.compactMap { $0["id"] as? String }
                .filter { ModelEndpointPolicy.validateModelID($0, gemini: false) == nil }
                .sorted().prefix(ModelEndpointPolicy.maxFetchedModels))
        }
        if let arr = obj["models"] as? [[String: Any]] {
            return Array(arr.compactMap { ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "") }
                .filter { ModelEndpointPolicy.validateModelID($0, gemini: false) == nil }
                .sorted().prefix(ModelEndpointPolicy.maxFetchedModels))
        }
        return []
    }
}

import Foundation
import Security
import UniformTypeIdentifiers

struct StudioError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum KeyStore {
    private static let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.deepgramstudio.mac",
        kSecAttrAccount as String: "deepgram-api-key"
    ]

    static func read() throws -> String {
        var result: CFTypeRef?
        var query = item
        query[kSecReturnData as String] = true
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        try check(status)
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    static func save(_ key: String) throws {
        if key.isEmpty {
            let status = SecItemDelete(item as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
            return
        }
        let data = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(item as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound {
            try check(SecItemAdd(item.merging(data) { _, new in new } as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw StudioError(SecCopyErrorMessageString(status, nil) as String? ?? "Keychain is unavailable.")
        }
    }
}

enum Deepgram {
    static let session = URLSession(configuration: .ephemeral)

    static func request(_ url: URL, key: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Token " + key, forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: - Catalog Discovery

    private static func fetchCatalog(_ url: URL) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await session.data(for: request)
        try validate(data, response)
        return data
    }

    static func fetchThinkModels() async throws -> [ThinkModel] {
        struct Response: Decodable { let models: [ThinkModel] }
        let url = URL(string: "https://agent.deepgram.com/v1/agent/settings/think/models")!
        let data = try await fetchCatalog(url)
        let models = try JSONDecoder().decode(Response.self, from: data).models
        guard !models.isEmpty else { throw StudioError("Deepgram returned an empty AI model catalog.") }
        return models
    }

    static func fetchSpeechModels() async throws -> (voices: [TTSVoice], recognition: [STTModelOption]) {
        struct Meta: Decodable {
            let accent: String?
            let tags: [String]?
            let sample: String?
        }
        struct RawTTS: Decodable {
            let name: String
            let canonical_name: String
            let architecture: String
            let languages: [String]?
            let metadata: Meta?
        }
        struct RawSTT: Decodable {
            let canonical_name: String
            let batch: Bool
            let streaming: Bool
        }
        struct Response: Decodable {
            let tts: [RawTTS]
            let stt: [RawSTT]
        }

        let url = URL(string: "https://api.deepgram.com/v1/models")!
        let data = try await fetchCatalog(url)
        let models = try JSONDecoder().decode(Response.self, from: data)
        guard !models.tts.isEmpty, !models.stt.isEmpty else {
            throw StudioError("Deepgram returned an incomplete speech model catalog.")
        }
        let voices = models.tts.map { item in
            TTSVoice(
                id: item.canonical_name,
                name: item.name,
                architecture: item.architecture,
                languages: item.languages ?? [],
                accent: item.metadata?.accent ?? "",
                tags: item.metadata?.tags ?? [],
                sampleURL: item.metadata?.sample.flatMap(URL.init(string:))
            )
        }
        // Language and transport variants can share one selectable model ID.
        let recognition = Dictionary(grouping: models.stt, by: \.canonical_name).map { name, variants in
            let id = name == "nova-3-general" ? "nova-3" : name == "nova-2-general" ? "nova-2" : name
            return STTModelOption(
                id: id,
                label: name,
                batch: variants.contains(where: \.batch),
                streaming: !name.hasPrefix("whisper") && variants.contains(where: \.streaming)
            )
        }
        return (voices, recognition.sorted { $0.id < $1.id })
    }

    // Deepgram publishes Flux voices separately from GET /v1/models.
    static func fetchFluxVoices() async throws -> [TTSVoice] {
        let url = URL(string: "https://developers.deepgram.com/docs/flux-tts/voices.md")!
        let data = try await fetchCatalog(url)
        var voices = [TTSVoice]()
        var seen = Set<String>()
        for row in String(decoding: data, as: UTF8.self).split(separator: "\n") where row.hasPrefix("|") {
            let cells = row.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 3 else { continue }
            let id = cells[1].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            guard id.hasPrefix("flux-"), let language = id.split(separator: "-").last,
                  seen.insert(id).inserted else { continue }
            voices.append(TTSVoice(id: id, name: cells[0], architecture: "flux",
                                   languages: [String(language)], accent: cells[2], tags: [], sampleURL: nil))
        }
        guard !voices.isEmpty else { throw StudioError("Deepgram’s Flux voice list could not be read.") }
        return voices
    }

    // MARK: - Management / Account Info

    static func fetchAccountInfo(key: String) async throws -> AccountInfo {
        struct ProjectsResponse: Decodable { let projects: [ProjectInfo] }
        struct BalancesResponse: Decodable { let balances: [BalanceInfo] }
        struct UsageItem: Decodable { let hours: Double?; let requests: Int? }
        struct UsageResponse: Decodable { let results: [UsageItem]? }

        let projectsURL = URL(string: "https://api.deepgram.com/v1/projects")!
        let (pData, pResp) = try await session.data(for: request(projectsURL, key: key))
        try validate(pData, pResp)
        guard let project = try JSONDecoder().decode(ProjectsResponse.self, from: pData).projects.first else {
            throw StudioError("No Deepgram projects were found for this API key.")
        }

        var balances: [BalanceInfo] = []
        if let balURL = URL(string: "https://api.deepgram.com/v1/projects/\(project.project_id)/balances"),
           let (bData, bResp) = try? await session.data(for: request(balURL, key: key)),
           let http = bResp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
           let decoded = try? JSONDecoder().decode(BalancesResponse.self, from: bData) {
            balances = decoded.balances
        }

        var totalHours: Double?
        var totalRequests: Int?
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        let end = formatter.string(from: Date())
        let start = formatter.string(from: Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date())
        if var comps = URLComponents(string: "https://api.deepgram.com/v1/projects/\(project.project_id)/usage") {
            comps.queryItems = [
                URLQueryItem(name: "start", value: start),
                URLQueryItem(name: "end", value: end)
            ]
            if let usageURL = comps.url,
               let (uData, uResp) = try? await session.data(for: request(usageURL, key: key)),
               let http = uResp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(UsageResponse.self, from: uData),
               let items = decoded.results {
                totalHours = items.reduce(0) { $0 + ($1.hours ?? 0) }
                totalRequests = items.reduce(0) { $0 + ($1.requests ?? 0) }
            }
        }

        return AccountInfo(
            project: project,
            balances: balances,
            totalHoursUsed30d: totalHours,
            totalRequests30d: totalRequests
        )
    }

    // MARK: - Text to Speech (/v1/speak & /v2/speak)

    static func speech(
        _ text: String,
        voice: String,
        format: TTSFormat,
        sampleRate: Int?,
        bitRate: Int?,
        key: String,
        onProgress: (@Sendable (SpeechProgress) -> Void)? = nil
    ) async throws -> SpeechGenerationResult {
        if text.unicodeScalars.count <= 2000 {
            onProgress?(SpeechProgress(completedChunks: 0, totalChunks: 1, receivedBytes: 0))
            let result = try await singleSpeech(
                text,
                voice: voice,
                format: format,
                sampleRate: sampleRate,
                bitRate: bitRate,
                key: key
            )
            onProgress?(SpeechProgress(completedChunks: 1, totalChunks: 1, receivedBytes: result.data.count))
            return result
        }

        // Deepgram REST /speak limits each request to 2,000 characters.
        // Split cleanly into ~1,200-scalar sentence chunks and synthesize raw linear16 PCM wrapped into one WAV.
        let chunks = splitTextForSpeech(text, maxScalars: 1200)
        let rate = sampleRate ?? 24000
        onProgress?(SpeechProgress(completedChunks: 0, totalChunks: chunks.count, receivedBytes: 0))

        var chunkData = [Data?](repeating: nil, count: chunks.count)
        var totalChars = 0
        var lastModel: String?
        var lastRequestID: String?
        var completed = 0
        var totalBytes = 0

        try await withThrowingTaskGroup(
            of: (index: Int, data: Data, chars: Int, model: String?, requestID: String?).self
        ) { group in
            let maxConcurrent = min(2, chunks.count)
            var nextIndex = 0

            func enqueue(_ index: Int) {
                let chunk = chunks[index]
                group.addTask {
                    let (data, http) = try await speakRequestWithRetry(
                        chunk,
                        voice: voice,
                        encoding: "linear16",
                        container: "none",
                        sampleRate: rate,
                        bitRate: nil,
                        key: key
                    )
                    let chars = http.value(forHTTPHeaderField: "dg-char-count").flatMap(Int.init)
                        ?? chunk.unicodeScalars.count
                    return (
                        index,
                        data,
                        chars,
                        http.value(forHTTPHeaderField: "dg-model-name"),
                        http.value(forHTTPHeaderField: "dg-request-id")
                    )
                }
            }

            while nextIndex < maxConcurrent {
                enqueue(nextIndex)
                nextIndex += 1
            }

            while let part = try await group.next() {
                try Task.checkCancellation()
                chunkData[part.index] = part.data
                totalChars += part.chars
                lastModel = part.model ?? lastModel
                lastRequestID = part.requestID ?? lastRequestID
                completed += 1
                totalBytes += part.data.count
                onProgress?(SpeechProgress(
                    completedChunks: completed,
                    totalChunks: chunks.count,
                    receivedBytes: totalBytes
                ))
                if nextIndex < chunks.count {
                    enqueue(nextIndex)
                    nextIndex += 1
                }
            }
        }

        var combinedPCM = Data(capacity: totalBytes)
        for data in chunkData {
            if let data { combinedPCM.append(data) }
        }

        return SpeechGenerationResult(
            data: makeWAV(pcmData: combinedPCM, sampleRate: rate, channels: 1, bitsPerSample: 16),
            format: .wav,
            characterCount: totalChars,
            modelName: lastModel ?? voice,
            requestID: lastRequestID,
            chunkCount: chunks.count
        )
    }

    private static func speakRequestWithRetry(
        _ text: String,
        voice: String,
        encoding: String,
        container: String?,
        sampleRate: Int?,
        bitRate: Int?,
        key: String
    ) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            do {
                return try await speakRequest(
                    text,
                    voice: voice,
                    encoding: encoding,
                    container: container,
                    sampleRate: sampleRate,
                    bitRate: bitRate,
                    key: key
                )
            } catch {
                if attempt < 2 && error.localizedDescription.contains("HTTP 429") {
                    attempt += 1
                    try await Task.sleep(for: .milliseconds(800 * attempt))
                    continue
                }
                throw error
            }
        }
    }

    private static func singleSpeech(
        _ text: String,
        voice: String,
        format: TTSFormat,
        sampleRate: Int?,
        bitRate: Int?,
        key: String
    ) async throws -> SpeechGenerationResult {
        let (data, http) = try await speakRequest(
            text,
            voice: voice,
            encoding: format.encoding,
            container: format.container,
            sampleRate: format.supportsSampleRate ? sampleRate : nil,
            bitRate: format.supportsBitRate ? bitRate : nil,
            key: key
        )
        return SpeechGenerationResult(
            data: data,
            format: format,
            characterCount: http.value(forHTTPHeaderField: "dg-char-count").flatMap(Int.init),
            modelName: http.value(forHTTPHeaderField: "dg-model-name"),
            requestID: http.value(forHTTPHeaderField: "dg-request-id"),
            chunkCount: 1
        )
    }

    private static func speakRequest(
        _ text: String,
        voice: String,
        encoding: String,
        container: String?,
        sampleRate: Int?,
        bitRate: Int?,
        key: String
    ) async throws -> (Data, HTTPURLResponse) {
        let path = voice.hasPrefix("flux-") ? "/v2/speak" : "/v1/speak"
        var items = [
            URLQueryItem(name: "model", value: voice),
            URLQueryItem(name: "encoding", value: encoding)
        ]
        if let container { items.append(URLQueryItem(name: "container", value: container)) }
        if let sampleRate { items.append(URLQueryItem(name: "sample_rate", value: String(sampleRate))) }
        if let bitRate { items.append(URLQueryItem(name: "bit_rate", value: String(bitRate))) }

        var comps = URLComponents(string: "https://api.deepgram.com" + path)!
        comps.queryItems = items

        var req = request(comps.url!, key: key)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["text": text])
        let (data, response) = try await session.data(for: req)
        try validate(data, response)
        guard let http = response as? HTTPURLResponse else {
            throw StudioError("Unexpected server response.")
        }
        return (data, http)
    }

    // MARK: - Speech to Text (/v1/listen)

    static func buildListenURL(
        scheme: String = "https",
        path: String = "/v1/listen",
        options: STTOptions,
        streaming: Bool = false
    ) -> URL {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "api.deepgram.com"
        comps.path = path

        var items: [URLQueryItem] = [
            URLQueryItem(name: "model", value: options.model)
        ]

        if path == "/v2/listen" {
            // Flux conversational STT (/v2/listen) uses raw linear16 and language_hints
            items.append(URLQueryItem(name: "encoding", value: "linear16"))
            items.append(URLQueryItem(name: "sample_rate", value: "16000"))
        } else {
            if options.language == "auto" {
                if streaming {
                    items.append(URLQueryItem(name: "language", value: "multi"))
                } else {
                    items.append(URLQueryItem(name: "detect_language", value: "true"))
                }
            } else if !options.language.isEmpty {
                items.append(URLQueryItem(name: "language", value: options.language))
            }

            if options.smartFormat { items.append(URLQueryItem(name: "smart_format", value: "true")) }
            if options.diarize { items.append(URLQueryItem(name: "diarize", value: "true")) }
            if options.profanityFilter { items.append(URLQueryItem(name: "profanity_filter", value: "true")) }
            if options.fillerWords { items.append(URLQueryItem(name: "filler_words", value: "true")) }

            for term in options.parsedKeyterms {
                let param = options.model.hasPrefix("nova-3") ? "keyterm" : "keywords"
                items.append(URLQueryItem(name: param, value: term))
            }

            for cat in options.redactCategories.sorted(by: { $0.rawValue < $1.rawValue }) {
                items.append(URLQueryItem(name: "redact", value: cat.rawValue))
            }

            if streaming {
                items.append(contentsOf: [
                    URLQueryItem(name: "encoding", value: "linear16"),
                    URLQueryItem(name: "sample_rate", value: "16000"),
                    URLQueryItem(name: "channels", value: "1"),
                    URLQueryItem(name: "interim_results", value: "true"),
                    URLQueryItem(name: "endpointing", value: "300"),
                    URLQueryItem(name: "vad_events", value: "true"),
                    URLQueryItem(name: "utterance_end_ms", value: "1000")
                ])
            } else {
                if options.utterances { items.append(URLQueryItem(name: "utterances", value: "true")) }
                if options.paragraphs { items.append(URLQueryItem(name: "paragraphs", value: "true")) }
                if options.summarize { items.append(URLQueryItem(name: "summarize", value: "v2")) }
                if options.sentiment { items.append(URLQueryItem(name: "sentiment", value: "true")) }
                if options.topics { items.append(URLQueryItem(name: "topics", value: "true")) }
                if options.intents { items.append(URLQueryItem(name: "intents", value: "true")) }
            }
        }

        comps.queryItems = items
        return comps.url!
    }

    static func transcript(file: URL, options: STTOptions, key: String) async throws -> TranscriptResult {
        let url = buildListenURL(options: options)
        var req = request(url, key: key)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        req.setValue(mime, forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.upload(for: req, fromFile: file)
        try validate(data, response)
        return try decodeTranscript(data: data)
    }

    static func transcriptURL(_ audioURL: URL, options: STTOptions, key: String) async throws -> TranscriptResult {
        let url = buildListenURL(options: options)
        var req = request(url, key: key)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["url": audioURL.absoluteString])
        let (data, response) = try await session.data(for: req)
        try validate(data, response)
        return try decodeTranscript(data: data)
    }

    // MARK: - Decoding & Helpers

    private static func decodeTranscript(data: Data) throws -> TranscriptResult {
        struct RawParagraphs: Decodable { let transcript: String? }
        struct RawAlternative: Decodable {
            let transcript: String
            let confidence: Double?
            let paragraphs: RawParagraphs?
        }
        struct RawChannel: Decodable {
            let alternatives: [RawAlternative]
            let detected_language: String?
        }
        struct RawUtterance: Decodable {
            let id: String?
            let start: Double
            let end: Double
            let confidence: Double?
            let transcript: String
            let speaker: Int?
        }
        struct RawSummary: Decodable { let short: String? }
        struct RawSentimentAverage: Decodable { let sentiment: String; let sentiment_score: Double }
        struct RawSentimentSeg: Decodable { let text: String; let sentiment: String; let sentiment_score: Double }
        struct RawSentiments: Decodable {
            let average: RawSentimentAverage?
            let segments: [RawSentimentSeg]?
        }
        struct RawTopicEntry: Decodable { let topic: String; let confidence_score: Double }
        struct RawTopicSeg: Decodable { let topics: [RawTopicEntry]? }
        struct RawTopics: Decodable { let segments: [RawTopicSeg]? }
        struct RawIntentEntry: Decodable { let intent: String; let confidence_score: Double }
        struct RawIntentSeg: Decodable { let intents: [RawIntentEntry]? }
        struct RawIntents: Decodable { let segments: [RawIntentSeg]? }
        struct RawResults: Decodable {
            let channels: [RawChannel]
            let utterances: [RawUtterance]?
            let summary: RawSummary?
            let sentiments: RawSentiments?
            let topics: RawTopics?
            let intents: RawIntents?
        }
        struct RawMetadata: Decodable { let duration: Double? }
        struct Payload: Decodable {
            let metadata: RawMetadata?
            let results: RawResults
        }

        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let firstChannel = payload.results.channels.first
        let firstAlt = firstChannel?.alternatives.first
        let transcript = firstAlt?.transcript ?? ""

        let utterances = (payload.results.utterances ?? []).enumerated().map { idx, u in
            UtteranceItem(
                id: u.id ?? "utt-\(idx)",
                speaker: u.speaker,
                start: u.start,
                end: u.end,
                transcript: u.transcript,
                confidence: u.confidence ?? 0
            )
        }

        guard !transcript.isEmpty || !utterances.isEmpty else {
            throw StudioError("No speech was detected in this recording.")
        }

        // Deduplicate topics & intents keeping highest confidence per label
        var topicMap: [String: Double] = [:]
        for seg in payload.results.topics?.segments ?? [] {
            for entry in seg.topics ?? [] {
                topicMap[entry.topic] = max(topicMap[entry.topic] ?? 0, entry.confidence_score)
            }
        }
        let topics = topicMap
            .map { TopicItem(topic: $0.key, confidence: $0.value) }
            .sorted { $0.confidence > $1.confidence }

        var intentMap: [String: Double] = [:]
        for seg in payload.results.intents?.segments ?? [] {
            for entry in seg.intents ?? [] {
                intentMap[entry.intent] = max(intentMap[entry.intent] ?? 0, entry.confidence_score)
            }
        }
        let intents = intentMap
            .map { IntentItem(intent: $0.key, confidence: $0.value) }
            .sorted { $0.confidence > $1.confidence }

        let avgSentiment = payload.results.sentiments?.average.map {
            SentimentScore(sentiment: $0.sentiment, score: $0.sentiment_score)
        }
        let sentimentSegments = (payload.results.sentiments?.segments ?? []).map {
            SentimentSegment(text: $0.text, sentiment: $0.sentiment, score: $0.sentiment_score)
        }

        let prettyJSON: String
        if let jsonObj = try? JSONSerialization.jsonObject(with: data),
           let formatted = try? JSONSerialization.data(withJSONObject: jsonObj, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: formatted, encoding: .utf8) {
            prettyJSON = text
        } else {
            prettyJSON = String(decoding: data, as: UTF8.self)
        }

        return TranscriptResult(
            transcript: transcript,
            paragraphTranscript: firstAlt?.paragraphs?.transcript,
            duration: payload.metadata?.duration ?? 0,
            confidence: firstAlt?.confidence ?? 0,
            detectedLanguage: firstChannel?.detected_language,
            summary: payload.results.summary?.short,
            averageSentiment: avgSentiment,
            sentimentSegments: sentimentSegments,
            utterances: utterances,
            topics: topics,
            intents: intents,
            rawJSON: prettyJSON
        )
    }

    static func splitTextForSpeech(_ text: String, maxScalars: Int) -> [String] {
        var chunks: [String] = []
        var remaining = text.trimmingCharacters(in: .whitespacesAndNewlines)

        while !remaining.isEmpty {
            if remaining.unicodeScalars.count <= maxScalars {
                chunks.append(remaining)
                break
            }

            // Find the largest Character boundary whose unicodeScalars count <= maxScalars.
            var cutoff = remaining.startIndex
            var scalarTotal = 0
            while cutoff < remaining.endIndex {
                let next = remaining.index(after: cutoff)
                let charScalars = remaining[cutoff..<next].unicodeScalars.count
                if scalarTotal + charScalars > maxScalars && cutoff > remaining.startIndex {
                    break
                }
                scalarTotal += charScalars
                cutoff = next
            }

            let slice = remaining[..<cutoff]
            let splitEnd: String.Index
            if let newline = slice.lastIndex(of: "\n") {
                splitEnd = remaining.index(after: newline)
            } else if let sentence = slice.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" }) {
                splitEnd = remaining.index(after: sentence)
            } else if let space = slice.lastIndex(of: " ") {
                splitEnd = remaining.index(after: space)
            } else {
                splitEnd = cutoff
            }

            let candidate = String(remaining[..<splitEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.isEmpty {
                let fallback = String(slice).trimmingCharacters(in: .whitespacesAndNewlines)
                if !fallback.isEmpty { chunks.append(fallback) }
                remaining = String(remaining[cutoff...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                chunks.append(candidate)
                remaining = String(remaining[splitEnd...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return chunks
    }

    private static func makeWAV(pcmData: Data, sampleRate: Int, channels: Int, bitsPerSample: Int) -> Data {
        var header = Data()
        let byteRate = UInt32(sampleRate * channels * bitsPerSample / 8)
        let blockAlign = UInt16(channels * bitsPerSample / 8)
        let dataSize = UInt32(pcmData.count)
        let chunkSize = 36 + dataSize

        header.append(contentsOf: "RIFF".utf8)
        header.append(littleEndian: chunkSize)
        header.append(contentsOf: "WAVE".utf8)
        header.append(contentsOf: "fmt ".utf8)
        header.append(littleEndian: UInt32(16))
        header.append(littleEndian: UInt16(1)) // PCM
        header.append(littleEndian: UInt16(channels))
        header.append(littleEndian: UInt32(sampleRate))
        header.append(littleEndian: byteRate)
        header.append(littleEndian: blockAlign)
        header.append(littleEndian: UInt16(bitsPerSample))
        header.append(contentsOf: "data".utf8)
        header.append(littleEndian: dataSize)
        header.append(pcmData)
        return header
    }

    static func validate(_ data: Data, _ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw StudioError("Unexpected server response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let msg = body?["err_msg"] as? String
                ?? body?["message"] as? String
                ?? body?["error"] as? String
            throw StudioError(msg ?? "Deepgram returned HTTP \(http.statusCode).")
        }
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}

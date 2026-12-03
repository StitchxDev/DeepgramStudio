import AVFoundation
import Foundation

struct LiveSegment: Identifiable, Hashable {
    let id = UUID()
    let speaker: Int?
    let start: Double
    let end: Double
    let text: String
}

@MainActor
final class LiveTranscriber: ObservableObject {
    @Published var active = false
    @Published var muted = false
    @Published var status = "Idle"
    @Published var audioLevel: Float = 0
    @Published var segments: [LiveSegment] = []
    @Published var interimText = ""
    @Published var error: String?

    private var engine: AVAudioEngine?
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var uploadTask: Task<Void, Never>?
    private var keepAliveTask: Task<Void, Never>?
    private var decayTask: Task<Void, Never>?
    private let lastFrameAt = LockedTimestamp()
    private let mutedFlag = LockedFlag()
    private var tapInstalled = false

    var fullTranscript: String {
        let finalized = segments.map(\.text).joined(separator: " ")
        if interimText.isEmpty { return finalized }
        return finalized.isEmpty ? interimText : "\(finalized) \(interimText)"
    }

    func toTranscriptResult() -> TranscriptResult? {
        guard !segments.isEmpty else { return nil }
        let utterances = segments.enumerated().map { idx, seg in
            UtteranceItem(
                id: "live-\(idx)",
                speaker: seg.speaker,
                start: seg.start,
                end: seg.end,
                transcript: seg.text,
                confidence: 1.0
            )
        }
        let duration = segments.last?.end ?? 0
        return TranscriptResult(
            transcript: fullTranscript,
            paragraphTranscript: nil,
            duration: duration,
            confidence: 1.0,
            detectedLanguage: nil,
            summary: nil,
            averageSentiment: nil,
            sentimentSegments: [],
            utterances: utterances,
            topics: [],
            intents: [],
            rawJSON: ""
        )
    }

    func start(key: String, options: STTOptions) {
        guard !active else { return }
        active = true
        muted = false
        mutedFlag.set(false)
        lastFrameAt.reset()
        error = nil
        segments = []
        interimText = ""
        status = "Connecting"

        let onLevel: @Sendable (Float) -> Void = { [weak self] rms in
            Task { @MainActor [weak self] in
                guard let self, !self.muted else { return }
                self.updateLevel(rms)
            }
        }
        let onUploadError: @Sendable (Error) -> Void = { [weak self] error in
            Task { @MainActor [weak self] in
                self?.fail(error)
            }
        }

        receiveTask = Task {
            do {
                guard await AVCaptureDevice.requestAccess(for: .audio) else {
                    throw StudioError("Allow microphone access in System Settings → Privacy & Security → Microphone.")
                }
                try Task.checkCancellation()

                let url = Deepgram.buildListenURL(
                    scheme: "wss",
                    path: "/v1/listen",
                    options: options,
                    streaming: true
                )
                let req = Deepgram.request(url, key: key)
                let ws = Deepgram.session.webSocketTask(with: req)
                socket = ws
                ws.resume()

                let audioEngine = AVAudioEngine()
                self.engine = audioEngine
                let stream = try startAudioStream(on: audioEngine, onLevel: onLevel)
                status = "Listening"
                startKeepAlive(ws: ws)

                let gate = mutedFlag
                let timestamp = lastFrameAt
                uploadTask = Task.detached(priority: .userInitiated) {
                    do {
                        for await frame in stream {
                            try Task.checkCancellation()
                            guard !gate.get() else { continue }
                            try await ws.send(.data(frame))
                            timestamp.touch()
                        }
                    } catch {
                        if !Task.isCancelled {
                            onUploadError(error)
                        }
                    }
                }

                while !Task.isCancelled {
                    let message = try await ws.receive()
                    try Task.checkCancellation()
                    if case .string(let text) = message {
                        try handleEvent(text)
                    }
                }
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    func toggleMute() {
        guard active else { return }
        muted.toggle()
        mutedFlag.set(muted)
        if muted {
            audioLevel = 0
            status = "Muted"
        } else {
            status = "Listening"
        }
    }

    func finalizeNow() {
        guard active, let ws = socket else { return }
        Task {
            try? await ws.send(.string("{\"type\":\"Finalize\"}"))
        }
    }

    func stop() {
        let ws = socket
        receiveTask?.cancel()
        uploadTask?.cancel()
        keepAliveTask?.cancel()
        decayTask?.cancel()

        if tapInstalled, let engine {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine?.stop()
        engine = nil

        if let ws {
            Task {
                try? await ws.send(.string("{\"type\":\"CloseStream\"}"))
                ws.cancel(with: .normalClosure, reason: nil)
            }
        }
        socket = nil
        receiveTask = nil
        uploadTask = nil
        keepAliveTask = nil
        decayTask = nil
        active = false
        muted = false
        audioLevel = 0
        status = "Idle"
    }

    private func startAudioStream(
        on audioEngine: AVAudioEngine,
        onLevel: @escaping @Sendable (Float) -> Void
    ) throws -> AsyncStream<Data> {
        let input = audioEngine.inputNode
        let hardware = input.outputFormat(forBus: 0)
        guard let converter = AudioIO.makePCM16kConverter(from: hardware) else {
            throw StudioError("Connect a microphone and try again.")
        }
        let chunker = PCMChunker(targetBytes: 2560)
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(100))
        input.installTap(onBus: 0, bufferSize: 2048, format: hardware) { buffer, _ in
            guard let converted = AudioIO.convertToPCM16k(
                buffer: buffer,
                from: hardware,
                using: converter
            ) else { return }
            onLevel(converted.rms)
            if let packet = chunker.append(converted.data) {
                continuation.yield(packet)
            }
        }
        tapInstalled = true
        audioEngine.prepare()
        try audioEngine.start()
        return stream
    }

    private func handleEvent(_ text: String) throws {
        struct Word: Decodable {
            let start: Double?
            let end: Double?
            let speaker: Int?
        }
        struct Alternative: Decodable {
            let transcript: String?
            let words: [Word]?
        }
        struct Channel: Decodable {
            let alternatives: [Alternative]?
        }
        struct Event: Decodable {
            let type: String?
            let is_final: Bool?
            let start: Double?
            let duration: Double?
            let channel: Channel?
            let err_msg: String?
            let message: String?
            let description: String?
        }

        let event = try JSONDecoder().decode(Event.self, from: Data(text.utf8))
        switch event.type {
        case "Results":
            let alt = event.channel?.alternatives?.first
            let chunk = alt?.transcript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if event.is_final == true {
                interimText = ""
                if !chunk.isEmpty {
                    let start = alt?.words?.first?.start ?? event.start ?? 0
                    let end = alt?.words?.last?.end ?? (start + (event.duration ?? 0))
                    let speaker = alt?.words?.first?.speaker
                    segments.append(LiveSegment(speaker: speaker, start: start, end: end, text: chunk))
                }
            } else {
                interimText = chunk
            }
        case "Error":
            throw StudioError(event.description ?? event.err_msg ?? event.message ?? "Streaming transcription ended.")
        default:
            break
        }
    }

    private func startKeepAlive(ws: URLSessionWebSocketTask) {
        keepAliveTask?.cancel()
        keepAliveTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { break }
                if muted || lastFrameAt.elapsed() >= 3.5 {
                    try? await ws.send(.string("{\"type\":\"KeepAlive\"}"))
                }
            }
        }
    }

    private func updateLevel(_ rms: Float) {
        audioLevel = max(rms, audioLevel * 0.6)
        decayTask?.cancel()
        decayTask = Task {
            try? await Task.sleep(for: .milliseconds(140))
            if !Task.isCancelled { audioLevel *= 0.35 }
        }
    }

    private func fail(_ cause: Error) {
        error = cause.localizedDescription
        stop()
    }
}

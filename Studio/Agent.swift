import AVFoundation
import SwiftUI

private final class CallAudio {
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let output = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private var installed = false
    private let playbackLock = NSLock()
    private var pendingBuffers = 0
    private var onPlaybackDrained: (@Sendable () -> Void)?

    func start(
        onLevel: @escaping @Sendable (Float) -> Void,
        onPlaybackDrained: @escaping @Sendable () -> Void
    ) throws -> (frames: AsyncStream<Data>, voiceProcessingActive: Bool) {
        self.onPlaybackDrained = onPlaybackDrained
        do {
            let frames = try attemptStart(voiceProcessing: true, onLevel: onLevel)
            return (frames, true)
        } catch {
            try? engine.inputNode.setVoiceProcessingEnabled(false)
            stop()
            let frames = try attemptStart(voiceProcessing: false, onLevel: onLevel)
            return (frames, false)
        }
    }

    private func attemptStart(
        voiceProcessing: Bool,
        onLevel: @escaping @Sendable (Float) -> Void
    ) throws -> AsyncStream<Data> {
        let eng = AVAudioEngine()
        let plr = AVAudioPlayerNode()
        engine = eng
        player = plr

        let input = eng.inputNode
        _ = eng.outputNode
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
        }

        eng.attach(plr)
        eng.connect(plr, to: eng.mainMixerNode, format: output)

        let hardware = input.outputFormat(forBus: 0)
        guard let converter = AudioIO.makePCM16kConverter(from: hardware) else {
            throw StudioError("Connect a microphone and try again.")
        }

        // Batch ~80ms (2560 bytes at 16kHz Int16 mono) per WebSocket frame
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
        installed = true
        eng.prepare()
        try eng.start()
        plr.play()
        return stream
    }

    func play(_ data: Data) -> Float {
        let count = data.count / 2
        guard count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(count)),
              let samples = buffer.floatChannelData?[0] else { return 0 }
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in 0..<count {
                samples[i] = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
            }
        }
        buffer.frameLength = AVAudioFrameCount(count)
        let rms = AudioIO.normalizedRMS(floatSamples: samples, count: count)

        playbackLock.lock()
        pendingBuffers += 1
        playbackLock.unlock()

        let drainedHandler = onPlaybackDrained
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.playbackLock.lock()
            self.pendingBuffers = max(0, self.pendingBuffers - 1)
            let isDrained = self.pendingBuffers == 0
            self.playbackLock.unlock()
            if isDrained {
                drainedHandler?()
            }
        }
        return rms
    }

    var hasPendingPlayback: Bool {
        playbackLock.lock()
        let active = pendingBuffers > 0
        playbackLock.unlock()
        return active
    }

    func interrupt() {
        player.stop()
        playbackLock.lock()
        pendingBuffers = 0
        playbackLock.unlock()
        if engine.isRunning { player.play() }
    }

    func stop() {
        if installed {
            engine.inputNode.removeTap(onBus: 0)
            installed = false
        }
        player.stop()
        playbackLock.lock()
        pendingBuffers = 0
        playbackLock.unlock()
        engine.stop()
        engine.reset()
    }
}

struct Turn: Identifiable, Hashable {
    enum Kind: String, Hashable {
        case user
        case agent
        case tool
        case system

        var label: String {
            switch self {
            case .user: return "You"
            case .agent: return "Agent"
            case .tool: return "Tool"
            case .system: return "Event"
            }
        }
    }

    let id = UUID()
    let kind: Kind
    let text: String
    let timestamp = Date()

    var speaker: String { kind.label }
}

@MainActor
final class Agent: ObservableObject {
    @Published var status = "Offline"
    @Published var active = false
    @Published var muted = false
    @Published var echoGuard = false
    @Published var voiceProcessingActive = true
    @Published var audioLevel: Float = 0
    @Published var turns = [Turn]()
    @Published var error: String?
    @Published var warning: String?
    @Published var sessionID: String?

    private var socket: URLSessionWebSocketTask?
    private var audio: CallAudio?
    private var conversation: Task<Void, Never>?
    private var upload: Task<Void, Never>?
    private var keepAlive: Task<Void, Never>?
    private var levelDecayTask: Task<Void, Never>?
    private var echoResumeTask: Task<Void, Never>?
    private var cancelledCallIDs = Set<String>()
    private let lastAudioFrameAt = LockedTimestamp()
    private var serverFinishedSpeaking = true
    private var echoTailActive = false
    private let suppressMicUpload = LockedFlag()
    private var activeConfig = AgentConfiguration()
    private var activeCatalog: [ThinkModel] = ThinkModel.fallbackCatalog
    private var pendingSpeakUpdate = false

    func start(key: String, config: AgentConfiguration, catalog: [ThinkModel]) {
        guard !active else { return }
        active = true
        muted = false
        echoGuard = false
        voiceProcessingActive = true
        serverFinishedSpeaking = true
        echoTailActive = false
        lastAudioFrameAt.reset()
        suppressMicUpload.set(false)
        error = nil
        warning = nil
        sessionID = nil
        cancelledCallIDs.removeAll()
        activeConfig = config
        activeCatalog = catalog
        pendingSpeakUpdate = false
        if !config.continueHistory {
            turns = []
        }
        status = "Connecting"

        let priorMessages: [[String: String]] = config.continueHistory
            ? turns.compactMap { turn in
                switch turn.kind {
                case .user: return ["type": "History", "role": "user", "content": turn.text]
                case .agent: return ["type": "History", "role": "assistant", "content": turn.text]
                case .tool, .system: return nil
                }
            }
            : []

        conversation = Task {
            do {
                guard await AVCaptureDevice.requestAccess(for: .audio) else {
                    throw StudioError("Allow microphone access in System Settings → Privacy & Security → Microphone.")
                }
                try Task.checkCancellation()

                if config.thinkProvider.requiresEndpoint &&
                    config.customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw StudioError("Enter an endpoint URL for \(config.thinkProvider.displayName) in Advanced Agent Options.")
                }
                if !config.thinkProvider.usesManagedCatalog &&
                    config.customModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw StudioError("Enter a model ID for \(config.thinkProvider.displayName).")
                }

                let req = Deepgram.request(URL(string: "wss://agent.deepgram.com/v1/agent/converse")!, key: key)
                let ws = Deepgram.session.webSocketTask(with: req)
                socket = ws
                ws.resume()

                while !Task.isCancelled {
                    let message = try await ws.receive()
                    try Task.checkCancellation()
                    switch message {
                    case .data(let data):
                        if echoGuard {
                            echoResumeTask?.cancel()
                            echoTailActive = false
                            serverFinishedSpeaking = false
                            syncMicGate()
                        }
                        if let rms = audio?.play(data) {
                            updateLevel(rms)
                        }
                    case .string(let string):
                        let event = (try? JSONSerialization.jsonObject(with: Data(string.utf8)) as? [String: Any]) ?? [:]
                        try await handleServerEvent(event, ws: ws, priorMessages: priorMessages)
                    @unknown default:
                        break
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
        syncMicGate()
        if muted {
            audioLevel = 0
            if status == "Listening" { status = "Muted" }
        } else if status == "Muted" {
            status = "Listening"
        }
    }

    func toggleEchoGuard() {
        guard active else { return }
        echoGuard.toggle()
        if !echoGuard {
            echoResumeTask?.cancel()
            echoTailActive = false
        }
        syncMicGate()
    }

    func injectUserMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard active, !trimmed.isEmpty else { return }
        sendJSON(["type": "InjectUserMessage", "content": trimmed])
    }

    func injectAgentMessage(_ text: String, behavior: InjectionBehavior) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard active, !trimmed.isEmpty else { return }
        sendJSON([
            "type": "InjectAgentMessage",
            "message": trimmed,
            "behavior": behavior.rawValue
        ])
    }

    func updatePrompt(_ prompt: String) {
        guard active else { return }
        activeConfig.prompt = prompt
        sendJSON(["type": "UpdatePrompt", "prompt": prompt])
    }

    func updateSpeak(config: AgentConfiguration) {
        guard active else { return }
        activeConfig.speakVoiceID = config.speakVoiceID
        activeConfig.speakSpeed = config.speakSpeed
        guard audio != nil else {
            pendingSpeakUpdate = true
            return
        }
        pendingSpeakUpdate = false
        sendJSON(Self.buildSpeakUpdate(activeConfig))
    }

    func updateThink(config: AgentConfiguration, catalog: [ThinkModel]) {
        guard active else { return }
        activeConfig = config
        activeCatalog = catalog
        sendJSON([
            "type": "UpdateThink",
            "think": Self.buildThinkBlock(config, catalog: catalog)
        ])
    }

    func clearHistory() {
        turns = []
        warning = nil
        error = nil
    }

    func exportTranscript(markdown: Bool) -> String {
        turns.map { turn in
            if markdown {
                return "**\(turn.speaker):** \(turn.text)"
            }
            return "[\(turn.speaker)] \(turn.text)"
        }.joined(separator: "\n\n")
    }

    func stop() {
        conversation?.cancel()
        upload?.cancel()
        keepAlive?.cancel()
        levelDecayTask?.cancel()
        echoResumeTask?.cancel()
        socket?.cancel(with: .normalClosure, reason: nil)
        audio?.stop()
        audio = nil
        socket = nil
        upload = nil
        conversation = nil
        keepAlive = nil
        levelDecayTask = nil
        echoResumeTask = nil
        active = false
        muted = false
        echoGuard = false
        voiceProcessingActive = true
        serverFinishedSpeaking = true
        echoTailActive = false
        lastAudioFrameAt.reset()
        suppressMicUpload.set(false)
        audioLevel = 0
        status = "Offline"
    }

    // MARK: - WebSocket Protocol

    private func handleServerEvent(
        _ event: [String: Any],
        ws: URLSessionWebSocketTask,
        priorMessages: [[String: String]]
    ) async throws {
        switch event["type"] as? String {
        case "Welcome":
            sessionID = event["request_id"] as? String
            pendingSpeakUpdate = false
            let settings = Self.buildSettingsPayload(
                config: activeConfig,
                catalog: activeCatalog,
                priorMessages: priorMessages
            )
            try await sendJSONAsync(settings, over: ws)

        case "SettingsApplied":
            guard audio == nil else { continueSessionAfterUpdate(); return }
            let device = CallAudio()
            audio = device
            let onLevel: @Sendable (Float) -> Void = { [weak self] rms in
                Task { @MainActor [weak self] in
                    guard let self, !self.suppressMicUpload.get() else { return }
                    if self.status == "Listening" || self.status == "Muted" {
                        self.updateLevel(rms)
                    }
                }
            }
            let onDrained: @Sendable () -> Void = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleEchoResumeIfNeeded()
                }
            }
            let started = try device.start(onLevel: onLevel, onPlaybackDrained: onDrained)
            voiceProcessingActive = started.voiceProcessingActive
            if !started.voiceProcessingActive {
                echoGuard = true
                if warning == nil {
                    warning = "Hardware echo cancellation isn't supported for your current mic/speaker pair, so Echo Guard is active (pauses mic while agent speaks). Turn off Echo Guard if using headphones."
                }
            }
            syncMicGate()
            let frames = started.frames
            status = "Listening"
            if pendingSpeakUpdate {
                updateSpeak(config: activeConfig)
            }
            startKeepAliveLoop(ws: ws)
            let gate = suppressMicUpload
            let timestamp = lastAudioFrameAt
            upload = Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    for await frame in frames {
                        try Task.checkCancellation()
                        guard !gate.get() else { continue }
                        try await ws.send(.data(frame))
                        timestamp.touch()
                    }
                } catch {
                    if !Task.isCancelled {
                        await MainActor.run { [weak self] in
                            self?.fail(error)
                        }
                    }
                }
            }

        case "UserStartedSpeaking":
            echoResumeTask?.cancel()
            echoTailActive = false
            serverFinishedSpeaking = true
            audio?.interrupt()
            syncMicGate()
            status = muted ? "Muted" : "Listening"

        case "AgentThinking":
            status = "Thinking"

        case "AgentStartedSpeaking":
            echoResumeTask?.cancel()
            echoTailActive = false
            serverFinishedSpeaking = false
            syncMicGate()
            status = "Speaking"

        case "AgentAudioDone":
            audioLevel = 0
            serverFinishedSpeaking = true
            scheduleEchoResumeIfNeeded()
            status = muted ? "Muted" : "Listening"

        case "ConversationText":
            if let content = event["content"] as? String, !content.isEmpty {
                let role = event["role"] as? String
                let kind: Turn.Kind = (role == "user") ? .user : .agent
                turns.append(Turn(kind: kind, text: content))
            }

        case "FunctionCallRequest":
            await handleFunctionCallRequest(event, over: ws)

        case "FunctionCallCancelled":
            if let id = event["id"] as? String {
                cancelledCallIDs.insert(id)
            }
            if let funcs = event["functions"] as? [[String: Any]] {
                for fn in funcs {
                    if let id = fn["id"] as? String { cancelledCallIDs.insert(id) }
                }
            }

        case "PromptUpdated":
            turns.append(Turn(kind: .system, text: "Updated agent prompt."))

        case "SpeakUpdated":
            let speed = SpeechSpeed.clamped(activeConfig.speakSpeed, for: activeConfig.speakVoiceID)
            turns.append(Turn(kind: .system, text: "Updated voice to \(activeConfig.speakVoiceID) at \(SpeechSpeed.label(speed))."))

        case "ThinkUpdated":
            let modelID = activeConfig.effectiveModelID(from: activeCatalog)
            turns.append(Turn(kind: .system, text: "Switched AI model to \(activeConfig.thinkProvider.displayName) • \(modelID)."))

        case "ListenUpdated":
            turns.append(Turn(kind: .system, text: "Updated speech recognition settings."))

        case "InjectionRefused":
            warning = "Message injection skipped while speaker turn was active."

        case "Warning":
            let desc = event["description"] as? String ?? event["code"] as? String ?? "Deepgram sent a warning."
            warning = desc

        case "Error":
            let desc = event["description"] as? String
                ?? event["message"] as? String
                ?? "Deepgram ended the session."
            throw StudioError(desc)

        default:
            break
        }
    }

    private func continueSessionAfterUpdate() {
        if status == "Connecting" {
            status = muted ? "Muted" : "Listening"
        }
    }

    private func handleFunctionCallRequest(_ event: [String: Any], over ws: URLSessionWebSocketTask) async {
        var calls: [[String: Any]] = []
        if let list = event["functions"] as? [[String: Any]] {
            calls = list
        } else if event["id"] != nil, event["name"] != nil {
            calls = [event]
        }

        for call in calls {
            guard let id = call["id"] as? String,
                  let name = call["name"] as? String else { continue }
            if cancelledCallIDs.contains(id) { continue }
            let argsString = call["arguments"] as? String ?? "{}"
            let output = LocalAgentTools.execute(name: name, argumentsJSON: argsString)
            turns.append(Turn(kind: .tool, text: "\(name)(\(argsString)) → \(output)"))
            if cancelledCallIDs.contains(id) { continue }
            try? await sendJSONAsync([
                "type": "FunctionCallResponse",
                "id": id,
                "name": name,
                "content": output
            ], over: ws)
        }
    }

    private func startKeepAliveLoop(ws: URLSessionWebSocketTask) {
        keepAlive?.cancel()
        keepAlive = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { break }
                if suppressMicUpload.get() || lastAudioFrameAt.elapsed() >= 3.5 {
                    try? await sendJSONAsync(["type": "KeepAlive"], over: ws)
                }
            }
        }
    }

    private func syncMicGate() {
        let shouldSuppress = muted || (echoGuard && (!serverFinishedSpeaking || echoTailActive || (audio?.hasPendingPlayback ?? false)))
        suppressMicUpload.set(shouldSuppress)
    }

    private func scheduleEchoResumeIfNeeded() {
        guard echoGuard, serverFinishedSpeaking, !(audio?.hasPendingPlayback ?? false) else {
            syncMicGate()
            return
        }
        echoTailActive = true
        syncMicGate()
        echoResumeTask?.cancel()
        echoResumeTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            echoTailActive = false
            syncMicGate()
        }
    }

    private func updateLevel(_ rms: Float) {
        audioLevel = max(rms, audioLevel * 0.6)
        levelDecayTask?.cancel()
        levelDecayTask = Task {
            try? await Task.sleep(for: .milliseconds(140))
            if !Task.isCancelled {
                audioLevel *= 0.35
            }
        }
    }

    private func sendJSON(_ payload: [String: Any]) {
        guard let ws = socket else { return }
        Task {
            do {
                try await sendJSONAsync(payload, over: ws)
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    private func sendJSONAsync(_ payload: [String: Any], over ws: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: payload)
        try await ws.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func fail(_ cause: Error) {
        error = cause.localizedDescription
        stop()
    }

    // MARK: - Settings Builders

    static func buildSettingsPayload(
        config: AgentConfiguration,
        catalog: [ThinkModel],
        priorMessages: [[String: String]]
    ) -> [String: Any] {
        var agent: [String: Any] = [
            "listen": ["provider": buildListenProvider(config)],
            "think": buildThinkBlock(config, catalog: catalog),
            "speak": ["provider": buildSpeakProvider(config)]
        ]
        let greeting = config.greeting.trimmingCharacters(in: .whitespacesAndNewlines)
        if !greeting.isEmpty {
            agent["greeting"] = greeting
        }
        if !priorMessages.isEmpty {
            agent["context"] = ["messages": priorMessages]
        }

        return [
            "type": "Settings",
            "audio": [
                "input": ["encoding": "linear16", "sample_rate": 16000],
                "output": ["encoding": "linear16", "sample_rate": 24000, "container": "none"]
            ],
            "agent": agent
        ]
    }

    static func buildListenProvider(_ config: AgentConfiguration) -> [String: Any] {
        var provider: [String: Any] = [
            "type": "deepgram",
            "model": config.listenModel.rawValue
        ]

        if config.listenModel.isFlux {
            provider["version"] = "v2"
            provider["eot_threshold"] = config.eotThreshold
            if config.eagerEotThreshold >= 0.3 {
                provider["eager_eot_threshold"] = config.eagerEotThreshold
            }
            if config.listenModel == .fluxMulti, !config.parsedLanguageHints.isEmpty {
                provider["language_hints"] = config.parsedLanguageHints
            }
        } else {
            if !config.listenLanguage.isEmpty && config.listenLanguage != "auto" {
                provider["language"] = config.listenLanguage
            }
            provider["smart_format"] = config.listenSmartFormat
        }

        if !config.parsedKeyterms.isEmpty {
            provider["keyterms"] = config.parsedKeyterms
        }
        return provider
    }

    static func buildThinkBlock(_ config: AgentConfiguration, catalog: [ThinkModel]) -> [String: Any] {
        let modelID = config.effectiveModelID(from: catalog)
        let selectedModel = catalog.first { $0.provider == config.thinkProvider.rawValue && $0.id == modelID }
        var provider: [String: Any] = [
            "type": config.thinkProvider.rawValue,
            "model": modelID
        ]

        if config.useCustomTemperature && !(selectedModel?.restrictsTemperature ?? false) {
            let clamped = min(
                max(config.temperature, config.thinkProvider.temperatureRange.lowerBound),
                config.thinkProvider.temperatureRange.upperBound
            )
            provider["temperature"] = clamped
        }
        if config.toolsRequireReasoningOff(for: modelID) {
            provider["reasoning_mode"] = "none"
        } else if config.reasoningMode != .none && (selectedModel?.supportsReasoningMode ?? false) {
            provider["reasoning_mode"] = config.reasoningMode.rawValue
        }

        var think: [String: Any] = [
            "provider": provider,
            "prompt": config.prompt
        ]

        let endpointURL = config.customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !endpointURL.isEmpty {
            var endpoint: [String: Any] = ["url": endpointURL]
            let auth = config.customAuthHeader.trimmingCharacters(in: .whitespacesAndNewlines)
            if !auth.isEmpty {
                endpoint["headers"] = ["Authorization": auth]
            }
            think["endpoint"] = endpoint

            let ctx = config.contextLength.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ctx == "max" {
                think["context_length"] = "max"
            } else if let tokens = Int(ctx), tokens > 0 {
                think["context_length"] = tokens
            }
        }

        if config.enableBuiltInTools {
            think["functions"] = LocalAgentTools.definitions
        }
        return think
    }

    static func buildSpeakUpdate(_ config: AgentConfiguration) -> [String: Any] {
        ["type": "UpdateSpeak", "speak": ["provider": buildSpeakProvider(config, includeDefaultSpeed: true)]]
    }

    static func buildSpeakProvider(_ config: AgentConfiguration, includeDefaultSpeed: Bool = false) -> [String: Any] {
        var provider: [String: Any] = [
            "type": "deepgram",
            "model": config.speakVoiceID
        ]
        if config.speakVoiceID.hasPrefix("flux-") {
            provider["version"] = "v2"
        }
        let speed = SpeechSpeed.clamped(config.speakSpeed, for: config.speakVoiceID)
        if speed != SpeechSpeed.normal || (includeDefaultSpeed && SpeechSpeed.range(for: config.speakVoiceID) != nil) {
            provider["speed"] = SpeechSpeed.multiplier(speed)
        }
        return provider
    }
}

// MARK: - Built-in Client-Side Tools

private enum LocalAgentTools {
    static let definitions: [[String: Any]] = [
        [
            "name": "get_current_datetime",
            "description": "Get the user's current local date, time, day of week, and timezone, or format the current time in a specific IANA timezone.",
            "parameters": [
                "type": "object",
                "properties": [
                    "time_zone": [
                        "type": "string",
                        "description": "Optional IANA timezone identifier such as America/New_York or UTC."
                    ]
                ]
            ]
        ],
        [
            "name": "evaluate_math",
            "description": "Evaluate an arithmetic expression accurately (+, -, *, /, %, ^, parentheses).",
            "parameters": [
                "type": "object",
                "properties": [
                    "expression": [
                        "type": "string",
                        "description": "The arithmetic expression to evaluate, e.g. (1250 * 1.085) / 12."
                    ]
                ],
                "required": ["expression"]
            ]
        ]
    ]

    static func execute(name: String, argumentsJSON: String) -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8)) as? [String: Any]) ?? [:]
        switch name {
        case "get_current_datetime":
            let tzID = args["time_zone"] as? String
            let tz = tzID.flatMap(TimeZone.init(identifier:)) ?? TimeZone.current
            let formatter = DateFormatter()
            formatter.dateStyle = .full
            formatter.timeStyle = .long
            formatter.timeZone = tz
            return formatter.string(from: Date())

        case "evaluate_math":
            let expr = args["expression"] as? String ?? ""
            do {
                let value = try SafeMathParser.evaluate(expr)
                if value.rounded(.towardZero) == value && abs(value) < 1e15 {
                    return String(format: "%.0f", value)
                }
                return String(format: "%.6g", value)
            } catch {
                return "Error: \(error.localizedDescription)"
            }

        default:
            return "Unknown tool: \(name)"
        }
    }
}

private enum SafeMathParser {
    static func evaluate(_ input: String) throws -> Double {
        let chars = Array(input.filter { !$0.isWhitespace })
        var index = 0
        guard !chars.isEmpty else { throw StudioError("Empty math expression.") }
        let value = try parseExpression(chars, &index)
        guard index == chars.count else {
            throw StudioError("Unexpected token '\(chars[index])'.")
        }
        return value
    }

    private static func parseExpression(_ chars: [Character], _ i: inout Int) throws -> Double {
        var value = try parseTerm(chars, &i)
        while i < chars.count && (chars[i] == "+" || chars[i] == "-") {
            let op = chars[i]; i += 1
            let rhs = try parseTerm(chars, &i)
            value = op == "+" ? value + rhs : value - rhs
        }
        return value
    }

    private static func parseTerm(_ chars: [Character], _ i: inout Int) throws -> Double {
        var value = try parsePower(chars, &i)
        while i < chars.count && (chars[i] == "*" || chars[i] == "/" || chars[i] == "%") {
            let op = chars[i]; i += 1
            let rhs = try parsePower(chars, &i)
            if (op == "/" || op == "%") && rhs == 0 {
                throw StudioError("Division by zero.")
            }
            if op == "*" { value *= rhs }
            else if op == "/" { value /= rhs }
            else { value = value.truncatingRemainder(dividingBy: rhs) }
        }
        return value
    }

    private static func parsePower(_ chars: [Character], _ i: inout Int) throws -> Double {
        let base = try parseUnary(chars, &i)
        if i < chars.count && chars[i] == "^" {
            i += 1
            let exp = try parsePower(chars, &i)
            return pow(base, exp)
        }
        return base
    }

    private static func parseUnary(_ chars: [Character], _ i: inout Int) throws -> Double {
        if i < chars.count && chars[i] == "-" {
            i += 1
            return -(try parseUnary(chars, &i))
        }
        if i < chars.count && chars[i] == "+" {
            i += 1
            return try parseUnary(chars, &i)
        }
        return try parsePrimary(chars, &i)
    }

    private static func parsePrimary(_ chars: [Character], _ i: inout Int) throws -> Double {
        guard i < chars.count else { throw StudioError("Unexpected end of expression.") }
        if chars[i] == "(" {
            i += 1
            let inner = try parseExpression(chars, &i)
            guard i < chars.count && chars[i] == ")" else {
                throw StudioError("Missing closing parenthesis.")
            }
            i += 1
            return inner
        }
        let start = i
        var hasDot = false
        while i < chars.count && (chars[i].isNumber || (chars[i] == "." && !hasDot)) {
            if chars[i] == "." { hasDot = true }
            i += 1
        }
        guard i > start, let num = Double(String(chars[start..<i])) else {
            throw StudioError("Invalid number near '\(chars[start])'.")
        }
        return num
    }
}

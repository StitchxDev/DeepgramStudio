import Foundation
import UniformTypeIdentifiers

// MARK: - Voice Agent Think (LLM) Models

struct ThinkProvider: RawRepresentable, Hashable, Identifiable {
    let rawValue: String

    static let open_ai = Self(rawValue: "open_ai")
    static let anthropic = Self(rawValue: "anthropic")
    static let aws_bedrock = Self(rawValue: "aws_bedrock")
    static let custom = Self(rawValue: "custom")

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .open_ai: return "OpenAI"
        case .anthropic: return "Anthropic"
        case Self(rawValue: "google"): return "Google"
        case Self(rawValue: "deepgram"): return "Deepgram"
        case Self(rawValue: "groq"): return "Groq"
        case Self(rawValue: "nvidia"): return "NVIDIA"
        case .aws_bedrock: return "AWS Bedrock"
        case .custom: return "Custom Endpoint"
        default: return rawValue
        }
    }

    var usesManagedCatalog: Bool {
        self != .aws_bedrock && self != .custom
    }

    var requiresEndpoint: Bool {
        self == .aws_bedrock || self == .custom
    }

    var temperatureRange: ClosedRange<Double> {
        self == .anthropic ? 0.0...1.0 : 0.0...2.0
    }
}

enum ReasoningMode: String, CaseIterable, Identifiable {
    case none = ""
    case low
    case medium
    case high

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "Default"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }
}

struct ThinkModel: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let provider: String

    var supportsReasoningMode: Bool {
        id.hasPrefix("gpt-5") || id.hasPrefix("gpt-6") || provider == "deepgram"
    }

    /// OpenAI GPT-5+ reasoning models may reject custom temperature values.
    var restrictsTemperature: Bool {
        id.hasPrefix("gpt-5") || id.hasPrefix("gpt-6")
    }

    static let fallbackCatalog: [ThinkModel] = [
        // OpenAI
        ThinkModel(id: "gpt-4o-mini", name: "GPT-4o mini", provider: "open_ai"),
        ThinkModel(id: "gpt-4o", name: "GPT-4o", provider: "open_ai"),
        ThinkModel(id: "gpt-4.1-mini", name: "GPT-4.1 mini", provider: "open_ai"),
        ThinkModel(id: "gpt-4.1-nano", name: "GPT-4.1 nano", provider: "open_ai"),
        ThinkModel(id: "gpt-4.1", name: "GPT-4.1", provider: "open_ai"),
        ThinkModel(id: "gpt-5-mini", name: "GPT-5 mini", provider: "open_ai"),
        ThinkModel(id: "gpt-5-nano", name: "GPT-5 nano", provider: "open_ai"),
        ThinkModel(id: "gpt-5", name: "GPT-5", provider: "open_ai"),
        ThinkModel(id: "gpt-5.1", name: "GPT-5.1 Thinking", provider: "open_ai"),
        ThinkModel(id: "gpt-5.2", name: "GPT-5.2", provider: "open_ai"),
        ThinkModel(id: "gpt-5.4-mini", name: "GPT-5.4 mini", provider: "open_ai"),
        ThinkModel(id: "gpt-5.4-nano", name: "GPT-5.4 nano", provider: "open_ai"),
        ThinkModel(id: "gpt-5.4", name: "GPT-5.4", provider: "open_ai"),
        ThinkModel(id: "gpt-5.5", name: "GPT-5.5", provider: "open_ai"),
        ThinkModel(id: "gpt-5.6-luna", name: "GPT-5.6 Luna", provider: "open_ai"),
        ThinkModel(id: "gpt-5.6-terra", name: "GPT-5.6 Terra", provider: "open_ai"),
        ThinkModel(id: "gpt-6-luna", name: "GPT-6 Luna", provider: "open_ai"),
        // Anthropic
        ThinkModel(id: "claude-haiku-4-5", name: "Claude Haiku 4.5", provider: "anthropic"),
        ThinkModel(id: "claude-sonnet-4-5", name: "Claude Sonnet 4.5", provider: "anthropic"),
        ThinkModel(id: "claude-sonnet-4-6", name: "Claude Sonnet 4.6", provider: "anthropic"),
        ThinkModel(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", provider: "anthropic"),
        ThinkModel(id: "claude-sonnet-5", name: "Claude Sonnet 5", provider: "anthropic"),
        ThinkModel(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", provider: "anthropic"),
        // Google
        ThinkModel(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash", provider: "google"),
        ThinkModel(id: "gemini-2.5-flash-lite", name: "Gemini 2.5 Flash Lite", provider: "google"),
        ThinkModel(id: "gemini-3-flash-preview", name: "Gemini 3.0 Flash Preview", provider: "google"),
        ThinkModel(id: "gemini-3.1-flash-lite", name: "Gemini 3.1 Flash Lite", provider: "google"),
        ThinkModel(id: "gemini-3.1-pro-preview", name: "Gemini 3.1 Pro Preview", provider: "google"),
        ThinkModel(id: "gemini-3.5-flash", name: "Gemini 3.5 Flash", provider: "google"),
        ThinkModel(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", provider: "google"),
        // Deepgram
        ThinkModel(id: "think-fast", name: "Think Fast", provider: "deepgram"),
        ThinkModel(id: "phonellm-mini-alpha-2-fp8", name: "PhoneLLM Mini Alpha 2 FP8", provider: "deepgram"),
        // Groq & NVIDIA
        ThinkModel(id: "openai/gpt-oss-20b", name: "GPT OSS 20B", provider: "groq"),
        ThinkModel(id: "nvidia/nemotron-3.5-lightning-30b-a3b", name: "Nemotron 3.5 Lightning 30B A3B", provider: "nvidia")
    ]
}

// MARK: - Voice Agent Listen (STT) & Prompt Presets

struct AgentListenModel: RawRepresentable, Hashable, Identifiable {
    let rawValue: String
    static let fluxEn = Self(rawValue: "flux-general-en")
    static let fluxMulti = Self(rawValue: "flux-general-multi")
    static let nova3 = Self(rawValue: "nova-3")

    var id: String { rawValue }
    var isFlux: Bool { rawValue.hasPrefix("flux-") }
    var displayName: String {
        switch self {
        case .fluxEn: return "Flux English (V2)"
        case .fluxMulti: return "Flux Multilingual (V2)"
        default: return rawValue
        }
    }
}

struct PromptPreset: Identifiable {
    let id: String
    let title: String
    let prompt: String
    let greeting: String

    static let all: [PromptPreset] = [
        PromptPreset(
            id: "helpful",
            title: "Helpful Assistant",
            prompt: "You are a helpful voice assistant. Keep your replies brief and conversational.",
            greeting: "Hi there! How can I help you today?"
        ),
        PromptPreset(
            id: "concise",
            title: "Direct & Concise",
            prompt: "Answer in one or two crisp spoken sentences without bullet points or markdown formatting.",
            greeting: ""
        ),
        PromptPreset(
            id: "tutor",
            title: "Language Tutor",
            prompt: "You are a patient conversational tutor. Speak naturally, gently correct mistakes, and ask one follow-up question.",
            greeting: "Hello! Ready to practice? What would you like to talk about today?"
        ),
        PromptPreset(
            id: "support",
            title: "Customer Support",
            prompt: "You are a calm, empathetic support specialist. Clarify the issue in one step at a time and confirm resolution.",
            greeting: "Thanks for reaching out! What can I help troubleshoot for you?"
        ),
        PromptPreset(
            id: "brainstorm",
            title: "Creative Partner",
            prompt: "You are a sharp brainstorming partner. Offer concrete ideas, challenge assumptions lightly, and keep momentum high.",
            greeting: "Hey! Tell me what you're building or figuring out."
        )
    ]
}

enum InjectionBehavior: String, CaseIterable, Identifiable {
    case `default`
    case interrupt
    case queue

    var id: String { rawValue }
    var label: String {
        switch self {
        case .default: return "Wait if busy"
        case .interrupt: return "Interrupt"
        case .queue: return "Queue"
        }
    }
}

struct AgentConfiguration: Equatable {
    var thinkProvider: ThinkProvider = .open_ai
    var thinkModelID: String = "gpt-4o-mini"
    var customModelID: String = ""
    var customEndpointURL: String = ""
    var customAuthHeader: String = ""
    var useCustomTemperature: Bool = false
    var temperature: Double = 0.7
    var reasoningMode: ReasoningMode = .none
    var contextLength: String = ""
    var prompt: String = PromptPreset.all[0].prompt
    var greeting: String = ""

    var listenModel: AgentListenModel = .fluxEn
    var listenLanguage: String = "en"
    var languageHintsText: String = "en, es"
    var keytermsText: String = ""
    var eotThreshold: Double = 0.7
    var eagerEotThreshold: Double = 0.0
    var listenSmartFormat: Bool = true

    var speakVoiceID: String = "aura-2-thalia-en"
    var speakSpeed = SpeechSpeed.normal

    var enableBuiltInTools: Bool = true
    var continueHistory: Bool = true

    func effectiveModelID(from catalog: [ThinkModel]) -> String {
        if thinkProvider.usesManagedCatalog {
            let matching = catalog.filter { $0.provider == thinkProvider.rawValue }
            if matching.contains(where: { $0.id == thinkModelID }) {
                return thinkModelID
            }
            return matching.first?.id ?? thinkModelID
        }
        return customModelID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func toolsRequireReasoningOff(for modelID: String) -> Bool {
        thinkProvider == .open_ai && enableBuiltInTools &&
            (modelID == "gpt-6-luna" || modelID.hasPrefix("gpt-6-luna-"))
    }

    var parsedKeyterms: [String] {
        keytermsText
            .split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var parsedLanguageHints: [String] {
        languageHintsText
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - TTS Voices & Output Formats

enum SpeechSpeed {
    static let normal = 100
    static let step = 5

    // Store hundredths of normal speed so the menu and requests use exact 0.05 steps.
    static func range(for voiceID: String) -> ClosedRange<Int>? {
        if voiceID.hasPrefix("flux-"), voiceID.hasSuffix("-en") { return 50...150 }
        if voiceID.hasPrefix("aura-"), voiceID.hasSuffix("-en") { return 70...150 }
        // Deepgram recommends 0.90× or higher to avoid disfluencies in Aura-2 Spanish.
        if voiceID.hasPrefix("aura-2-"), voiceID.hasSuffix("-es") { return 90...150 }
        return nil
    }

    static func clamped(_ speed: Int, for voiceID: String) -> Int {
        guard let range = range(for: voiceID) else { return normal }
        let bounded = min(max(speed, range.lowerBound), range.upperBound)
        return ((bounded + step / 2) / step) * step
    }

    static func multiplier(_ speed: Int) -> Double {
        Double(speed) / Double(normal)
    }

    static func label(_ speed: Int) -> String {
        multiplier(speed).formatted(.number.precision(.fractionLength(2))) + "×"
    }
}

struct TTSVoice: Identifiable, Hashable {
    let id: String
    let name: String
    let architecture: String
    let languages: [String]
    let accent: String
    let tags: [String]
    let sampleURL: URL?

    var isFlux: Bool {
        architecture == "flux" || id.hasPrefix("flux-")
    }

    var displayName: String {
        let base = name.prefix(1).uppercased() + name.dropFirst()
        if accent.isEmpty { return base }
        return "\(base) (\(accent))"
    }

    var subtitle: String {
        let parts = ([accent].filter { !$0.isEmpty }) + tags.prefix(3)
        return parts.joined(separator: " • ")
    }

    var categoryLabel: String {
        if isFlux {
            let code = languages.first ?? "en"
            return "Flux • " + (Locale.current.localizedString(forLanguageCode: code) ?? code)
        }
        if architecture == "aura" { return "Aura-1 (Legacy)" }
        let primaryLang = languages.first ?? "en"
        switch primaryLang.prefix(2) {
        case "en": return "Aura-2 • English"
        case "es": return "Aura-2 • Spanish"
        case "fr": return "Aura-2 • French"
        case "de": return "Aura-2 • German"
        case "nl": return "Aura-2 • Dutch"
        case "it": return "Aura-2 • Italian"
        case "ja": return "Aura-2 • Japanese"
        default: return "Aura-2 • Other"
        }
    }

    static let fluxVoices: [TTSVoice] = [
        TTSVoice(id: "flux-kit-en", name: "Kit", architecture: "flux", languages: ["en"], accent: "British", tags: ["masculine", "friendly", "energetic", "helpful"], sampleURL: nil),
        TTSVoice(id: "flux-hannah-en", name: "Hannah", architecture: "flux", languages: ["en"], accent: "American", tags: ["feminine", "clear", "confident", "thoughtful"], sampleURL: nil),
        TTSVoice(id: "flux-alexis-en", name: "Alexis", architecture: "flux", languages: ["en"], accent: "American", tags: ["feminine", "professional", "calm", "empathetic"], sampleURL: nil),
        TTSVoice(id: "flux-cliff-en", name: "Cliff", architecture: "flux", languages: ["en"], accent: "American", tags: ["masculine", "deep", "confident", "calm"], sampleURL: nil),
        TTSVoice(id: "flux-sienna-en", name: "Sienna", architecture: "flux", languages: ["en"], accent: "American", tags: ["feminine", "warm", "caring", "professional"], sampleURL: nil),
        TTSVoice(id: "flux-cole-en", name: "Cole", architecture: "flux", languages: ["en"], accent: "American", tags: ["masculine", "friendly", "clear", "engaging"], sampleURL: nil),
        TTSVoice(id: "flux-brooke-en", name: "Brooke", architecture: "flux", languages: ["en"], accent: "American", tags: ["feminine", "friendly", "intelligent", "confident"], sampleURL: nil)
    ]

    static let fallbackCatalog: [TTSVoice] = fluxVoices + [
        TTSVoice(id: "aura-2-thalia-en", name: "thalia", architecture: "aura-2", languages: ["en", "en-US"], accent: "American", tags: ["feminine", "clear", "confident", "energetic"], sampleURL: nil),
        TTSVoice(id: "aura-2-asteria-en", name: "asteria", architecture: "aura-2", languages: ["en", "en-US"], accent: "American", tags: ["feminine", "clear", "knowledgeable", "energetic"], sampleURL: nil),
        TTSVoice(id: "aura-2-orion-en", name: "orion", architecture: "aura-2", languages: ["en", "en-US"], accent: "American", tags: ["masculine", "approachable", "comfortable", "calm"], sampleURL: nil),
        TTSVoice(id: "aura-2-apollo-en", name: "apollo", architecture: "aura-2", languages: ["en", "en-US"], accent: "American", tags: ["masculine", "confident", "comfortable", "casual"], sampleURL: nil),
        TTSVoice(id: "aura-2-andromeda-en", name: "andromeda", architecture: "aura-2", languages: ["en", "en-US"], accent: "American", tags: ["feminine", "casual", "expressive"], sampleURL: nil),
        TTSVoice(id: "aura-2-athena-en", name: "athena", architecture: "aura-2", languages: ["en", "en-GB"], accent: "British", tags: ["feminine", "calm", "smooth", "professional"], sampleURL: nil),
        TTSVoice(id: "aura-2-draco-en", name: "draco", architecture: "aura-2", languages: ["en", "en-GB"], accent: "British", tags: ["masculine", "warm", "baritone", "trustworthy"], sampleURL: nil),
        TTSVoice(id: "aura-2-luna-en", name: "luna", architecture: "aura-2", languages: ["en", "en-US"], accent: "American", tags: ["feminine", "friendly", "natural", "engaging"], sampleURL: nil),
        TTSVoice(id: "aura-2-zeus-en", name: "zeus", architecture: "aura-2", languages: ["en", "en-US"], accent: "American", tags: ["masculine", "deep", "trustworthy", "smooth"], sampleURL: nil),
        TTSVoice(id: "aura-2-agustina-es", name: "agustina", architecture: "aura-2", languages: ["es", "es-ES"], accent: "Peninsular", tags: ["feminine", "calm", "clear", "expressive"], sampleURL: nil),
        TTSVoice(id: "aura-2-alvaro-es", name: "alvaro", architecture: "aura-2", languages: ["es", "es-ES"], accent: "Peninsular", tags: ["masculine", "calm", "professional"], sampleURL: nil),
        TTSVoice(id: "aura-2-agathe-fr", name: "agathe", architecture: "aura-2", languages: ["fr", "fr-FR"], accent: "French", tags: ["feminine", "charismatic", "friendly"], sampleURL: nil),
        TTSVoice(id: "aura-2-viktoria-de", name: "viktoria", architecture: "aura-2", languages: ["de", "de-DE"], accent: "German", tags: ["feminine", "charismatic", "warm"], sampleURL: nil),
        TTSVoice(id: "aura-2-rhea-nl", name: "rhea", architecture: "aura-2", languages: ["nl", "nl-NL"], accent: "Dutch", tags: ["feminine", "caring", "warm"], sampleURL: nil),
        TTSVoice(id: "aura-2-ama-ja", name: "ama", architecture: "aura-2", languages: ["ja", "ja-JP"], accent: "Japanese", tags: ["feminine", "casual", "natural"], sampleURL: nil)
    ]
}

enum TTSFormat: String, CaseIterable, Identifiable {
    case mp3
    case wav
    case aac
    case flac
    case opus

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mp3: return "MP3"
        case .wav: return "WAV (PCM)"
        case .aac: return "AAC"
        case .flac: return "FLAC"
        case .opus: return "Opus (Ogg)"
        }
    }

    var encoding: String {
        self == .wav ? "linear16" : rawValue
    }

    var container: String? {
        switch self {
        case .wav: return "wav"
        case .opus: return "ogg"
        default: return nil
        }
    }

    var fileExtension: String {
        self == .opus ? "ogg" : rawValue
    }

    var utType: UTType {
        switch self {
        case .mp3: return .mp3
        case .wav: return .wav
        default: return UTType(filenameExtension: fileExtension) ?? .audio
        }
    }

    var supportsInAppPlayback: Bool {
        self != .opus
    }

    var supportsSampleRate: Bool {
        self != .mp3
    }

    var supportsBitRate: Bool {
        self == .mp3 || self == .aac || self == .opus
    }
}

struct SpeechGenerationResult {
    let data: Data
    let format: TTSFormat
    let characterCount: Int?
    let modelName: String?
    let requestID: String?
    let chunkCount: Int
}

struct SpeechProgress: Equatable, Sendable {
    let completedChunks: Int
    let totalChunks: Int
    let receivedBytes: Int
}

// MARK: - Speech-to-Text (Listen) Models & Results

struct STTModelOption: Identifiable, Hashable {
    let id: String
    let label: String
    var batch = true
    var streaming = true

    static let builtIn: [STTModelOption] = [
        STTModelOption(id: "nova-3", label: "Nova-3 (General)"),
        STTModelOption(id: "nova-3-medical", label: "Nova-3 Medical"),
        STTModelOption(id: "nova-2", label: "Nova-2 (General)"),
        STTModelOption(id: "nova-2-meeting", label: "Nova-2 Meeting"),
        STTModelOption(id: "nova-2-phonecall", label: "Nova-2 Phonecall"),
        STTModelOption(id: "nova-2-finance", label: "Nova-2 Finance"),
        STTModelOption(id: "nova-2-medical", label: "Nova-2 Medical"),
        STTModelOption(id: "whisper-large", label: "Whisper Large", streaming: false)
    ]
}

struct LanguageOption: Identifiable, Hashable {
    let id: String
    let label: String

    static let common: [LanguageOption] = [
        LanguageOption(id: "multi", label: "Multilingual (Code-switching)"),
        LanguageOption(id: "auto", label: "Auto-detect Language"),
        LanguageOption(id: "en", label: "English (en)"),
        LanguageOption(id: "en-US", label: "English US (en-US)"),
        LanguageOption(id: "en-GB", label: "English UK (en-GB)"),
        LanguageOption(id: "es", label: "Spanish (es)"),
        LanguageOption(id: "fr", label: "French (fr)"),
        LanguageOption(id: "de", label: "German (de)"),
        LanguageOption(id: "pt", label: "Portuguese (pt)"),
        LanguageOption(id: "it", label: "Italian (it)"),
        LanguageOption(id: "nl", label: "Dutch (nl)"),
        LanguageOption(id: "ja", label: "Japanese (ja)"),
        LanguageOption(id: "ko", label: "Korean (ko)"),
        LanguageOption(id: "zh", label: "Chinese (zh)"),
        LanguageOption(id: "hi", label: "Hindi (hi)")
    ]
}

enum RedactCategory: String, CaseIterable, Identifiable {
    case pci
    case pii
    case numbers
    case ssn

    var id: String { rawValue }
    var label: String {
        switch self {
        case .pci: return "Payment Cards (PCI)"
        case .pii: return "Personal Info (PII)"
        case .numbers: return "Numbers"
        case .ssn: return "SSN"
        }
    }
}

struct STTOptions: Equatable {
    var model: String = "nova-3"
    var language: String = "multi"
    var smartFormat: Bool = true
    var diarize: Bool = true
    var utterances: Bool = true
    var paragraphs: Bool = true
    var summarize: Bool = false
    var sentiment: Bool = false
    var topics: Bool = false
    var intents: Bool = false
    var profanityFilter: Bool = false
    var fillerWords: Bool = false
    var redactCategories: Set<RedactCategory> = []
    var keytermsText: String = ""

    var parsedKeyterms: [String] {
        keytermsText
            .split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

struct UtteranceItem: Identifiable, Hashable {
    let id: String
    let speaker: Int?
    let start: Double
    let end: Double
    let transcript: String
    let confidence: Double
}

struct SentimentScore: Hashable {
    let sentiment: String
    let score: Double
}

struct SentimentSegment: Identifiable, Hashable {
    let id = UUID()
    let text: String
    let sentiment: String
    let score: Double
}

struct TopicItem: Identifiable, Hashable {
    let id = UUID()
    let topic: String
    let confidence: Double
}

struct IntentItem: Identifiable, Hashable {
    let id = UUID()
    let intent: String
    let confidence: Double
}

struct TranscriptResult {
    let transcript: String
    let paragraphTranscript: String?
    let duration: Double
    let confidence: Double
    let detectedLanguage: String?
    let summary: String?
    let averageSentiment: SentimentScore?
    let sentimentSegments: [SentimentSegment]
    let utterances: [UtteranceItem]
    let topics: [TopicItem]
    let intents: [IntentItem]
    let rawJSON: String

    var displayTranscript: String {
        if let paragraphTranscript, !paragraphTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return paragraphTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return transcript
    }

    func formattedText(includeSpeakers: Bool) -> String {
        if includeSpeakers && !utterances.isEmpty {
            return utterances.map { item in
                let label = item.speaker.map { "Speaker \($0)" } ?? "Speaker"
                return "[\(formatTimestamp(item.start)) • \(label)] \(item.transcript)"
            }.joined(separator: "\n\n")
        }
        return displayTranscript
    }

    func srtExport() -> String {
        let segments: [(Double, Double, String)]
        if !utterances.isEmpty {
            segments = utterances.map { u in
                let prefix = u.speaker.map { "Speaker \($0): " } ?? ""
                return (u.start, max(u.end, u.start + 0.5), prefix + u.transcript)
            }
        } else {
            segments = [(0, max(duration, 1), displayTranscript)]
        }
        return segments.enumerated().map { idx, seg in
            "\(idx + 1)\n\(formatSRTTime(seg.0)) --> \(formatSRTTime(seg.1))\n\(seg.2)"
        }.joined(separator: "\n\n")
    }

    func vttExport() -> String {
        let body: String
        if !utterances.isEmpty {
            body = utterances.map { u in
                let prefix = u.speaker.map { "<v Speaker \($0)>" } ?? ""
                return "\(formatVTTTime(u.start)) --> \(formatVTTTime(max(u.end, u.start + 0.5)))\n\(prefix)\(u.transcript)"
            }.joined(separator: "\n\n")
        } else {
            body = "00:00:00.000 --> \(formatVTTTime(max(duration, 1)))\n\(displayTranscript)"
        }
        return "WEBVTT\n\n" + body
    }
}

// MARK: - Account / Management API Models

struct ProjectInfo: Identifiable, Decodable {
    let project_id: String
    let name: String
    var id: String { project_id }
}

struct BalanceInfo: Identifiable, Decodable {
    let balance_id: String
    let amount: Double
    let units: String
    var id: String { balance_id }
}

struct AccountInfo {
    let project: ProjectInfo
    let balances: [BalanceInfo]
    let totalHoursUsed30d: Double?
    let totalRequests30d: Int?

    var formattedBalance: String? {
        guard !balances.isEmpty else { return nil }
        let total = balances.reduce(0.0) { $0 + $1.amount }
        let units = balances.first?.units.uppercased() ?? "USD"
        if units == "USD" {
            return String(format: "$%.2f", total)
        }
        return String(format: "%.2f %@", total, units)
    }
}

// MARK: - Formatting Helpers

func formatTimestamp(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded(.down)))
    let mins = total / 60
    let secs = total % 60
    let hrs = mins / 60
    if hrs > 0 {
        return String(format: "%d:%02d:%02d", hrs, mins % 60, secs)
    }
    return String(format: "%02d:%02d", mins, secs)
}

private func formatSRTTime(_ seconds: Double) -> String {
    let ms = max(0, Int((seconds * 1000).rounded()))
    let hrs = ms / 3_600_000
    let mins = (ms % 3_600_000) / 60_000
    let secs = (ms % 60_000) / 1000
    let rem = ms % 1000
    return String(format: "%02d:%02d:%02d,%03d", hrs, mins, secs, rem)
}

private func formatVTTTime(_ seconds: Double) -> String {
    let ms = max(0, Int((seconds * 1000).rounded()))
    let hrs = ms / 3_600_000
    let mins = (ms % 3_600_000) / 60_000
    let secs = (ms % 60_000) / 1000
    let rem = ms % 1000
    return String(format: "%02d:%02d:%02d.%03d", hrs, mins, secs, rem)
}

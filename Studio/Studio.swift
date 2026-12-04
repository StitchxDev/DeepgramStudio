import SwiftUI

@main
struct StudioApp: App {
    var body: some Scene {
        Window("Deepgram Studio", id: "studio") {
            Studio().preferredColorScheme(.dark)
        }
        .defaultSize(width: 980, height: 740)
        .windowResizability(.contentMinSize)
    }
}

private enum Page: String, CaseIterable {
    case agent = "Voice Agent"
    case tts = "Text to Speech"
    case stt = "Speech to Text"

    var icon: String {
        switch self {
        case .agent: return "waveform.circle"
        case .tts: return "speaker.wave.2"
        case .stt: return "text.quote"
        }
    }

    var subtitle: String {
        switch self {
        case .agent: return "Talk or message a real-time Deepgram Voice Agent with selectable AI models."
        case .tts: return "Turn a script into natural speech with Aura-2 and Flux voices."
        case .stt: return "Transcribe files, remote URLs, or live microphone audio with Audio Intelligence."
        }
    }
}

private enum Preferences {
    static let defaults = UserDefaults.standard

    static func loadAgentConfig() -> AgentConfiguration {
        var config = AgentConfiguration()
        if let rawProvider = defaults.string(forKey: "agent.thinkProvider") {
            config.thinkProvider = ThinkProvider(rawValue: rawProvider)
        }
        if let modelID = defaults.string(forKey: "agent.thinkModelID"), !modelID.isEmpty {
            config.thinkModelID = modelID
        }
        if let voiceID = defaults.string(forKey: "agent.speakVoiceID"), !voiceID.isEmpty {
            config.speakVoiceID = voiceID
        }
        config.speakSpeed = defaults.object(forKey: "agent.speakSpeed") as? Int ?? SpeechSpeed.normal
        if let rawListen = defaults.string(forKey: "agent.listenModel") {
            config.listenModel = AgentListenModel(rawValue: rawListen)
        }
        if let prompt = defaults.string(forKey: "agent.prompt"), !prompt.isEmpty {
            config.prompt = prompt
        }
        return config
    }

    static func saveAgentConfig(_ config: AgentConfiguration) {
        defaults.set(config.thinkProvider.rawValue, forKey: "agent.thinkProvider")
        defaults.set(config.thinkModelID, forKey: "agent.thinkModelID")
        defaults.set(config.speakVoiceID, forKey: "agent.speakVoiceID")
        defaults.set(config.speakSpeed, forKey: "agent.speakSpeed")
        defaults.set(config.listenModel.rawValue, forKey: "agent.listenModel")
        defaults.set(config.prompt, forKey: "agent.prompt")
    }

    static func loadTTSVoiceID() -> String {
        defaults.string(forKey: "tts.voiceID") ?? "aura-2-thalia-en"
    }

    static func saveTTSVoiceID(_ id: String) {
        defaults.set(id, forKey: "tts.voiceID")
    }
}

private struct Studio: View {
    @State private var page = Page.agent
    @State private var key = ""
    @State private var draft = ""
    @State private var keySheet = false
    @State private var error: String?
    @State private var keyError: String?

    @StateObject private var agent = Agent()
    @StateObject private var liveTranscriber = LiveTranscriber()
    @StateObject private var previewPlayer = VoicePreviewPlayer()

    @State private var agentConfig = Preferences.loadAgentConfig()
    @State private var ttsVoiceID = Preferences.loadTTSVoiceID()

    @State private var thinkModels: [ThinkModel] = ThinkModel.fallbackCatalog
    @State private var speechVoices = TTSVoice.fallbackCatalog.filter { !$0.isFlux }
    @State private var fluxVoices = TTSVoice.fluxVoices
    @State private var recognitionModels = STTModelOption.builtIn
    @State private var catalogMessage: String?

    private var voices: [TTSVoice] {
        let apiIDs = Set(speechVoices.map(\.id))
        return speechVoices + fluxVoices.filter { !apiIDs.contains($0.id) }
    }

    private var agentListenModels: [AgentListenModel] {
        [.fluxEn, .fluxMulti] + recognitionModels.filter { $0.streaming && $0.id.hasPrefix("nova") }
            .map { AgentListenModel(rawValue: $0.id) }
    }
    @State private var isRefreshingModels = false

    @State private var accountInfo: AccountInfo?
    @State private var loadingAccount = false
    @State private var speechCleanup: (() -> Void)?
    @State private var transcriptCleanup: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Text(page.rawValue).font(.system(size: 34, weight: .semibold))
                        Spacer()
                        Button {
                            Task { await refreshCatalogs() }
                        } label: {
                            Label(isRefreshingModels ? "Refreshing…" : "Refresh catalog", systemImage: "arrow.clockwise")
                        }
                        .disabled(isRefreshingModels)
                    }
                    Text(page.subtitle).foregroundStyle(.secondary).padding(.top, -14)
                    if let catalogMessage {
                        Text(catalogMessage).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                    }
                    switch page {
                    case .agent:
                        VoiceAgentView(
                            agent: agent,
                            config: $agentConfig,
                            thinkModels: thinkModels,
                            voices: voices,
                            key: key,
                            listenModels: agentListenModels,
                            previewPlayer: previewPlayer,
                            onRequireKey: showKey,
                            onError: { error = $0 }
                        )
                    case .tts:
                        SpeechView(
                            key: key,
                            voices: voices,
                            previewPlayer: previewPlayer,
                            selectedVoiceID: $ttsVoiceID,
                            onRequireKey: showKey,
                            onError: { error = $0 },
                            onRegisterCleanup: { speechCleanup = $0 }
                        )
                    case .stt:
                        TranscriptView(
                            key: key,
                            live: liveTranscriber,
                            models: recognitionModels,
                            onRequireKey: showKey,
                            onError: { error = $0 },
                            onRegisterCleanup: { transcriptCleanup = $0 }
                        )
                    }
                }
                .padding(32)
                .frame(maxWidth: 920, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(minWidth: 840, minHeight: 580)
        .background(studioCanvas)
        .tint(studioMint)
        .onAppear {
            do {
                key = try KeyStore.local().read() ?? ""
            } catch {
                self.error = "Couldn’t load the local API key. \(error.localizedDescription)"
            }
            Task {
                await refreshCatalogs()
                if !key.isEmpty { await refreshAccount() }
            }
        }
        .onChange(of: agentConfig) { _, next in
            Preferences.saveAgentConfig(next)
        }
        .onChange(of: ttsVoiceID) { _, next in
            Preferences.saveTTSVoiceID(next)
        }
        .onDisappear {
            agent.stop()
            liveTranscriber.stop()
            previewPlayer.stop()
            speechCleanup?()
            transcriptCleanup?()
        }
        .sheet(isPresented: $keySheet, onDismiss: { draft = "" }) { keyManagementSheet }
        .alert(
            "Deepgram Studio",
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "waveform").foregroundStyle(studioMint).font(.title2.bold())
                Text("Deepgram Studio").font(.headline)
            }
            .padding(.bottom, 28)

            Text("WORKSPACE").captionLabel()
            ForEach(Page.allCases, id: \.self) { item in
                Button {
                    switchPage(to: item)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon).frame(width: 20)
                        Text(item.rawValue)
                        Spacer()
                    }
                    .padding(10)
                    .background(
                        page == item ? studioMint.opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                    .foregroundStyle(page == item ? studioMint : Color.secondary)
                }
                .buttonStyle(.plain)
            }

            Spacer()

            if let accountInfo {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("PROJECT").captionLabel()
                        Spacer()
                        Button {
                            Task { await refreshAccount() }
                        } label: {
                            Image(systemName: "arrow.clockwise").font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .disabled(loadingAccount)
                    }
                    Text(accountInfo.project.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if let balance = accountInfo.formattedBalance {
                        Text("Balance: \(balance)")
                            .font(.caption.monospaced())
                            .foregroundStyle(studioMint)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
            }

            Divider().padding(.vertical, 4)

            Button {
                showKey()
            } label: {
                Label(key.isEmpty ? "Add API key" : "Manage API key", systemImage: "key")
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .frame(width: 212)
        .background(studioSurface)
    }

    private var keyManagementSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Deepgram API key").font(.title2.bold())
            Text(KeyStore.canPersist
                 ? "Your API key is encrypted and saved on this Mac. All tools use your Deepgram project’s credits."
                 : "Your Mac’s Secure Enclave is unavailable. You can use your API key until you quit Deepgram Studio.")
                .foregroundStyle(.secondary)

            SecureField("Paste your API key", text: $draft).textFieldStyle(.roundedBorder)

            if key.isEmpty {
                Button("Import from Keychain…") { importLegacyKey() }
                    .help("Import a key saved by an earlier version. macOS may ask for access.")
            }

            if let accountInfo {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Connected project: \(accountInfo.project.name)")
                        .font(.callout.weight(.medium))
                    HStack(spacing: 12) {
                        if let balance = accountInfo.formattedBalance {
                            TagChip(text: "Balance: \(balance)")
                        }
                        if let hours = accountInfo.totalHoursUsed30d {
                            TagChip(text: String(format: "30d: %.2f hrs", hours), tint: .secondary)
                        }
                        if let reqs = accountInfo.totalRequests30d {
                            TagChip(text: "\(reqs) reqs", tint: .secondary)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
            }

            Link("Open Deepgram Console ↗", destination: URL(string: "https://console.deepgram.com/")!)

            if let keyError {
                Text(keyError).foregroundStyle(.red).font(.callout)
            }

            HStack {
                if !key.isEmpty {
                    Button("Remove key", role: .destructive) { saveKey("") }
                }
                Spacer()
                Button("Cancel") { keySheet = false }.keyboardShortcut(.cancelAction)
                Button(KeyStore.canPersist ? "Save key" : "Use for this session") {
                    saveKey(draft.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 450)
    }

    private func switchPage(to next: Page) {
        if page == .agent && next != .agent { agent.stop() }
        if page == .tts && next != .tts { speechCleanup?() }
        if page == .stt && next != .stt { liveTranscriber.stop() }
        previewPlayer.stop()
        page = next
    }

    private func showKey() {
        draft = ""
        keyError = nil
        keySheet = true
    }

    private func importLegacyKey() {
        do {
            guard let legacyKey = try LegacyKeychain.importKey(), !legacyKey.isEmpty else {
                keyError = "No Deepgram API key was found in Keychain."
                return
            }
            saveKey(legacyKey)
        } catch {
            keyError = error.localizedDescription
        }
    }

    private func saveKey(_ value: String) {
        do {
            if value.isEmpty {
                try KeyStore.local().remove()
            } else if KeyStore.canPersist {
                try KeyStore.local().save(value)
            }
            if key != value {
                agent.stop()
                liveTranscriber.stop()
                accountInfo = nil
            }
            key = value
            keySheet = false
            draft = ""
            if !value.isEmpty {
                Task { await refreshAccount() }
            }
        } catch {
            keyError = error.localizedDescription
        }
    }

    private func refreshCatalogs() async {
        guard !isRefreshingModels else { return }
        isRefreshingModels = true
        defer { isRefreshingModels = false }
        async let fetchedThink = Deepgram.fetchThinkModels()
        async let fetchedSpeech = Deepgram.fetchSpeechModels()
        async let fetchedFlux = Deepgram.fetchFluxVoices()
        var failures = [String]()
        do {
            thinkModels = try await fetchedThink
            if agentConfig.thinkProvider.usesManagedCatalog {
                if !thinkModels.contains(where: { $0.provider == agentConfig.thinkProvider.rawValue }),
                   let first = thinkModels.first {
                    agentConfig.thinkProvider = ThinkProvider(rawValue: first.provider)
                }
                agentConfig.thinkModelID = agentConfig.effectiveModelID(from: thinkModels)
            }
        } catch {
            failures.append("AI models (\(error.localizedDescription))")
        }

        do {
            let speech = try await fetchedSpeech
            speechVoices = speech.voices
            recognitionModels = speech.recognition
            if !agentListenModels.contains(agentConfig.listenModel) {
                agentConfig.listenModel = agentListenModels.first(where: { $0 == .nova3 }) ?? .fluxEn
            }
        } catch {
            failures.append("Speech models (\(error.localizedDescription))")
        }

        do {
            fluxVoices = try await fetchedFlux
        } catch {
            failures.append("Flux voices (\(error.localizedDescription))")
        }
        let availableVoices = voices
        if let first = availableVoices.first {
            if !availableVoices.contains(where: { $0.id == ttsVoiceID }) { ttsVoiceID = first.id }
            if !availableVoices.contains(where: { $0.id == agentConfig.speakVoiceID }) { agentConfig.speakVoiceID = first.id }
        }
        catalogMessage = failures.isEmpty ? nil : "Couldn’t refresh " + failures.joined(separator: ", ") + ". Showing the last available list for each."
    }

    private func refreshAccount() async {
        let requestedKey = key
        guard !requestedKey.isEmpty else {
            accountInfo = nil
            return
        }
        loadingAccount = true
        defer { loadingAccount = false }
        if let info = try? await Deepgram.fetchAccountInfo(key: requestedKey), requestedKey == key {
            accountInfo = info
        }
    }
}

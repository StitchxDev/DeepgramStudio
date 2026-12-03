import SwiftUI
import UniformTypeIdentifiers

struct VoiceAgentView: View {
    @ObservedObject var agent: Agent
    @Binding var config: AgentConfiguration
    let thinkModels: [ThinkModel]
    let voices: [TTSVoice]
    let key: String
    let listenModels: [AgentListenModel]
    @ObservedObject var previewPlayer: VoicePreviewPlayer
    let onRequireKey: () -> Void
    let onError: (String) -> Void

    @State private var showAdvanced = false
    @State private var composerText = ""
    @State private var composerAsAgent = false
    @State private var injectionBehavior: InjectionBehavior = .default

    private var providers: [ThinkProvider] {
        let managed = Set(thinkModels.map { ThinkProvider(rawValue: $0.provider) })
        return managed.union([.aws_bedrock, .custom]).sorted { $0.displayName < $1.displayName }
    }

    private var managedModelsForProvider: [ThinkModel] {
        thinkModels.filter { $0.provider == config.thinkProvider.rawValue }
    }

    private var selectedModel: ThinkModel? {
        let id = config.effectiveModelID(from: thinkModels)
        return managedModelsForProvider.first(where: { $0.id == id })
    }

    private var activeSummary: String {
        let modelName = selectedModel?.name
            ?? (config.customModelID.isEmpty ? config.thinkProvider.displayName : config.customModelID)
        let voiceName = voices.first(where: { $0.id == config.speakVoiceID })?.name.capitalized ?? config.speakVoiceID
        return "\(config.thinkProvider.displayName) • \(modelName)  ·  \(config.listenModel.displayName)  ·  \(voiceName)"
    }

    var body: some View {
        VStack(spacing: 16) {
            sessionCard
            if let message = agent.error {
                Text(message).foregroundStyle(.orange).textSelection(.enabled)
            }
            if let warning = agent.warning {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(warning).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Dismiss") { agent.warning = nil }.buttonStyle(.plain).font(.caption)
                }.padding(12).background(.yellow.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            modelAndVoiceCard
            instructionsCard
            conversationCard
        }
    }

    private var sessionCard: some View {
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                Text("AUDIO SESSION").captionLabel()
                Spacer()
                Text(activeSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Circle()
                    .fill(agent.active ? (agent.muted ? .orange : studioMint) : .gray)
                    .frame(width: 7, height: 7)
                Text(agent.status).font(.callout.monospaced())
            }
            Wave(active: agent.active && !agent.muted, level: agent.audioLevel)
                .frame(height: 66)
                .accessibilityHidden(true)
            HStack(spacing: 12) {
                Button {
                    if agent.active {
                        agent.stop()
                    } else if key.isEmpty {
                        onRequireKey()
                    } else {
                        previewPlayer.stop()
                        agent.start(key: key, config: config, catalog: thinkModels)
                    }
                } label: {
                    Label(
                        agent.active ? "End session" : "Start session",
                        systemImage: agent.active ? "stop.fill" : "mic.fill"
                    )
                }
                .buttonStyle(ActionStyle())

                if agent.active {
                    Button {
                        agent.toggleMute()
                    } label: {
                        Label(
                            agent.muted ? "Unmute mic" : "Mute mic",
                            systemImage: agent.muted ? "mic.slash.fill" : "mic.fill"
                        )
                    }
                    .buttonStyle(SecondaryActionStyle())

                    Button {
                        agent.toggleEchoGuard()
                    } label: {
                        Label(
                            agent.echoGuard ? "Echo Guard: On" : "Echo Guard: Off",
                            systemImage: agent.echoGuard ? "speaker.wave.2.circle.fill" : "headphones"
                        )
                    }
                    .buttonStyle(SecondaryActionStyle())
                    .help("Pause microphone upload while the agent speaks to prevent speaker echo (turn off if using headphones)")
                }
            }
        }
        .panel()
    }

    private var modelAndVoiceCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Model & Audio Stack").font(.headline)
                if agent.active {
                    TagChip(text: "Live updates enabled")
                }
                Spacer()
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text("AI Provider").foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                    Picker("AI Provider", selection: $config.thinkProvider) {
                        ForEach(providers) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: config.thinkProvider) { _, next in
                        if next.usesManagedCatalog {
                            let matching = thinkModels.filter { $0.provider == next.rawValue }
                            let changedModel = matching.first.map { first in
                                if !matching.contains(where: { $0.id == config.thinkModelID }) {
                                    config.thinkModelID = first.id
                                    return true
                                }
                                return false
                            } ?? false
                            if agent.active && !changedModel {
                                agent.updateThink(config: config, catalog: thinkModels)
                            }
                        }
                    }

                    Text("AI Model").foregroundStyle(.secondary).padding(.leading, 12)
                    if config.thinkProvider.usesManagedCatalog {
                        Picker("AI Model", selection: $config.thinkModelID) {
                            ForEach(managedModelsForProvider) { model in
                                Text(model.name).tag(model.id)
                            }
                        }
                        .labelsHidden()
                        .onChange(of: config.thinkModelID) { _, _ in
                            if agent.active {
                                agent.updateThink(config: config, catalog: thinkModels)
                            }
                        }
                    } else {
                        TextField("Model ID (e.g. my-model)", text: $config.customModelID)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                GridRow {
                    Text("Voice (Speak)").foregroundStyle(.secondary)
                    VoicePickerControl(
                        title: "Voice",
                        selection: $config.speakVoiceID,
                        voices: voices,
                        previewPlayer: previewPlayer
                    )
                    .onChange(of: config.speakVoiceID) { _, _ in
                        if agent.active {
                            agent.updateSpeak(config: config)
                        }
                    }

                    Text("Listen (STT)").foregroundStyle(.secondary).padding(.leading, 12)
                    HStack(spacing: 8) {
                        Picker("Listen Model", selection: $config.listenModel) {
                            ForEach(listenModels) { item in
                                Text(item.displayName).tag(item)
                            }
                        }
                        .labelsHidden()
                        .disabled(agent.active)

                        if !config.listenModel.isFlux {
                            Picker("Language", selection: $config.listenLanguage) {
                                ForEach(LanguageOption.common.filter { $0.id != "auto" }) { lang in
                                    Text(lang.id).tag(lang.id)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 92)
                            .disabled(agent.active)
                        }
                    }
                }
            }

            if config.thinkProvider.requiresEndpoint {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Endpoint URL (https://...)", text: $config.customEndpointURL)
                        .textFieldStyle(.roundedBorder)
                    SecureField("Optional Authorization header (e.g. Bearer sk-...)", text: $config.customAuthHeader)
                        .textFieldStyle(.roundedBorder)
                    if agent.active {
                        Button("Apply custom model") {
                            agent.updateThink(config: config, catalog: thinkModels)
                        }
                        .buttonStyle(SecondaryActionStyle())
                    }
                }
                .padding(.top, 4)
            }
        }
        .panel()
    }

    private var instructionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Agent Instructions").font(.headline)
                Spacer()
                Menu("Presets") {
                    ForEach(PromptPreset.all) { preset in
                        Button(preset.title) {
                            config.prompt = preset.prompt
                            if !preset.greeting.isEmpty {
                                config.greeting = preset.greeting
                            }
                        }
                    }
                }
                .fixedSize()
                .disabled(agent.active)

                if agent.active {
                    Button("Apply prompt") {
                        agent.updatePrompt(config.prompt)
                    }
                    .buttonStyle(SecondaryActionStyle())
                }
            }

            TextField("How should the agent respond?", text: $config.prompt, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...5)

            DisclosureGroup("Advanced Agent Options", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 12) {
                    Divider().padding(.vertical, 2)

                    HStack {
                        Text("Greeting").foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                        TextField("Optional spoken opening greeting when connected", text: $config.greeting)
                            .textFieldStyle(.roundedBorder)
                            .disabled(agent.active)
                    }

                    HStack {
                        Toggle("Custom Temperature", isOn: $config.useCustomTemperature)
                            .frame(width: 180, alignment: .leading)
                            .disabled(selectedModel?.restrictsTemperature ?? false)
                        if config.useCustomTemperature && !(selectedModel?.restrictsTemperature ?? false) {
                            Slider(
                                value: $config.temperature,
                                in: config.thinkProvider.temperatureRange,
                                step: 0.05
                            )
                            Text(String(format: "%.2f", config.temperature))
                                .font(.caption.monospaced())
                                .frame(width: 40)
                        } else if selectedModel?.restrictsTemperature == true {
                            Text("Managed automatically for reasoning model")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    if config.toolsRequireReasoningOff(for: config.effectiveModelID(from: thinkModels)) {
                        HStack {
                            Text("Reasoning Effort").foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                            Text("Off while built-in tools are enabled")
                            Spacer()
                        }
                    } else if selectedModel?.supportsReasoningMode == true {
                        HStack {
                            Text("Reasoning Effort").foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                            Picker("Reasoning Effort", selection: $config.reasoningMode) {
                                ForEach(ReasoningMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 320)
                            Spacer()
                        }
                    }

                    HStack {
                        Text("Context Length").foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                        TextField(
                            config.customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "Custom endpoint only"
                                : "max or token count (e.g. 8000)",
                            text: $config.contextLength
                        )
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                        .disabled(config.customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Spacer()
                        Toggle("Voice Speed", isOn: $config.useCustomSpeed)
                        if config.useCustomSpeed {
                            Slider(
                                value: $config.speakSpeed,
                                in: config.speakVoiceID.hasPrefix("flux-") ? 0.5...1.5 : 0.7...1.5,
                                step: 0.05
                            )
                            .frame(width: 120)
                            Text(String(format: "%.2fx", config.speakSpeed))
                                .font(.caption.monospaced())
                                .frame(width: 44)
                        }
                    }

                    if !config.thinkProvider.requiresEndpoint {
                        HStack {
                            Text("BYOK Endpoint").foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                            TextField("Optional custom endpoint URL", text: $config.customEndpointURL)
                                .textFieldStyle(.roundedBorder)
                            SecureField("Optional Auth header", text: $config.customAuthHeader)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 200)
                        }
                    }

                    HStack {
                        Text("Keyterms").foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                        TextField("Comma-separated terms to boost (e.g. Deepgram, Aura)", text: $config.keytermsText)
                            .textFieldStyle(.roundedBorder)
                            .disabled(agent.active)
                    }

                    if config.listenModel.isFlux {
                        HStack {
                            Text("Flux EOT Threshold").foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
                            Slider(value: $config.eotThreshold, in: 0.5...0.95, step: 0.05)
                                .frame(width: 180)
                                .disabled(agent.active)
                            Text(String(format: "%.2f", config.eotThreshold))
                                .font(.caption.monospaced())
                            if config.listenModel == .fluxMulti {
                                Text("Hints").foregroundStyle(.secondary).padding(.leading, 12)
                                TextField("en, es", text: $config.languageHintsText)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 110)
                                    .disabled(agent.active)
                            }
                            Spacer()
                        }
                    } else {
                        Toggle("Smart Format on Agent STT", isOn: $config.listenSmartFormat)
                            .disabled(agent.active)
                    }

                    HStack(spacing: 24) {
                        Toggle("Built-in Tools (Date/Time & Math)", isOn: $config.enableBuiltInTools)
                            .disabled(agent.active)
                        Toggle("Continue Previous Turns", isOn: $config.continueHistory)
                            .disabled(agent.active)
                    }
                }
                .padding(.top, 6)
            }
        }
        .panel()
    }

    private var conversationCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Conversation").font(.headline)
                if !agent.turns.isEmpty {
                    Text("\(agent.turns.count) events")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !agent.turns.isEmpty {
                    Button("Copy") {
                        StudioFiles.copy(agent.exportTranscript(markdown: false))
                    }
                    Button("Export…") {
                        let data = Data(agent.exportTranscript(markdown: true).utf8)
                        StudioFiles.export(data, type: .plainText, name: "AgentConversation.md", onError: onError)
                    }
                    if !agent.active {
                        Button("Clear") { agent.clearHistory() }
                    }
                }
            }

            if agent.turns.isEmpty {
                Text("Your conversation will appear here.").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(agent.turns) { turn in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(turn.speaker.uppercased())
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(turnColor(turn.kind))
                            Text(turn.text)
                                .foregroundStyle(turn.kind == .system || turn.kind == .tool ? .secondary : .primary)
                                .font(turn.kind == .tool ? .callout.monospaced() : .body)
                                .textSelection(.enabled)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }

            if agent.active {
                Divider().padding(.top, 4)
                HStack(spacing: 10) {
                    Picker("Send mode", selection: $composerAsAgent) {
                        Text("User msg").tag(false)
                        Text("Agent speak").tag(true)
                    }
                    .labelsHidden()
                    .frame(width: 112)

                    if composerAsAgent {
                        Picker("Behavior", selection: $injectionBehavior) {
                            ForEach(InjectionBehavior.allCases) { item in
                                Text(item.label).tag(item)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 110)
                    }

                    TextField(
                        composerAsAgent ? "Make the agent say something…" : "Type a message as the user…",
                        text: $composerText
                    )
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(sendComposer)

                    Button("Send") { sendComposer() }
                        .buttonStyle(SecondaryActionStyle())
                        .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .panel()
    }

    private func sendComposer() {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if composerAsAgent {
            agent.injectAgentMessage(text, behavior: injectionBehavior)
        } else {
            agent.injectUserMessage(text)
        }
        composerText = ""
    }

    private func turnColor(_ kind: Turn.Kind) -> Color {
        switch kind {
        case .user: return .cyan
        case .agent: return studioMint
        case .tool: return .orange
        case .system: return .secondary
        }
    }
}

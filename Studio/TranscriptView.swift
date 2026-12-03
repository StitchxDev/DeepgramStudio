import SwiftUI
import UniformTypeIdentifiers

private enum InputMode: String, CaseIterable, Identifiable {
    case file = "Audio File"
    case url = "Remote URL"
    case live = "Live Mic"
    var id: String { rawValue }
}

private enum ResultTab: String, CaseIterable, Identifiable {
    case transcript = "Transcript"
    case insights = "Summary & Insights"
    case json = "Raw JSON"
    var id: String { rawValue }
}

struct TranscriptView: View {
    let key: String
    @ObservedObject var live: LiveTranscriber
    let models: [STTModelOption]
    let onRequireKey: () -> Void
    let onError: (String) -> Void
    let onRegisterCleanup: (@escaping () -> Void) -> Void

    @State private var mode: InputMode = .file
    @State private var file: URL?
    @State private var remoteURLText = ""
    @State private var options = STTOptions()
    @State private var showIntelligence = false
    @State private var isDropTargeted = false

    @State private var busy = false
    @State private var task: Task<Void, Never>?
    @State private var result: TranscriptResult?
    @State private var resultTab: ResultTab = .transcript
    @State private var showSpeakerTurns = true

    private var availableModels: [STTModelOption] {
        models.filter { mode == .live ? $0.streaming : $0.batch }
    }

    var body: some View {
        VStack(spacing: 16) {
            sourceAndOptionsCard
            if let message = live.error, mode == .live {
                Text(message).foregroundStyle(.orange).textSelection(.enabled)
            }
            outputCard
        }
        .onChange(of: availableModels, initial: true) { _, choices in
            if !choices.contains(where: { $0.id == options.model }), let first = choices.first {
                options.model = choices.first(where: { $0.id == "nova-3" })?.id ?? first.id
            }
        }
        .onAppear {
            onRegisterCleanup {
                task?.cancel()
                live.stop()
            }
        }
    }

    private var sourceAndOptionsCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Audio Source").font(.headline)
                Spacer()
                Picker("Input mode", selection: $mode) {
                    ForEach(InputMode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)
                .onChange(of: mode) { _, next in
                    if next != .live {
                        live.stop()
                    } else {
                        if options.language == "auto" { options.language = "multi" }
                    }
                }
            }

            switch mode {
            case .file:
                HStack(spacing: 12) {
                    Image(systemName: "waveform").foregroundStyle(studioMint)
                    Text(file?.lastPathComponent ?? "Choose or drop an audio/video file here")
                        .foregroundStyle(file == nil ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer()
                    Button("Browse…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.audio, .movie]
                        if panel.runModal() == .OK {
                            file = panel.url
                            result = nil
                        }
                    }
                    .disabled(busy)
                }
                .padding(12)
                .background(
                    (isDropTargeted ? studioMint.opacity(0.12) : .black.opacity(0.2)),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            isDropTargeted ? studioMint : .white.opacity(0.08),
                            style: StrokeStyle(lineWidth: 1, dash: isDropTargeted ? [6, 4] : [])
                        )
                )
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleDrop(providers)
                }

            case .url:
                TextField("https://example.com/audio.mp3", text: $remoteURLText)
                    .textFieldStyle(.roundedBorder)
                    .disabled(busy)

            case .live:
                VStack(spacing: 12) {
                    HStack {
                        Text("LIVE STREAM").captionLabel()
                        Spacer()
                        Circle()
                            .fill(live.active ? (live.muted ? .orange : studioMint) : .gray)
                            .frame(width: 7, height: 7)
                        Text(live.status).font(.callout.monospaced())
                    }
                    Wave(active: live.active && !live.muted, level: live.audioLevel)
                        .frame(height: 52)
                        .accessibilityHidden(true)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("Model").foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
                    Picker("Model", selection: $options.model) {
                        ForEach(availableModels) { m in
                            Text(m.label).tag(m.id)
                        }
                    }
                    .labelsHidden()
                    .disabled(busy || live.active)

                    Text("Language").foregroundStyle(.secondary).padding(.leading, 8)
                    Picker("Language", selection: $options.language) {
                        ForEach(LanguageOption.common.filter { mode != .live || $0.id != "auto" }) { lang in
                            Text(lang.label).tag(lang.id)
                        }
                    }
                    .labelsHidden()
                    .disabled(busy || live.active)
                }
            }

            HStack(spacing: 18) {
                Toggle("Smart Format", isOn: $options.smartFormat)
                Toggle("Diarize Speakers", isOn: $options.diarize)
                if mode != .live {
                    Toggle("Utterances", isOn: $options.utterances)
                    Toggle("Paragraphs", isOn: $options.paragraphs)
                }
                Spacer()
            }
            .disabled(busy || live.active)

            DisclosureGroup("Audio Intelligence & Filters", isExpanded: $showIntelligence) {
                VStack(alignment: .leading, spacing: 12) {
                    Divider().padding(.vertical, 2)

                    if mode != .live {
                        HStack(spacing: 18) {
                            Toggle("Summarize", isOn: $options.summarize)
                            Toggle("Topics", isOn: $options.topics)
                            Toggle("Intents", isOn: $options.intents)
                            Toggle("Sentiment", isOn: $options.sentiment)
                            Spacer()
                        }
                    }

                    HStack(spacing: 18) {
                        Toggle("Profanity Filter", isOn: $options.profanityFilter)
                        Toggle("Filler Words", isOn: $options.fillerWords)
                        Spacer()
                    }

                    HStack(spacing: 12) {
                        Text("Redaction").foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
                        ForEach(RedactCategory.allCases) { cat in
                            Toggle(
                                cat.label,
                                isOn: Binding(
                                    get: { options.redactCategories.contains(cat) },
                                    set: { enabled in
                                        if enabled { options.redactCategories.insert(cat) }
                                        else { options.redactCategories.remove(cat) }
                                    }
                                )
                            )
                        }
                        Spacer()
                    }

                    HStack {
                        Text("Keyterms").foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
                        TextField("Comma-separated domain terms (e.g. Deepgram, Nova-3)", text: $options.keytermsText)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                .padding(.top, 4)
                .disabled(busy || live.active)
            }

            HStack(spacing: 12) {
                switch mode {
                case .file:
                    Button(busy ? "Transcribing…" : "Transcribe audio") { transcribeFile() }
                        .buttonStyle(ActionStyle())
                        .disabled(file == nil || busy)
                case .url:
                    Button(busy ? "Transcribing…" : "Transcribe URL") { transcribeURL() }
                        .buttonStyle(ActionStyle())
                        .disabled(remoteURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                case .live:
                    Button {
                        if live.active { live.stop() }
                        else if key.isEmpty { onRequireKey() }
                        else { live.start(key: key, options: options) }
                    } label: {
                        Label(
                            live.active ? "Stop dictation" : "Start live dictation",
                            systemImage: live.active ? "stop.fill" : "mic.fill"
                        )
                    }
                    .buttonStyle(ActionStyle())

                    if live.active {
                        Button {
                            live.toggleMute()
                        } label: {
                            Label(
                                live.muted ? "Unmute" : "Mute",
                                systemImage: live.muted ? "mic.slash.fill" : "mic.fill"
                            )
                        }
                        .buttonStyle(SecondaryActionStyle())

                        Button("Finalize") {
                            live.finalizeNow()
                        }
                        .buttonStyle(SecondaryActionStyle())
                    }
                }
                Spacer()
            }
        }
        .panel()
    }

    @ViewBuilder
    private var outputCard: some View {
        if mode == .live {
            liveOutputCard
        } else {
            batchOutputCard
        }
    }

    private var liveOutputCard: some View {
        let exportable = live.toTranscriptResult()
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Live Transcript").font(.headline)
                Spacer()
                if let exportable {
                    exportMenu(for: exportable, baseName: "LiveTranscript")
                }
            }

            if live.segments.isEmpty && live.interimText.isEmpty {
                Text("Start live dictation to stream speech to Deepgram in real time.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(live.segments) { seg in
                        HStack(alignment: .top, spacing: 10) {
                            Text(liveSegmentLabel(seg))
                                .font(.caption.monospaced())
                                .foregroundStyle(studioMint)
                                .frame(minWidth: 96, alignment: .leading)
                            Text(seg.text)
                                .textSelection(.enabled)
                        }
                    }
                    if !live.interimText.isEmpty {
                        Text(live.interimText)
                            .italic()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .panel()
    }

    private var batchOutputCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Transcript").font(.headline)
                if result != nil {
                    Picker("Result view", selection: $resultTab) {
                        ForEach(ResultTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 310)
                }
                Spacer()
                if let result {
                    exportMenu(for: result, baseName: "Transcript")
                }
            }

            if let result {
                switch resultTab {
                case .transcript:
                    if !result.utterances.isEmpty {
                        HStack {
                            Toggle("Show speaker turns & timestamps", isOn: $showSpeakerTurns)
                            Spacer()
                        }
                    }
                    if showSpeakerTurns && !result.utterances.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(result.utterances) { utt in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(utt.speaker.map { "SPEAKER \($0)" } ?? "SPEAKER")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(studioMint)
                                        Text("\(formatTimestamp(utt.start)) – \(formatTimestamp(utt.end))")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(utt.transcript)
                                        .textSelection(.enabled)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    } else {
                        Text(result.displayTranscript)
                            .textSelection(.enabled)
                    }

                case .insights:
                    insightsView(result)

                case .json:
                    ScrollView([.horizontal, .vertical]) {
                        Text(result.rawJSON)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 340)
                    .padding(10)
                    .background(.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 8))
                }
            } else {
                Text("Your transcript will appear here.")
                    .foregroundStyle(.secondary)
            }
        }
        .panel()
    }

    private func insightsView(_ result: TranscriptResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if result.duration > 0 {
                    TagChip(text: "Duration: \(formatTimestamp(result.duration))")
                }
                if result.confidence > 0 {
                    TagChip(text: String(format: "Confidence: %.0f%%", result.confidence * 100), tint: .secondary)
                }
                if let lang = result.detectedLanguage {
                    TagChip(text: "Language: \(lang)", tint: .cyan)
                }
                if let avg = result.averageSentiment {
                    TagChip(
                        text: "Sentiment: \(avg.sentiment.capitalized) (\(String(format: "%.2f", avg.score)))",
                        tint: sentimentColor(avg.sentiment)
                    )
                }
            }

            if let summary = result.summary, !summary.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("SUMMARY").captionLabel()
                    Text(summary).textSelection(.enabled)
                }
            }

            if !result.topics.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("TOPICS").captionLabel()
                    FlowTags(items: result.topics.prefix(12).map { "\($0.topic) (\(Int($0.confidence * 100))%)" })
                }
            }

            if !result.intents.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("INTENTS").captionLabel()
                    FlowTags(items: result.intents.prefix(12).map { "\($0.intent) (\(Int($0.confidence * 100))%)" })
                }
            }

            if !result.sentimentSegments.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("SENTIMENT SEGMENTS").captionLabel()
                    ForEach(result.sentimentSegments.prefix(12)) { seg in
                        HStack(alignment: .top, spacing: 8) {
                            TagChip(text: seg.sentiment.capitalized, tint: sentimentColor(seg.sentiment))
                            Text(seg.text).font(.callout).textSelection(.enabled)
                        }
                    }
                }
            }

            if result.summary == nil && result.topics.isEmpty && result.intents.isEmpty && result.sentimentSegments.isEmpty {
                Text("Enable Summarize, Topics, Intents, or Sentiment under Audio Intelligence & Filters before transcribing.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func exportMenu(for item: TranscriptResult, baseName: String) -> some View {
        Button("Copy") {
            StudioFiles.copy(item.formattedText(includeSpeakers: showSpeakerTurns))
        }
        Menu("Export…") {
            Button("Plain Text (.txt)") {
                StudioFiles.export(
                    Data(item.formattedText(includeSpeakers: showSpeakerTurns).utf8),
                    type: .plainText,
                    name: "\(baseName).txt",
                    onError: onError
                )
            }
            Button("SRT Subtitles (.srt)") {
                StudioFiles.export(
                    Data(item.srtExport().utf8),
                    type: .plainText,
                    name: "\(baseName).srt",
                    onError: onError
                )
            }
            Button("WebVTT (.vtt)") {
                StudioFiles.export(
                    Data(item.vttExport().utf8),
                    type: .plainText,
                    name: "\(baseName).vtt",
                    onError: onError
                )
            }
            if !item.rawJSON.isEmpty {
                Button("Deepgram JSON (.json)") {
                    StudioFiles.export(
                        Data(item.rawJSON.utf8),
                        type: .json,
                        name: "\(baseName).json",
                        onError: onError
                    )
                }
            }
        }
        .fixedSize()
    }

    private func transcribeFile() {
        guard let file else { return }
        guard !key.isEmpty else { onRequireKey(); return }
        busy = true
        resultTab = .transcript
        let credential = key
        let currentOptions = options
        task = Task {
            defer { busy = false }
            do {
                result = try await Deepgram.transcript(file: file, options: currentOptions, key: credential)
            } catch {
                if !Task.isCancelled { onError(error.localizedDescription) }
            }
        }
    }

    private func transcribeURL() {
        let trimmed = remoteURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true else {
            onError("Enter a valid http:// or https:// audio URL.")
            return
        }
        guard !key.isEmpty else { onRequireKey(); return }
        busy = true
        resultTab = .transcript
        let credential = key
        let currentOptions = options
        task = Task {
            defer { busy = false }
            do {
                result = try await Deepgram.transcriptURL(url, options: currentOptions, key: credential)
            } catch {
                if !Task.isCancelled { onError(error.localizedDescription) }
            }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let direct = item as? URL {
                url = direct
            } else {
                url = nil
            }
            if let url {
                Task { @MainActor in
                    self.file = url
                    self.result = nil
                }
            }
        }
        return true
    }

    private func liveSegmentLabel(_ seg: LiveSegment) -> String {
        let time = formatTimestamp(seg.start)
        if let speaker = seg.speaker {
            return "\(time) · S\(speaker)"
        }
        return time
    }

    private func sentimentColor(_ value: String) -> Color {
        switch value.lowercased() {
        case "positive": return studioMint
        case "negative": return .orange
        default: return .secondary
        }
    }
}

private struct FlowTags: View {
    let items: [String]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { label in
                TagChip(text: label)
            }
        }
    }
}

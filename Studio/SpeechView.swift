import AVFoundation
import SwiftUI

struct SpeechView: View {
    let key: String
    let voices: [TTSVoice]
    @ObservedObject var previewPlayer: VoicePreviewPlayer
    @Binding var selectedVoiceID: String
    let onRequireKey: () -> Void
    let onError: (String) -> Void
    let onRegisterCleanup: (@escaping () -> Void) -> Void

    @AppStorage("tts.speakSpeed") private var speakSpeed = SpeechSpeed.normal
    @State private var script = ""
    @State private var format: TTSFormat = .mp3
    @State private var sampleRate: Int = 24000
    @State private var bitRate: Int = 48000
    @State private var result: SpeechGenerationResult?
    @State private var player: AVAudioPlayer?
    @State private var isPlaying = false
    @State private var currentTime: TimeInterval = 0
    @State private var duration: TimeInterval = 0
    @State private var busy = false
    @State private var progress: SpeechProgress?
    @State private var activeRequestID: UUID?
    @State private var task: Task<Void, Never>?

    private var currentVoice: TTSVoice? {
        voices.first(where: { $0.id == selectedVoiceID })
    }

    private var scalarCount: Int {
        script.unicodeScalars.count
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Script").font(.headline)
                        if let voice = currentVoice, !voice.subtitle.isEmpty {
                            Text(voice.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    VoicePickerControl(
                        title: "Voice",
                        selection: $selectedVoiceID,
                        voices: voices,
                        previewPlayer: previewPlayer
                    )
                }

                HStack(spacing: 12) {
                    Picker("Format", selection: $format) {
                        ForEach(TTSFormat.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .frame(width: 190)

                    if format.supportsSampleRate || scalarCount > 2000 {
                        Picker("Sample Rate", selection: $sampleRate) {
                            Text("8 kHz").tag(8000)
                            Text("16 kHz").tag(16000)
                            Text("24 kHz").tag(24000)
                            Text("48 kHz").tag(48000)
                        }
                        .frame(width: 170)
                    }

                    if format.supportsBitRate && scalarCount <= 2000 {
                        Picker("Bit Rate", selection: $bitRate) {
                            Text("32 kbps").tag(32000)
                            Text("48 kbps").tag(48000)
                        }
                        .frame(width: 165)
                    }
                    Spacer()
                }

                HStack(spacing: 8) {
                    Text("Speaking speed").foregroundStyle(.secondary)
                    SpeechSpeedPicker(voiceID: selectedVoiceID, speed: $speakSpeed)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                TextEditor(text: $script)
                    .font(.body)
                    .frame(minHeight: 160)
                    .accessibilityLabel("Script to read aloud")
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 6))

                HStack {
                    if scalarCount > 2000 {
                        Text("\(scalarCount) characters • Long script mode (auto-chunked WAV)")
                            .font(.caption.monospaced())
                            .foregroundStyle(studioMint)
                    } else {
                        Text("\(scalarCount) / 2,000 characters (single request)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if busy {
                        Button("Cancel") {
                            activeRequestID = nil
                            task?.cancel()
                            busy = false
                            progress = nil
                        }
                        .buttonStyle(SecondaryActionStyle())
                    }
                    Button(busy ? "Generating…" : "Generate speech") { generate() }
                        .buttonStyle(ActionStyle())
                        .disabled(busy || script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if busy {
                    VStack(alignment: .leading, spacing: 6) {
                        if let progress, progress.totalChunks > 1 {
                            ProgressView(
                                value: Double(progress.completedChunks),
                                total: Double(progress.totalChunks)
                            )
                            HStack {
                                Text("Synthesizing \(progress.completedChunks) of \(progress.totalChunks) parts…")
                                Spacer()
                                if progress.receivedBytes > 0 {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(progress.receivedBytes), countStyle: .file))
                                }
                            }
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Synthesizing audio with Deepgram…")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .panel()

            if let result {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Generated audio").font(.headline)
                        Spacer()
                        if result.format.supportsInAppPlayback {
                            Button {
                                togglePlayback()
                            } label: {
                                Label(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill")
                            }
                            Button("Stop") {
                                stopPlayback()
                            }
                        } else {
                            Text("Export to play Ogg Opus")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Save \(result.format.fileExtension.uppercased())…") {
                            StudioFiles.export(
                                result.data,
                                type: result.format.utType,
                                name: "Speech.\(result.format.fileExtension)",
                                onError: onError
                            )
                        }
                        .buttonStyle(SecondaryActionStyle())
                    }

                    if result.format.supportsInAppPlayback && duration > 0 {
                        TimelineView(.periodic(from: .now, by: isPlaying ? 0.1 : 1.0)) { _ in
                            HStack(spacing: 10) {
                                Text(formatTimestamp(player?.currentTime ?? currentTime))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Slider(
                                    value: Binding(
                                        get: { player?.currentTime ?? currentTime },
                                        set: { newValue in
                                            player?.currentTime = newValue
                                            currentTime = newValue
                                        }
                                    ),
                                    in: 0...max(duration, 0.1)
                                )
                                Text(formatTimestamp(duration))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            .onChange(of: player?.isPlaying ?? false) { _, playing in
                                isPlaying = playing
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        TagChip(text: result.format.label)
                        if let chars = result.characterCount {
                            TagChip(text: "\(chars) chars", tint: .secondary)
                        }
                        if result.chunkCount > 1 {
                            TagChip(text: "\(result.chunkCount) chunks", tint: .secondary)
                        }
                        TagChip(text: ByteCountFormatter.string(fromByteCount: Int64(result.data.count), countStyle: .file), tint: .secondary)
                        if let modelName = result.modelName {
                            TagChip(text: modelName, tint: .secondary)
                        }
                    }
                }
                .panel()
            }
        }
        .onAppear {
            onRegisterCleanup {
                task?.cancel()
                stopPlayback()
            }
        }
        .onDisappear {
            stopPlayback()
        }
    }

    private func generate() {
        guard !key.isEmpty else { onRequireKey(); return }
        previewPlayer.stop()
        task?.cancel()
        let requestID = UUID()
        activeRequestID = requestID
        busy = true
        progress = nil
        let input = script
        let voice = selectedVoiceID
        let chosenFormat = format
        let chosenRate = sampleRate
        let chosenBitRate = bitRate
        let chosenSpeed = speakSpeed
        let credential = key

        task = Task {
            defer {
                if activeRequestID == requestID {
                    activeRequestID = nil
                    busy = false
                    progress = nil
                }
            }
            do {
                let isLongScript = input.unicodeScalars.count > 2000
                let output = try await Deepgram.speech(
                    input,
                    voice: voice,
                    format: chosenFormat,
                    sampleRate: (chosenFormat.supportsSampleRate || isLongScript) ? chosenRate : nil,
                    bitRate: chosenFormat.supportsBitRate ? chosenBitRate : nil,
                    speed: chosenSpeed,
                    key: credential
                ) { update in
                    Task { @MainActor in
                        if activeRequestID == requestID {
                            progress = update
                        }
                    }
                }
                try Task.checkCancellation()
                guard activeRequestID == requestID else { return }
                stopPlayback()
                if output.format.supportsInAppPlayback {
                    let next = try AVAudioPlayer(data: output.data)
                    next.prepareToPlay()
                    player = next
                    duration = next.duration
                    currentTime = 0
                } else {
                    player = nil
                    duration = 0
                    currentTime = 0
                }
                result = output
            } catch {
                if !Task.isCancelled { onError(error.localizedDescription) }
            }
        }
    }

    private func togglePlayback() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            currentTime = player.currentTime
        } else {
            if player.currentTime >= player.duration - 0.05 {
                player.currentTime = 0
            }
            player.play()
            isPlaying = true
        }
    }

    private func stopPlayback() {
        player?.stop()
        player?.currentTime = 0
        isPlaying = false
        currentTime = 0
    }
}

import AppKit
import SwiftUI
import UniformTypeIdentifiers

let studioMint = Color(red: 0.51, green: 0.97, blue: 0.75)
let studioSurface = Color(red: 0.085, green: 0.105, blue: 0.105)
let studioCanvas = Color(red: 0.052, green: 0.065, blue: 0.065)

struct Wave: View {
    let active: Bool
    var level: Float = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: !active)) { timeline in
            Canvas { context, size in
                let phase = active ? timeline.date.timeIntervalSinceReferenceDate * 3.2 : 0
                let count = max(1, Int(size.width / 5))
                let boost = active ? max(0.18, Double(level)) : 0
                for n in 0..<count {
                    let x = Double(n) / Double(count)
                    let envelope = pow(sin(x * .pi), 2)
                    let motion = abs(sin(x * 20 + phase) * cos(x * 7 - phase))
                    let height = 2 + envelope * (6 + motion * (16 + boost * 42))
                    let rect = CGRect(
                        x: Double(n) * 5,
                        y: (size.height - height) / 2,
                        width: 2.5,
                        height: min(size.height - 2, height)
                    )
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 1.25),
                        with: .color(studioMint.opacity(0.28 + envelope * (0.45 + boost * 0.27)))
                    )
                }
            }
        }
    }
}

struct VoicePickerControl: View {
    let title: String
    @Binding var selection: String
    let voices: [TTSVoice]
    @ObservedObject var previewPlayer: VoicePreviewPlayer

    private var selectedVoice: TTSVoice? {
        voices.first(where: { $0.id == selection })
    }

    private var voiceGroups: [SearchablePicker.Group] {
        let preferredOrder = [
            "Aura-2 • English",
            "Aura-2 • Spanish",
            "Aura-2 • French",
            "Aura-2 • German",
            "Aura-2 • Dutch",
            "Aura-2 • Italian",
            "Aura-2 • Japanese",
            "Aura-2 • Other",
            "Aura-1 (Legacy)"
        ]
        let grouped = Dictionary(grouping: voices, by: \.categoryLabel)
        let newCategories = grouped.keys.filter { !preferredOrder.contains($0) }.sorted()
        return (newCategories + preferredOrder).compactMap { category in
            guard let items = grouped[category] else { return nil }
            let options = items.sorted { $0.displayName < $1.displayName }.map { voice in
                let languageNames = voice.languages.compactMap { Locale.current.localizedString(forLanguageCode: $0) }
                return SearchablePicker.Option(
                    id: voice.id,
                    title: voice.displayName,
                    keywords: [category, voice.architecture, voice.accent] + voice.languages + languageNames + voice.tags
                )
            }
            return SearchablePicker.Group(title: category, options: options)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            SearchablePicker(title, selection: $selection, groups: voiceGroups)
                .frame(minWidth: 165, maxWidth: 230, alignment: .leading)

            if let voice = selectedVoice, voice.sampleURL != nil {
                Button {
                    previewPlayer.togglePreview(for: voice)
                } label: {
                    Image(systemName: previewPlayer.playingVoiceID == voice.id ? "stop.circle.fill" : "play.circle")
                        .foregroundStyle(studioMint)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .help("Preview \(voice.displayName)")
            }
        }
    }
}

struct SpeechSpeedPicker: View {
    let voiceID: String
    @Binding var speed: Int

    var body: some View {
        if let range = SpeechSpeed.range(for: voiceID) {
            Picker("Speaking speed", selection: Binding(
                get: { SpeechSpeed.clamped(speed, for: voiceID) },
                set: { speed = $0 }
            )) {
                ForEach(Array(stride(from: range.lowerBound, through: range.upperBound, by: SpeechSpeed.step)), id: \.self) { value in
                    Text(value == SpeechSpeed.normal ? "\(SpeechSpeed.label(value)) (Normal)" : SpeechSpeed.label(value))
                        .tag(value)
                }
            }
            .labelsHidden()
            .fixedSize()
        } else {
            Text("Uses the voice’s default speed")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

struct TagChip: View {
    let text: String
    var tint: Color = studioMint

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(tint.opacity(0.14), in: Capsule())
            .foregroundStyle(tint)
    }
}

extension View {
    func panel() -> some View {
        padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(studioSurface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.08)))
    }

    func captionLabel() -> some View {
        font(.system(size: 10, weight: .semibold, design: .monospaced))
            .tracking(1.4)
            .foregroundStyle(.secondary)
    }
}

struct ActionStyle: ButtonStyle {
    @Environment(\.isEnabled) var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .padding(.vertical, 9)
            .padding(.horizontal, 16)
            .foregroundStyle(.black)
            .background(studioMint, in: RoundedRectangle(cornerRadius: 7))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

struct SecondaryActionStyle: ButtonStyle {
    @Environment(\.isEnabled) var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .padding(.vertical, 7)
            .padding(.horizontal, 12)
            .foregroundStyle(.primary)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.12)))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

enum StudioFiles {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func export(
        _ data: Data,
        type: UTType,
        name: String,
        onError: (String) -> Void
    ) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                onError(error.localizedDescription)
            }
        }
    }
}

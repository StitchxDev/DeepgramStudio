import AVFoundation
import Foundation

enum AudioIO {
    static let pcm16kFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 16000,
        channels: 1,
        interleaved: false
    )!

    static func makePCM16kConverter(from sourceFormat: AVAudioFormat) -> AVAudioConverter? {
        guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0,
              let converter = AVAudioConverter(from: sourceFormat, to: pcm16kFormat) else {
            return nil
        }
        if sourceFormat.channelCount > 2 {
            converter.channelMap = [0]
        }
        return converter
    }

    static func convertToPCM16k(
        buffer: AVAudioPCMBuffer,
        from sourceFormat: AVAudioFormat,
        using converter: AVAudioConverter
    ) -> (data: Data, rms: Float)? {
        let ratio = pcm16kFormat.sampleRate / max(1, sourceFormat.sampleRate)
        let frameCapacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16
        guard let converted = AVAudioPCMBuffer(pcmFormat: pcm16kFormat, frameCapacity: frameCapacity) else {
            return nil
        }
        var offered = false
        var error: NSError?
        _ = converter.convert(to: converted, error: &error) { _, status in
            if offered {
                status.pointee = .noDataNow
                return nil
            }
            offered = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, converted.frameLength > 0, let samples = converted.int16ChannelData?[0] else {
            return nil
        }
        let frameCount = Int(converted.frameLength)
        let data = Data(bytes: samples, count: frameCount * 2)
        let rms = normalizedRMS(int16Samples: samples, count: frameCount)
        return (data, rms)
    }

    static func normalizedRMS(int16Samples: UnsafePointer<Int16>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var sumSquares: Double = 0
        for i in 0..<count {
            let norm = Double(int16Samples[i]) / 32768.0
            sumSquares += norm * norm
        }
        let rms = sqrt(sumSquares / Double(count))
        return Float(min(1.0, rms * 4.5))
    }

    static func normalizedRMS(floatSamples: UnsafePointer<Float>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var sumSquares: Double = 0
        for i in 0..<count {
            let v = Double(floatSamples[i])
            sumSquares += v * v
        }
        let rms = sqrt(sumSquares / Double(count))
        return Float(min(1.0, rms * 4.0))
    }
}

final class PCMChunker: @unchecked Sendable {
    private let targetBytes: Int
    private var buffer = Data()

    init(targetBytes: Int = 2560) {
        self.targetBytes = targetBytes
        self.buffer.reserveCapacity(targetBytes * 2)
    }

    func append(_ data: Data) -> Data? {
        buffer.append(data)
        guard buffer.count >= targetBytes else { return nil }
        let out = buffer
        buffer.removeAll(keepingCapacity: true)
        return out
    }

    func reset() {
        buffer.removeAll(keepingCapacity: true)
    }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set(_ value: Bool) {
        lock.lock()
        flag = value
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        let v = flag
        lock.unlock()
        return v
    }
}

final class LockedTimestamp: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date.distantPast

    func touch() {
        lock.lock()
        date = Date()
        lock.unlock()
    }

    func reset() {
        lock.lock()
        date = Date.distantPast
        lock.unlock()
    }

    func elapsed() -> TimeInterval {
        lock.lock()
        let d = date
        lock.unlock()
        return Date().timeIntervalSince(d)
    }
}

@MainActor
final class VoicePreviewPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var playingVoiceID: String?
    private var player: AVAudioPlayer?
    private var task: Task<Void, Never>?

    func togglePreview(for voice: TTSVoice) {
        if playingVoiceID == voice.id {
            stop()
            return
        }
        guard let url = voice.sampleURL else { return }
        stop()
        playingVoiceID = voice.id
        task = Task {
            do {
                let (data, response) = try await Deepgram.session.data(from: url)
                try Deepgram.validate(data, response)
                try Task.checkCancellation()
                let next = try AVAudioPlayer(data: data)
                next.delegate = self
                player = next
                next.play()
            } catch {
                if !Task.isCancelled { playingVoiceID = nil }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
        playingVoiceID = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.playingVoiceID = nil
            self.player = nil
        }
    }
}

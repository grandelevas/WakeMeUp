import AVFoundation
import Foundation

enum SpokenTimeAudio {
    static let renderTimeoutSeconds: TimeInterval = 4
    static let supportedFormatIDs: Set<Int> = [0x6C70636D, 0x696D6134, 0x756C6177]

    /// Whole ringtone, then the spoken time once. A ringtone that would pass 30 seconds is shortened, with a short fade, before the phrase. False keeps the plain tone.
    static func render(
        phrase: String,
        languageCode: String,
        toneURL: URL?,
        destination: URL
    ) async -> Bool {
        if isPlayable(destination) {
            return true
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.removeItem(at: destination)
        }
        guard let speech = await speechBuffer(phrase: phrase, languageCode: languageCode) else { return false }
        let format = outputFormat
        guard let spoken = convert(speech, to: format), spoken.frameLength > 0 else { return false }
        guard let tone = tone(url: toneURL, format: format, speechFrames: Int(spoken.frameLength)) else { return false }
        guard let mixed = concatenate(tone, spoken, format: format) else { return false }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            let file = try AVAudioFile(forWriting: destination, settings: fileSettings, commonFormat: .pcmFormatInt16, interleaved: true)
            guard let ready = convert(mixed, to: file.processingFormat) else { return false }
            try file.write(from: ready)
            return isPlayable(destination)
        } catch {
            return false
        }
    }

    static func isPlayable(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return false }
        let formatID = (file.fileFormat.settings[AVFormatIDKey] as? NSNumber)?.intValue
            ?? (file.fileFormat.settings[AVFormatIDKey] as? Int)
            ?? 0
        let rate = file.processingFormat.sampleRate
        let duration = rate > 0 ? Double(file.length) / rate : 0
        return AlarmSoundCheck.isUsable(
            filename: name,
            exists: true,
            byteCount: bytes,
            duration: duration,
            readable: true,
            supportedEncoding: supportedFormatIDs.contains(formatID)
        )
    }

    static func duration(_ url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    static func removeStale(in directory: URL, keeping: Set<String>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in SpokenTimePlan.staleNames(existing: names, keeping: keeping) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static var outputFormat: AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 22_050, channels: 1, interleaved: true)!
    }

    private static var fileSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 22_050,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
    }

    private static func speechBuffer(phrase: String, languageCode: String) async -> AVAudioPCMBuffer? {
        let box = SpeechBox()
        return await withCheckedContinuation { (continuation: CheckedContinuation<AVAudioPCMBuffer?, Never>) in
            box.start(continuation)
            Task { @MainActor in
                let utterance = AVSpeechUtterance(string: phrase)
                utterance.voice = AVSpeechSynthesisVoice(language: SpokenTimePlan.voiceLanguage(languageCode: languageCode))
                utterance.rate = AVSpeechUtteranceDefaultSpeechRate
                box.synthesizer.write(utterance) { buffer in
                    guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                        box.finish()
                        return
                    }
                    box.append(pcm)
                }
            }
            Task.detached {
                try? await Task.sleep(for: .seconds(renderTimeoutSeconds))
                box.finish()
            }
        }
    }

    /// The ringtone, shortened only when the phrase would otherwise push the file past 30 seconds.
    private static func tone(url: URL?, format: AVAudioFormat, speechFrames: Int) -> AVAudioPCMBuffer? {
        guard let url, let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let sourceRate = file.processingFormat.sampleRate
        let outputRate = format.sampleRate
        guard sourceRate > 0, outputRate > 0, speechFrames > 0 else { return nil }
        let fullOutputFrames = Int((Double(file.length) / sourceRate * outputRate).rounded())
        guard let plan = SpokenTimeMix.plan(toneFrames: fullOutputFrames, speechFrames: speechFrames, sampleRate: outputRate) else {
            return nil
        }
        let sourceNeeded = Int((Double(plan.toneFrames) * sourceRate / outputRate).rounded(.up))
        let frames = AVAudioFrameCount(min(Int(file.length), max(sourceNeeded, 1)))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return nil }
        do {
            try file.read(into: buffer, frameCount: frames)
        } catch {
            return nil
        }
        guard buffer.frameLength > 0, let converted = convert(buffer, to: format) else { return nil }
        if Int(converted.frameLength) > plan.toneFrames {
            converted.frameLength = AVAudioFrameCount(plan.toneFrames)
        }
        if plan.trimmed, let channels = converted.int16ChannelData {
            SpokenTimeMix.fadeOut(samples: channels[0], count: Int(converted.frameLength), fadeFrames: plan.fadeFrames)
        }
        return converted
    }

    private static func concatenate(_ first: AVAudioPCMBuffer, _ second: AVAudioPCMBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let total = first.frameLength + second.frameLength
        guard total > 0, let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total) else { return nil }
        output.frameLength = total
        copy(first, into: output, at: 0, limit: total)
        copy(second, into: output, at: first.frameLength, limit: second.frameLength)
        return output
    }

    private static func copy(_ source: AVAudioPCMBuffer, into destination: AVAudioPCMBuffer, at start: AVAudioFrameCount, limit: AVAudioFrameCount) {
        guard limit > 0, let src = source.int16ChannelData, let dst = destination.int16ChannelData else { return }
        let count = Int(min(source.frameLength, limit))
        dst[0].advanced(by: Int(start)).update(from: src[0], count: count)
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(max(1, (ratio * Double(buffer.frameLength)).rounded(.up)))
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, statusOut in
            if consumed {
                statusOut.pointee = .endOfStream
                return nil
            }
            consumed = true
            statusOut.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil else { return nil }
        return output
    }
}

private final class SpeechBox: @unchecked Sendable {
    let synthesizer = AVSpeechSynthesizer()
    private let lock = NSLock()
    private var pieces: [AVAudioPCMBuffer] = []
    private var continuation: CheckedContinuation<AVAudioPCMBuffer?, Never>?
    private var finished = false

    func start(_ continuation: CheckedContinuation<AVAudioPCMBuffer?, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        if !finished { pieces.append(buffer) }
        lock.unlock()
    }

    func finish() {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let pieces = pieces
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: Self.joined(pieces))
    }

    private static func joined(_ pieces: [AVAudioPCMBuffer]) -> AVAudioPCMBuffer? {
        guard let first = pieces.first, first.frameLength > 0 else { return nil }
        guard first.floatChannelData != nil else { return first }
        let total = pieces.reduce(0) { $0 + Int($1.frameLength) }
        guard let output = AVAudioPCMBuffer(pcmFormat: first.format, frameCapacity: AVAudioFrameCount(max(total, 1))),
              let destination = output.floatChannelData else {
            return first
        }
        var cursor = 0
        for piece in pieces {
            guard piece.format == first.format, let channels = piece.floatChannelData else { continue }
            let count = Int(piece.frameLength)
            destination[0].advanced(by: cursor).update(from: channels[0], count: count)
            cursor += count
        }
        guard cursor > 0 else { return first }
        output.frameLength = AVAudioFrameCount(cursor)
        return output
    }
}

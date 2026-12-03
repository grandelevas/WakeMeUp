import AVFoundation
import Foundation
import os

private let speechLog = Logger(subsystem: "com.grandelevas.wakemeup", category: "SpokenTime")

enum SpokenTimeAudio {
    static let renderTimeoutSeconds: TimeInterval = 4
    static let supportedFormatIDs: Set<Int> = [0x6C70636D, 0x696D6134, 0x756C6177]

    struct RenderReport: Equatable {
        var ready: Bool
        var speechSamples: Int
        var fileSeconds: TimeInterval?
        var toneSeconds: TimeInterval?
    }

    /// Whole ringtone, then the spoken time once. A ringtone that would pass 30 seconds is shortened, with a short fade, before the phrase.
    static func render(
        phrase: String,
        languageCode: String,
        toneURL: URL?,
        destination: URL
    ) async -> RenderReport {
        let toneSeconds = toneURL.flatMap { duration($0) }
        if reusable(destination: destination, toneURL: toneURL) {
            speechLog.info("reusing \(destination.lastPathComponent, privacy: .public) in Library/Sounds")
            return RenderReport(ready: true, speechSamples: -1, fileSeconds: duration(destination), toneSeconds: toneSeconds)
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.removeItem(at: destination)
        }
        guard let speech = await speechBuffer(phrase: phrase, languageCode: languageCode) else {
            speechLog.error("speech synthesis returned no audio for \(phrase, privacy: .public)")
            return RenderReport(ready: false, speechSamples: 0, fileSeconds: nil, toneSeconds: toneSeconds)
        }
        let format = outputFormat
        guard let spoken = convert(speech, to: format), let samples = int16Samples(spoken), !samples.isEmpty else {
            speechLog.error("speech buffer was empty for \(phrase, privacy: .public)")
            return RenderReport(ready: false, speechSamples: 0, fileSeconds: nil, toneSeconds: toneSeconds)
        }
        let wrote = writeMix(toneURL: toneURL, speechSamples: samples, destination: destination)
        speechLog.info("wrote \(destination.lastPathComponent, privacy: .public) ok \(wrote ? "yes" : "no", privacy: .public) samples \(samples.count, privacy: .public)")
        return RenderReport(
            ready: wrote,
            speechSamples: samples.count,
            fileSeconds: wrote ? duration(destination) : nil,
            toneSeconds: toneSeconds
        )
    }

    /// Ringtone plus speech samples, written as 16-bit mono CAF. Used by the alarm save path and by tests.
    static func writeMix(toneURL: URL?, speechSamples: [Int16], destination: URL) -> Bool {
        let format = outputFormat
        guard !speechSamples.isEmpty,
              let speech = buffer(samples: speechSamples, format: format),
              let toneBuffer = tone(url: toneURL, format: format, speechFrames: speechSamples.count) else {
            speechLog.error("could not mix \(destination.lastPathComponent, privacy: .public)")
            return false
        }
        let toneFrames = Int(toneBuffer.frameLength)
        guard let mixed = concatenate(toneBuffer, speech, format: format) else { return false }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            let file = try AVAudioFile(forWriting: destination, settings: outputFormat.settings, commonFormat: .pcmFormatInt16, interleaved: true)
            guard let ready = convert(mixed, to: file.processingFormat) else { return false }
            try file.write(from: ready)
            logWrittenFile(destination)
            let speechPeak = peak(in: destination, afterFrame: toneFrames)
            let playable = isPlayable(destination) && speechPeak > 0
            if !playable {
                speechLog.error("mixed file \(destination.lastPathComponent, privacy: .public) failed the speech check, peak \(speechPeak, privacy: .public)")
            }
            return playable
        } catch {
            speechLog.error("writing \(destination.lastPathComponent, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Loudest sample after the ringtone. Zero means the phrase was not written.
    static func peak(in url: URL, afterFrame: Int) -> Int {
        guard let file = try? AVAudioFile(forReading: url) else { return 0 }
        let start = AVAudioFramePosition(afterFrame)
        guard file.length > start else { return 0 }
        let count = AVAudioFrameCount(file.length - start)
        file.framePosition = start
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { return 0 }
        try? file.read(into: buffer, frameCount: count)
        return peak(of: buffer)
    }

    /// A file already in Library/Sounds is reused only when it is longer than the ringtone and its tail is speech.
    private static func reusable(destination: URL, toneURL: URL?) -> Bool {
        guard isPlayable(destination),
              let mixed = duration(destination),
              let toneURL,
              let toneSeconds = duration(toneURL) else { return false }
        let added = mixed - min(toneSeconds, SpokenFileFormat.maximumSeconds - 0.3)
        return mixed <= SpokenFileFormat.maximumSeconds + 0.05
            && added >= 0.25
            && peak(in: destination, afterFrame: 0) > 0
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
        AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: SpokenFileFormat.sampleRate,
            channels: AVAudioChannelCount(SpokenFileFormat.channels),
            interleaved: true
        )!
    }

    /// #73 did not set a protection class. The log records whatever the container applied.
    private static func logWrittenFile(_ url: URL) {
        let protection = (try? url.resourceValues(forKeys: [.fileProtectionKey]))?.fileProtection?.rawValue ?? "container-default"
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        speechLog.info("wrote \(url.lastPathComponent, privacy: .public) \(self.duration(url) ?? -1, privacy: .public)s \(bytes, privacy: .public) bytes protection \(protection, privacy: .public) rate \(SpokenFileFormat.sampleRate, privacy: .public)")
    }

    private static func speechBuffer(phrase: String, languageCode: String) async -> AVAudioPCMBuffer? {
        let voice = SpokenTimePlan.voiceLanguage(languageCode: languageCode)
        if let spoken = await capture(phrase: phrase, voiceIdentifier: voice) {
            return spoken
        }
        speechLog.error("no audio from \(voice, privacy: .public); trying the default voice")
        return await capture(phrase: phrase, voiceIdentifier: nil)
    }

    private static func capture(phrase: String, voiceIdentifier: String?) async -> AVAudioPCMBuffer? {
        let box = SpeechBox()
        return await withCheckedContinuation { (continuation: CheckedContinuation<AVAudioPCMBuffer?, Never>) in
            box.start(continuation)
            Task { @MainActor in
                let utterance = AVSpeechUtterance(string: phrase)
                if let voiceIdentifier {
                    utterance.voice = AVSpeechSynthesisVoice(language: voiceIdentifier)
                }
                utterance.rate = AVSpeechUtteranceDefaultSpeechRate
                box.synthesizer.write(utterance) { buffer in
                    let frames = (buffer as? AVAudioPCMBuffer).map { Int($0.frameLength) } ?? 0
                    if SpeechBufferGate.shouldFinish(frameCount: frames, heardAudio: box.heardAudio) {
                        box.finish()
                        return
                    }
                    guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else { return }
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

    private static func buffer(samples: [Int16], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = output.int16ChannelData else { return nil }
        for (index, sample) in samples.enumerated() {
            channel[0][index] = sample
        }
        output.frameLength = AVAudioFrameCount(samples.count)
        return output
    }

    private static func int16Samples(_ buffer: AVAudioPCMBuffer) -> [Int16]? {
        guard let channel = buffer.int16ChannelData, buffer.frameLength > 0 else { return nil }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(buffer.frameLength)))
    }

    private static func peak(of buffer: AVAudioPCMBuffer) -> Int {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        if let channel = buffer.int16ChannelData {
            var peak = 0
            for index in 0..<count {
                let value = Int(channel[0][index])
                let magnitude = value == Int(Int16.min) ? Int(Int16.max) : abs(value)
                peak = max(peak, magnitude)
            }
            return peak
        }
        if let channel = buffer.floatChannelData {
            var peak: Float = 0
            for index in 0..<count {
                peak = max(peak, abs(channel[0][index]))
            }
            return Int(min(Float(Int16.max), peak * Float(Int16.max)))
        }
        return 0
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
    private var receivedAudio = false

    var heardAudio: Bool {
        lock.lock()
        defer { lock.unlock() }
        return receivedAudio
    }
    private var continuation: CheckedContinuation<AVAudioPCMBuffer?, Never>?
    private var finished = false

    func start(_ continuation: CheckedContinuation<AVAudioPCMBuffer?, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        if !finished {
            pieces.append(buffer)
            receivedAudio = true
        }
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

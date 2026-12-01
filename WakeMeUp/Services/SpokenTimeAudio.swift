import AVFoundation
import Foundation

enum SpokenTimeChain {
    struct Prepared {
        var filenames: [UUID: String]
        var companions: [UUID: [Alarm]]
        var keepFiles: Set<String>
    }

    static func prepare(alarms: [Alarm], customSounds: [CustomSound], enabled: Bool) async -> Prepared {
        guard enabled, !LaunchConfiguration.seedDemo else {
            return Prepared(filenames: [:], companions: [:], keepFiles: [])
        }
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        let directory = try? SoundFiles.librarySoundsDirectory()
        var reserved = Set(alarms.map(\.id))
        var filenames: [UUID: String] = [:]
        var companions: [UUID: [Alarm]] = [:]
        var keep = Set<String>()
        for alarm in alarms where alarm.isEnabled {
            var copies: [Alarm] = []
            for slot in SpokenTimePlan.slots(for: alarm, calendar: .current) {
                if let fixed = slot.fixed, !slot.isPrimary, fixed < Date().addingTimeInterval(-60) { continue }
                let name = SpokenTimePlan.filename(parent: alarm.id, hour: slot.hour, minute: slot.minute)
                let phrase = SpokenTimePlan.phrase(hour: slot.hour, minute: slot.minute, languageCode: language)
                let tone = SoundFiles.previewURL(for: alarm.soundID, customSounds: customSounds)
                let wrote = if let directory {
                    await SpokenTimeAudio.render(
                        phrase: phrase,
                        languageCode: language,
                        toneURL: tone,
                        destination: directory.appendingPathComponent(name)
                    )
                } else {
                    false
                }
                let id = slot.isPrimary
                    ? alarm.id
                    : SpokenTimePlan.companionID(parent: alarm.id, offsetMinutes: slot.offsetMinutes, reserved: reserved)
                if wrote, let id {
                    filenames[id] = name
                    keep.insert(name)
                }
                if let id, !slot.isPrimary {
                    reserved.insert(id)
                    copies.append(shifted(alarm, slot: slot, id: id))
                }
            }
            if !copies.isEmpty {
                companions[alarm.id] = copies
            }
        }
        return Prepared(filenames: filenames, companions: companions, keepFiles: keep)
    }

    private static func shifted(_ alarm: Alarm, slot: SpokenTimePlan.Slot, id: UUID) -> Alarm {
        var copy = alarm
        copy.id = id
        if let fixed = slot.fixed {
            copy.schedule = .oneShot(fireAt: fixed)
            copy.firesOnceAt = fixed
        } else {
            copy.schedule = .wallClock(hour: slot.hour, minute: slot.minute, repeatDays: slot.weekdays)
            copy.firesOnceAt = nil
        }
        return copy
    }
}

enum SpokenTimeAudio {
    /// A stuck synthesizer must not hold up scheduling. Four seconds is enough for a short clock phrase.
    static let renderTimeoutSeconds: TimeInterval = 4
    /// 'lpcm', 'ima4', and 'ulaw'. AlarmKit plays these and rejects other encodings.
    static let supportedFormatIDs: Set<Int> = [0x6C70636D, 0x696D6134, 0x756C6177]

    /// Writes a short CAF: a slice of the alarm tone, then the spoken time. False means keep the plain tone.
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
        let tone = toneSlice(url: toneURL, format: format)
        guard let mixed = concatenate(tone, spoken, format: format, maximumFrames: AVAudioFrameCount(format.sampleRate * Double(SpokenTimePlan.maximumSeconds))) else {
            return false
        }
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

    /// AlarmKit accepts caf, aiff, and wav: linear PCM, IMA4, or µ-law, at most 30 seconds.
    static func isPlayable(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else {
            return AlarmSoundCheck.isUsable(
                filename: name,
                exists: FileManager.default.fileExists(atPath: url.path),
                byteCount: bytes,
                duration: nil,
                readable: false,
                supportedEncoding: false
            )
        }
        let formatID = (file.fileFormat.settings[AVFormatIDKey] as? NSNumber)?.intValue
            ?? (file.fileFormat.settings[AVFormatIDKey] as? Int)
            ?? 0
        let supported = SpokenTimeAudio.supportedFormatIDs.contains(formatID)
        let rate = file.processingFormat.sampleRate
        let duration = rate > 0 ? Double(file.length) / rate : 0
        return AlarmSoundCheck.isUsable(
            filename: name,
            exists: true,
            byteCount: bytes,
            duration: duration,
            readable: true,
            supportedEncoding: supported
        )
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

    private static func toneSlice(url: URL?, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let url, let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let frames = min(AVAudioFrameCount(file.length), AVAudioFrameCount(file.processingFormat.sampleRate * 2))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return nil }
        try? file.read(into: buffer, frameCount: frames)
        return convert(buffer, to: format)
    }

    private static func concatenate(
        _ first: AVAudioPCMBuffer?,
        _ second: AVAudioPCMBuffer,
        format: AVAudioFormat,
        maximumFrames: AVAudioFrameCount
    ) -> AVAudioPCMBuffer? {
        let firstLength = first?.frameLength ?? 0
        let total = min(maximumFrames, firstLength + second.frameLength)
        guard total > 0, let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total) else { return nil }
        output.frameLength = total
        copy(first, into: output, at: 0, limit: total)
        if firstLength < total {
            copy(second, into: output, at: firstLength, limit: total - firstLength)
        }
        return output
    }

    private static func copy(_ source: AVAudioPCMBuffer?, into destination: AVAudioPCMBuffer, at start: AVAudioFrameCount, limit: AVAudioFrameCount) {
        guard let source, limit > 0, let src = source.int16ChannelData, let dst = destination.int16ChannelData else { return }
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
        if !finished {
            pieces.append(buffer)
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
        guard let sourceChannels = first.floatChannelData else { return first }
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
        _ = sourceChannels
        guard cursor > 0 else { return first }
        output.frameLength = AVAudioFrameCount(cursor)
        return output
    }
}

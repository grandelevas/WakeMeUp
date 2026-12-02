import AVFoundation
import Foundation
import os

private let ringFileLog = Logger(subsystem: "com.grandelevas.wakemeup", category: "RingFile")

/// AlarmKit does not have an alert-duration setting. On iOS 26.1 and later a named sound
/// is played again from the start (`shouldRepeat`) until the person taps Stop or the system
/// cap is reached. Device logs report that cap as 900 seconds. A short tone therefore rings
/// the whole time the phone is locked and this process is gone.
///
/// The file handed to AlarmKit is one pass of the tone for 60 seconds and then silence for
/// the rest of that cap. The loop point is the end of the file, so the tone does not start
/// over before the system ends the alert.
enum RingBoundSound {
    static let audibleSeconds = 60
    /// Observed AlarmKit `maximumDuration`. Not a value this app can set.
    static let systemCapSeconds = 900
    static let sampleRate: Double = 16_000
    static let bytesPerFrame = 2

    static var silenceSeconds: Int { systemCapSeconds - audibleSeconds }

    static func filename(for alarmKitName: String) -> String {
        let base = (alarmKitName as NSString).deletingPathExtension
        return "bounded-\(base).caf"
    }

    static func toneFrames(sampleRate: Double = sampleRate) -> Int {
        audibleSeconds * Int(sampleRate)
    }

    static func silenceFrames(sampleRate: Double = sampleRate) -> Int {
        silenceSeconds * Int(sampleRate)
    }

    static func audioByteCount(sampleRate: Double = sampleRate) -> Int {
        (toneFrames(sampleRate: sampleRate) + silenceFrames(sampleRate: sampleRate)) * bytesPerFrame
    }
}

/// Writes a little-endian 16-bit mono CAF. Chunk headers are big-endian, as the CAF spec requires.
enum CAFLinearPCM {
    static let headerBytes = 68

    static func write(tone: [Int16], toneFrames: Int, silenceFrames: Int, sampleRate: Double, to url: URL) throws {
        guard sampleRate > 0, toneFrames >= 0, silenceFrames >= 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard toneFrames == 0 || !tone.isEmpty else {
            throw CocoaError(.fileWriteUnknown)
        }
        let audioBytes = (toneFrames + silenceFrames) * 2
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var header = Data()
        header.append(contentsOf: [0x63, 0x61, 0x66, 0x66]) // caff
        header.append(bigEndian: UInt16(1))
        header.append(bigEndian: UInt16(0))
        header.append(contentsOf: [0x64, 0x65, 0x73, 0x63]) // desc
        header.append(bigEndian: Int64(32))
        header.append(bigEndian: sampleRate)
        header.append(contentsOf: [0x6C, 0x70, 0x63, 0x6D]) // lpcm
        header.append(bigEndian: UInt32(2)) // little-endian integer
        header.append(bigEndian: UInt32(2)) // bytes per packet
        header.append(bigEndian: UInt32(1)) // frames per packet
        header.append(bigEndian: UInt32(1)) // channels
        header.append(bigEndian: UInt32(16))
        header.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // data
        header.append(bigEndian: Int64(4 + audioBytes))
        header.append(bigEndian: UInt32(0)) // edit count
        try handle.write(contentsOf: header)
        let page = 16_000
        var written = 0
        if toneFrames > 0 {
            var pageSamples = [Int16](repeating: 0, count: page)
            while written < toneFrames {
                let count = min(page, toneFrames - written)
                for index in 0..<count {
                    pageSamples[index] = tone[(written + index) % tone.count]
                }
                try handle.write(contentsOf: samplesData(pageSamples, count: count))
                written += count
            }
        }
        var remaining = silenceFrames
        let zeros = Data(count: page * 2)
        while remaining > 0 {
            let count = min(page, remaining)
            try handle.write(contentsOf: zeros.prefix(count * 2))
            remaining -= count
        }
    }

    private static func samplesData(_ samples: [Int16], count: Int) -> Data {
        var data = Data(capacity: count * 2)
        for index in 0..<count {
            var sample = samples[index].littleEndian
            withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
        }
        return data
    }
}

private extension Data {
    mutating func append(bigEndian value: UInt16) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }

    mutating func append(bigEndian value: UInt32) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }

    mutating func append(bigEndian value: Int64) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }

    mutating func append(bigEndian value: Double) {
        var bits = value.bitPattern.bigEndian
        Swift.withUnsafeBytes(of: &bits) { append(contentsOf: $0) }
    }
}

enum RingBoundLibrary {
    private struct Stamp: Codable, Equatable {
        var sourceBytes: Int
        var sourceModified: TimeInterval
    }

    /// One cached file per alarm sound. Later syncs reuse it.
    static func filenames(for alarms: [Alarm], customSounds: [CustomSound]) async -> [String: String] {
        guard !LaunchConfiguration.seedDemo else { return [:] }
        var built: [String: String] = [:]
        for soundID in Set(alarms.map(\.soundID)) {
            let alarmKitName = SoundFiles.alarmKitName(for: soundID, customSounds: customSounds)
            guard let source = sourceURL(alarmKitName: alarmKitName) else { continue }
            let destinationName = RingBoundSound.filename(for: alarmKitName)
            if await makeFile(source: source, destinationName: destinationName) {
                built[soundID] = destinationName
            }
        }
        return built
    }

    static func sourceURL(alarmKitName: String) -> URL? {
        if let directory = try? SoundFiles.librarySoundsDirectory() {
            let local = directory.appendingPathComponent(alarmKitName)
            if FileManager.default.fileExists(atPath: local.path), !alarmKitName.hasPrefix("bounded-") {
                return local
            }
        }
        let base = (alarmKitName as NSString).deletingPathExtension
        let ext = (alarmKitName as NSString).pathExtension
        if let bundled = Bundle.main.url(forResource: base, withExtension: ext) {
            return bundled
        }
        return Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "Sounds")
    }

    private static func makeFile(source: URL, destinationName: String) async -> Bool {
        guard let directory = try? SoundFiles.librarySoundsDirectory() else { return false }
        let destination = directory.appendingPathComponent(destinationName)
        let stampURL = directory.appendingPathComponent(destinationName + ".stamp")
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        let sourceBytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let stamp = Stamp(sourceBytes: sourceBytes, sourceModified: modified)
        if FileManager.default.fileExists(atPath: destination.path),
           let saved = try? JSONDecoder().decode(Stamp.self, from: Data(contentsOf: stampURL)),
           saved == stamp,
           ((try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.intValue ?? 0) == CAFLinearPCM.headerBytes + RingBoundSound.audioByteCount() {
            return true
        }
        do {
            let tone = try await Task.detached(priority: .userInitiated) {
                try decodeMono(source)
            }.value
            guard !tone.isEmpty else { return false }
            try await Task.detached(priority: .userInitiated) {
                try CAFLinearPCM.write(
                    tone: tone,
                    toneFrames: RingBoundSound.toneFrames(),
                    silenceFrames: RingBoundSound.silenceFrames(),
                    sampleRate: RingBoundSound.sampleRate,
                    to: destination
                )
            }.value
            if let data = try? JSONEncoder().encode(stamp) {
                try? data.write(to: stampURL, options: .atomic)
            }
            return true
        } catch {
            ringFileLog.error("bounded ring file failed \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private static func decodeMono(_ url: URL) throws -> [Int16] {
        let file = try AVAudioFile(forReading: url)
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: RingBoundSound.sampleRate, channels: 1, interleaved: true) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let ratio = target.sampleRate / file.processingFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(file.length) * ratio) + 16
        guard let buffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: max(capacity, 1)),
              let converter = AVAudioConverter(from: file.processingFormat, to: target) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var supplied = false
        var failed: NSError?
        converter.convert(to: buffer, error: &failed) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
                status.pointee = .endOfStream
                return nil
            }
            do {
                try file.read(into: input)
                status.pointee = .haveData
                return input
            } catch {
                status.pointee = .endOfStream
                return nil
            }
        }
        if let failed { throw failed }
        guard let channel = buffer.int16ChannelData?.pointee else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}

/// The time button pauses the alarm. That is not a stop and it is not a snooze.
enum AskTimePause {
    private static let key = "wakito.askTime.paused"

    static func mark(_ parent: UUID, defaults: UserDefaults = .standard) {
        var ids = Set(defaults.stringArray(forKey: key) ?? [])
        ids.insert(parent.uuidString)
        defaults.set(Array(ids), forKey: key)
    }

    static func contains(_ parent: UUID, defaults: UserDefaults = .standard) -> Bool {
        Set(defaults.stringArray(forKey: key) ?? []).contains(parent.uuidString)
    }

    static func clear(_ parent: UUID, defaults: UserDefaults = .standard) {
        var ids = Set(defaults.stringArray(forKey: key) ?? [])
        ids.remove(parent.uuidString)
        defaults.set(Array(ids), forKey: key)
    }

    static func identifiers(defaults: UserDefaults = .standard) -> Set<UUID> {
        Set((defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:)))
    }
}

import AVFoundation
import Foundation
import os

private let quietFileLog = Logger(subsystem: "com.grandelevas.wakemeup", category: "QuietRing")

/// Builds a small IMA4 CAF: one minute of the alarm tone, then silence.
/// The 15-minute 29 MB PCM file from build 70 is not used. AlarmKit accepted that name and did not ring.
enum QuietRingBuilder {
    private struct Stamp: Codable, Equatable {
        var sourceBytes: Int
        var sourceModified: TimeInterval
        var version: Int
    }

    static func prepare(alarmKitName: String) async -> QuietFileReport? {
        guard let source = RingBoundLibrary.sourceURL(alarmKitName: alarmKitName) else { return nil }
        guard let directory = try? SoundFiles.librarySoundsDirectory() else { return nil }
        let name = filename(for: alarmKitName)
        let destination = directory.appendingPathComponent(name)
        let stampURL = directory.appendingPathComponent(name + ".stamp")
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        let stamp = Stamp(
            sourceBytes: (attributes?[.size] as? NSNumber)?.intValue ?? 0,
            sourceModified: (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
            version: 1
        )
        if let saved = try? JSONDecoder().decode(Stamp.self, from: Data(contentsOf: stampURL)),
           saved == stamp,
           let report = inspect(url: destination, name: name),
           report.isAcceptable {
            return report
        }
        do {
            let samples = try await Task.detached(priority: .utility) {
                try decode(source, sampleRate: 8_000)
            }.value
            guard !samples.isEmpty else { return nil }
            let report = try await Task.detached(priority: .utility) {
                try write(
                    samples: samples,
                    sampleRate: 8_000,
                    toneFrames: Int(QuietRingPlan.toneSeconds * 8_000),
                    totalFrames: Int(QuietRingPlan.maximumFileSeconds * 8_000),
                    to: destination,
                    name: name
                )
            }.value
            if report.isAcceptable, let data = try? JSONEncoder().encode(stamp) {
                try? data.write(to: stampURL, options: .atomic)
            }
            return report
        } catch {
            quietFileLog.error("quiet file failed \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func filename(for alarmKitName: String) -> String {
        let base = (alarmKitName as NSString).deletingPathExtension
        return "quiet-\(base).caf"
    }

    static func write(
        samples: [Float],
        sampleRate: Double,
        toneFrames: Int,
        totalFrames: Int,
        to url: URL,
        name: String
    ) throws -> QuietFileReport {
        guard sampleRate > 0, toneFrames > 0, totalFrames >= toneFrames, !samples.isEmpty else {
            throw CocoaError(.fileWriteUnknown)
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatAppleIMA4,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1
        ]
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = Int(sampleRate)
        var written = 0
        while written < totalFrames {
            let count = min(chunk, totalFrames - written)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                throw CocoaError(.fileWriteUnknown)
            }
            buffer.frameLength = AVAudioFrameCount(count)
            guard let channel = buffer.floatChannelData?.pointee else { throw CocoaError(.fileWriteUnknown) }
            for index in 0..<count {
                if written + index < toneFrames {
                    channel[index] = samples[(written + index) % samples.count]
                } else {
                    channel[index] = 0
                }
            }
            try file.write(from: buffer)
            written += count
        }
        return inspect(url: url, name: name) ?? QuietFileReport(name: name, byteCount: 0, duration: 0, readable: false, format: "")
    }

    static func inspect(url: URL, name: String) -> QuietFileReport? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard let file = try? AVAudioFile(forReading: url) else {
            return QuietFileReport(name: name, byteCount: bytes, duration: 0, readable: false, format: "")
        }
        let rate = file.fileFormat.sampleRate
        let duration = rate > 0 ? Double(file.length) / rate : 0
        let formatID = (file.fileFormat.settings[AVFormatIDKey] as? NSNumber)?.uint32Value ?? 0
        let format = formatID == kAudioFormatAppleIMA4 ? "ima4" : "other"
        return QuietFileReport(name: name, byteCount: bytes, duration: duration, readable: file.length > 0, format: format)
    }

    private static func decode(_ url: URL, sampleRate: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: target) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let capacity = AVAudioFrameCount(Double(file.length) * target.sampleRate / file.processingFormat.sampleRate) + 32
        guard let buffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: max(capacity, 1)) else {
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
        guard let channel = buffer.floatChannelData?.pointee else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}

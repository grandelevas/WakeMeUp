import AVFoundation
import Foundation

struct ScheduledAlarmInfo: Equatable, Identifiable {
    var id: UUID
    var state: String
}

enum AlarmScheduleMemory {
    private static let key = "wakito.schedule.sounds"

    static func remember(_ id: UUID, sound: String, defaults: UserDefaults = .standard) {
        var map = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        map[id.uuidString] = sound
        defaults.set(map, forKey: key)
    }

    static func sound(for id: UUID, defaults: UserDefaults = .standard) -> String? {
        let map = defaults.dictionary(forKey: key) as? [String: String]
        return map?[id.uuidString]
    }

    static func all(defaults: UserDefaults = .standard) -> [UUID: String] {
        let map = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        return Dictionary(uniqueKeysWithValues: map.compactMap { key, value in
            UUID(uuidString: key).map { ($0, value) }
        })
    }
}

enum AlarmScheduleLog {
    private static let key = "wakito.schedule.log"
    private static let limit = 80

    static func append(_ line: String, defaults: UserDefaults = .standard, now: Date = .now) {
        var lines = defaults.stringArray(forKey: key) ?? []
        let stamp = ISO8601DateFormatter().string(from: now)
        lines.append("\(stamp) \(line)")
        if lines.count > limit {
            lines.removeFirst(lines.count - limit)
        }
        defaults.set(lines, forKey: key)
    }

    static func lines(defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }
}

struct AlarmSoundFacts: Equatable {
    var filename: String
    var exists: Bool
    var bytes: Int
    var duration: TimeInterval?
    var summary: String
}

enum AlarmSoundFactsReader {
    static func read(filename: String) -> AlarmSoundFacts {
        let empty = AlarmSoundFacts(filename: filename, exists: false, bytes: 0, duration: nil, summary: "missing")
        guard let directory = try? SoundFiles.librarySoundsDirectory() else { return empty }
        let url = directory.appendingPathComponent(filename)
        let inLibrary = FileManager.default.fileExists(atPath: url.path)
        let bundled = SoundFiles.bundledURL(id: (filename as NSString).deletingPathExtension)
        let urlToRead = inLibrary ? url : bundled
        guard let urlToRead, FileManager.default.fileExists(atPath: urlToRead.path) else { return empty }
        let bytes = (try? urlToRead.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard let file = try? AVAudioFile(forReading: urlToRead) else {
            return AlarmSoundFacts(filename: filename, exists: true, bytes: bytes, duration: nil, summary: "unreadable \(bytes) bytes")
        }
        let rate = file.processingFormat.sampleRate
        let channels = Int(file.processingFormat.channelCount)
        let duration = rate > 0 ? Double(file.length) / rate : 0
        let bits = (file.fileFormat.settings[AVLinearPCMBitDepthKey] as? NSNumber)?.intValue
            ?? (file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int)
            ?? 0
        let formatID = (file.fileFormat.settings[AVFormatIDKey] as? NSNumber)?.intValue ?? 0
        let codec = formatID == Int(kAudioFormatLinearPCM) ? "lpcm" : String(format: "0x%08x", formatID)
        let where_ = inLibrary ? "Library/Sounds" : "bundle"
        let summary = "\(where_) \(bytes) bytes \(String(format: "%.2f", duration))s \(codec) \(Int(rate)) Hz \(channels) ch \(bits)-bit"
        return AlarmSoundFacts(filename: filename, exists: true, bytes: bytes, duration: duration, summary: summary)
    }
}

enum AlarmDiagnosticsText {
    static func make(
        alarms: [Alarm],
        kit: [ScheduledAlarmInfo],
        soundName: (Alarm) -> String,
        log: [String]
    ) -> String {
        var lines: [String] = []
        let kitByID = Dictionary(uniqueKeysWithValues: kit.map { ($0.id, $0) })
        if alarms.isEmpty && kit.isEmpty {
            lines.append("Brak alarmów.")
        }
        for alarm in alarms {
            let sound = soundName(alarm)
            let facts = AlarmSoundFactsReader.read(filename: sound)
            let state = kitByID[alarm.id]?.state ?? "not in AlarmKit"
            lines.append("Alarm \(alarm.label.isEmpty ? "Alarm" : alarm.label)")
            lines.append("id \(alarm.id.uuidString)")
            lines.append("AlarmKit \(state)")
            lines.append("sound \(sound)")
            lines.append(facts.exists ? facts.summary : "file missing \(sound)")
            if let video = alarm.videoFileID {
                let url = VideoFiles.url(id: video)
                let bytes = url.map { VideoFileCheck.byteCount(at: $0) } ?? 0
                lines.append("video \(video) \(url == nil ? "missing" : "present") \(bytes) bytes \(url?.path ?? "")")
            } else {
                lines.append("video none")
            }
            lines.append("")
        }
        let known = Set(alarms.map(\.id))
        let remembered = AlarmScheduleMemory.all()
        for item in kit where !known.contains(item.id) {
            let sound = remembered[item.id] ?? "unknown"
            lines.append("AlarmKit only \(item.id.uuidString)")
            lines.append("state \(item.state)")
            lines.append("sound \(sound)")
            lines.append("")
        }
        lines.append("Log")
        if log.isEmpty {
            lines.append("(empty)")
        } else {
            lines.append(contentsOf: log)
        }
        return lines.joined(separator: "\n")
    }
}

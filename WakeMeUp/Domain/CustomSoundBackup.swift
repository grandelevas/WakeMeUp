import Foundation

/// How a launch is allowed to treat `library.json`.
/// A failed read is not an empty library: writing that empty library is what dropped every custom ringtone.
enum LibraryFileLoad {
    /// `protectedDataAvailable` is false before the first unlock after a reboot.
    /// The file can exist and still be unreadable, and `fileExists` can also lie, so that state is never "missing".
    static func read(protectedDataAvailable: Bool, fileExists: Bool, bytes: Data?) -> Read {
        if !protectedDataAvailable { return .unreadable }
        if !fileExists { return .missing }
        guard let bytes else { return .unreadable }
        return .bytes(bytes)
    }

    enum Read: Equatable {
        case missing
        case unreadable
        case bytes(Data)
    }
}

/// The default sound stays selected while a backup may still bring its ringtone back.
enum DefaultSoundRestore {
    static func resolved(stored: String, customIDs: Set<String>, backupKnown: Bool) -> String {
        let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        if !backupKnown, !SoundCatalog.isBundled(trimmed), !customIDs.contains(trimmed) {
            return trimmed.isEmpty ? SoundCatalog.defaultID : trimmed
        }
        return DefaultAlarmSound.resolved(stored, availableCustomIDs: customIDs)
    }
}

enum CustomSoundLibrary {
    struct Merge: Equatable {
        var sounds: [CustomSound]
        var deletedIDs: [String]
    }

    /// `remoteSounds == nil` (and the same for deletions) means the backup was written before ringtones were stored.
    /// Those backups must not add or remove anything. A backup also never removes a ringtone that is still on this phone.
    static func merge(
        localSounds: [CustomSound],
        localDeleted: [String],
        remoteSounds: [CustomSound]?,
        remoteDeleted: [String]?
    ) -> Merge {
        guard remoteSounds != nil || remoteDeleted != nil else {
            return Merge(sounds: localSounds, deletedIDs: unique(localDeleted))
        }
        var sounds = localSounds
        let localIDs = Set(localSounds.map { $0.id.lowercased() })
        var tombstones = Set(localDeleted.map { $0.lowercased() })
        for id in remoteDeleted ?? [] where !localIDs.contains(id.lowercased()) {
            tombstones.insert(id.lowercased())
        }
        for sound in remoteSounds ?? [] {
            let key = sound.id.lowercased()
            if localIDs.contains(key) || tombstones.contains(key) { continue }
            sounds.append(sound)
            tombstones.remove(key)
        }
        let live = Set(sounds.map { $0.id.lowercased() })
        let deleted = unique(localDeleted + (remoteDeleted ?? [])).filter { !live.contains($0.lowercased()) }
        return Merge(sounds: sounds, deletedIDs: deleted)
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        for id in ids {
            let key = id.lowercased()
            guard seen.insert(key).inserted else { continue }
            ordered.append(id)
        }
        return ordered
    }
}

/// Imported alarm tones are `{UUID}.caf` in Library/Sounds. AlarmKit also keeps
/// `bounded-{UUID}.caf`, which is that tone for 60 seconds and then silence.
/// Voice messages, spoken-time mixes, and bundled catalog sounds are not ringtones.
/// A tone the person deleted stays deleted.
enum OrphanRingtoneRecovery {
    struct Plan: Equatable {
        var actions: [Action]
        /// One line per file, in filename order. This is what Diagnostyka prints.
        var notes: [Note]
    }

    struct Note: Equatable {
        var filename: String
        var reason: String
    }

    enum Action: Equatable {
        /// The file itself is the ringtone.
        case add(CustomSound)
        /// The original `{id}.caf` is gone. Rebuild it from the audible head of the bounded copy.
        case rebuild(sound: CustomSound, boundedFilename: String)
    }

    static func plan(
        filenames: [String],
        existing: [CustomSound],
        deletedIDs: [String],
        recoveredName: String
    ) -> Plan {
        let present = Set(filenames)
        var used = Set(existing.map(\.filename))
        for sound in existing {
            used.insert(VoiceFiles.ringingFilename(stored: sound.filename))
        }
        let knownIDs = Set(existing.map { $0.id.lowercased() })
        let deleted = Set(deletedIDs.map { $0.lowercased() })
        let bundledNames = Set(SoundCatalog.bundled.map { "\($0.id).\($0.fileExtension)" })
        let neutral = recoveredName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = neutral.isEmpty ? "Ringtone" : neutral
        var actions: [Action] = []
        var notes: [Note] = []
        for filename in filenames.sorted() {
            let stem = (filename as NSString).deletingPathExtension
            let ext = (filename as NSString).pathExtension.lowercased()
            func note(_ reason: String) {
                notes.append(Note(filename: filename, reason: reason))
            }
            if stem.hasPrefix("voice-") {
                note("voice recording")
                continue
            }
            if stem.hasPrefix(SpokenTimePlan.filePrefix) {
                note("spoken-time file")
                continue
            }
            if ext != "caf" {
                note("not a ringtone file")
                continue
            }
            if bundledNames.contains(filename) || SoundCatalog.isBundled(stem) {
                note("bundled sound")
                continue
            }
            if stem.hasPrefix("bounded-") {
                let inner = String(stem.dropFirst("bounded-".count))
                if inner.isEmpty || SoundCatalog.isBundled(inner) {
                    note("bounded copy of a bundled sound")
                    continue
                }
                guard UUID(uuidString: inner) != nil else {
                    note("bounded file is not an imported ringtone")
                    continue
                }
                if deleted.contains(inner.lowercased()) {
                    note("deleted")
                    continue
                }
                let original = "\(inner).caf"
                if present.contains(original) || knownIDs.contains(inner.lowercased()) {
                    note("bounded copy; original ringtone is already on this phone")
                    continue
                }
                actions.append(.rebuild(
                    sound: CustomSound(id: inner, displayName: fallback, filename: original),
                    boundedFilename: filename
                ))
                note("bounded copy; original ringtone file is missing")
                continue
            }
            if deleted.contains(stem.lowercased()) {
                note("deleted")
                continue
            }
            if used.contains(filename) || knownIDs.contains(stem.lowercased()) {
                note("already in the ringtone list")
                continue
            }
            guard !stem.isEmpty else {
                note("not a ringtone file")
                continue
            }
            let display = UUID(uuidString: stem) == nil ? stem : fallback
            actions.append(.add(CustomSound(id: stem, displayName: display, filename: filename)))
            note("imported ringtone, not in the list")
        }
        return Plan(actions: actions, notes: notes)
    }
}

/// The bounded ring file is the imported tone looped for 60 seconds, then silence until AlarmKit's cap.
/// Rebuilding keeps only that audible head and does not change the bounded file.
enum BoundedToneExtract {
    static func extractAudibleHead(from source: URL, to destination: URL) throws -> Bool {
        if VoiceFileCheck.byteCount(at: destination) > 0 { return false }
        let data = try Data(contentsOf: source)
        let header = CAFLinearPCM.headerBytes
        guard data.count > header + 1 else { return false }
        let audibleBytes = RingBoundSound.toneFrames() * RingBoundSound.bytesPerFrame
        let available = data.count - header
        let take = min(available, audibleBytes)
        let count = take / 2
        guard count > 0 else { return false }
        var samples = [Int16]()
        samples.reserveCapacity(count)
        var offset = header
        for _ in 0..<count {
            let lo = UInt16(data[offset])
            let hi = UInt16(data[offset + 1]) << 8
            samples.append(Int16(bitPattern: lo | hi))
            offset += 2
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try CAFLinearPCM.write(
            tone: samples,
            toneFrames: samples.count,
            silenceFrames: 0,
            sampleRate: RingBoundSound.sampleRate,
            to: destination
        )
        return VoiceFileCheck.byteCount(at: destination) > 0
    }
}

enum SoundLibraryReport {
    static func text(
        files: [(name: String, bytes: Int)],
        notes: [OrphanRingtoneRecovery.Note],
        sounds: [CustomSound],
        deletedIDs: [String],
        defaultSoundID: String,
        recoveryActions: [String]
    ) -> String {
        var reasonByName: [String: String] = [:]
        for note in notes {
            reasonByName[note.filename] = note.reason
        }
        var lines: [String] = ["Ringtone library"]
        lines.append("default sound: \(defaultSoundID)")
        lines.append("custom sounds: \(sounds.count)")
        if sounds.isEmpty {
            lines.append("(none)")
        } else {
            for sound in sounds {
                lines.append("- id \(sound.id) | \(sound.displayName) | \(sound.filename)")
            }
        }
        lines.append("deleted sound ids: \(deletedIDs.isEmpty ? "(none)" : deletedIDs.joined(separator: ", "))")
        lines.append("Library/Sounds: \(files.count) files")
        if files.isEmpty {
            lines.append("(none)")
        } else {
            for file in files {
                let reason = reasonByName[file.name] ?? "unclassified"
                lines.append("- \(file.name) \(file.bytes) bytes — \(reason)")
            }
        }
        lines.append("Recovery")
        if recoveryActions.isEmpty {
            lines.append("(recovery has not run)")
        } else {
            lines.append(contentsOf: recoveryActions)
        }
        return lines.joined(separator: "\n")
    }
}

struct PersonalSoundAsset: Equatable {
    var soundID: String
    var filename: String
    var recordName: String
}

/// Ringtone bytes travel as the existing `WMVoice` `Audio` asset in the private zone.
/// The record name is not a sound id, so it cannot collide with a ringtone sent along with an alarm.
enum PersonalSoundBackup {
    static func recordName(soundID: String) -> String {
        "personal-tone-\(soundID)"
    }

    static func assets(for sound: CustomSound) -> [PersonalSoundAsset] {
        var items = [
            PersonalSoundAsset(soundID: sound.id, filename: sound.filename, recordName: recordName(soundID: sound.id))
        ]
        let ringing = VoiceFiles.ringingFilename(stored: sound.filename)
        if ringing != sound.filename {
            items.append(PersonalSoundAsset(
                soundID: sound.id,
                filename: ringing,
                recordName: recordName(soundID: sound.id) + "-ring"
            ))
        }
        return items
    }

    static func needsUpload(recordName: String, bytes: Int, remembered: [String: Int]) -> Bool {
        bytes > 0 && remembered[recordName] != bytes
    }
}

enum PersonalSoundUploadMemory {
    static let key = "wakito.personalSoundBytes"

    static func load(from defaults: UserDefaults) -> [String: Int] {
        guard let raw = defaults.dictionary(forKey: key) else { return [:] }
        var map: [String: Int] = [:]
        for (name, value) in raw {
            if let number = value as? NSNumber {
                map[name] = number.intValue
            }
        }
        return map
    }

    static func save(_ map: [String: Int], to defaults: UserDefaults) {
        defaults.set(map, forKey: key)
    }
}

enum PersonalSoundFiles {
    static func filenames(in directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    /// Copies a backup file into place only when this phone does not already have one.
    /// Other files in the folder are left where they are.
    static func install(filename: String, from source: URL, in directory: URL) throws {
        let name = (filename as NSString).lastPathComponent
        guard name == filename, !name.isEmpty, name != ".", name != ".." else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path), VoiceFileCheck.byteCount(at: destination) > 0 {
            return
        }
        if source.standardizedFileURL.path == destination.standardizedFileURL.path { return }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }
}

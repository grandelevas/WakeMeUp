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

/// Imported alarm tones are `{UUID}.caf` in Library/Sounds.
/// Voice messages (`voice-…`), spoken-time files (`spoken-…`), AlarmKit's long `bounded-…` files,
/// and bundled catalog names are left alone. A tone the person deleted stays deleted.
enum OrphanRingtoneRecovery {
    static func sounds(
        filenames: [String],
        existing: [CustomSound],
        deletedIDs: [String],
        recoveredName: String
    ) -> [CustomSound] {
        var used = Set(existing.map(\.filename))
        for sound in existing {
            used.insert(VoiceFiles.ringingFilename(stored: sound.filename))
        }
        let bundled = Set(SoundCatalog.bundled.map { "\($0.id).\($0.fileExtension)" })
        let deleted = Set(deletedIDs.map { $0.lowercased() })
        let knownIDs = Set(existing.map { $0.id.lowercased() })
        let name = recoveredName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = name.isEmpty ? "Ringtone" : name
        var found: [CustomSound] = []
        for filename in filenames.sorted() {
            guard !used.contains(filename), !bundled.contains(filename) else { continue }
            guard filename.lowercased().hasSuffix(".caf") else { continue }
            let stem = (filename as NSString).deletingPathExtension
            guard !stem.hasPrefix("voice-"), !stem.hasPrefix(SpokenTimePlan.filePrefix), !stem.hasPrefix("bounded-") else { continue }
            guard UUID(uuidString: stem) != nil else { continue }
            guard !deleted.contains(stem.lowercased()), !knownIDs.contains(stem.lowercased()) else { continue }
            found.append(CustomSound(id: stem, displayName: displayName, filename: filename))
        }
        return found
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

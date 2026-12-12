import Foundation

struct BundledSound: Identifiable, Equatable {
    var id: String
    var localizationKey: String
    /// AlarmKit and notification sounds need this extension in the file name.
    var fileExtension: String = "wav"
}

enum SoundCatalog {
    static let defaultID = "classic"
    static let bundled: [BundledSound] = [
        BundledSound(id: "classic", localizationKey: "sound.classic"),
        BundledSound(id: "chime", localizationKey: "sound.chime"),
        BundledSound(id: "rise", localizationKey: "sound.rise"),
        BundledSound(id: "pulse", localizationKey: "sound.pulse"),
        BundledSound(id: "bell", localizationKey: "sound.bell"),
        BundledSound(id: "dawn", localizationKey: "sound.dawn", fileExtension: "caf"),
        BundledSound(id: "beep", localizationKey: "sound.beep", fileExtension: "caf"),
        BundledSound(id: "bells", localizationKey: "sound.bells", fileExtension: "caf"),
        BundledSound(id: "digital", localizationKey: "sound.digital", fileExtension: "caf"),
        BundledSound(id: "morning", localizationKey: "sound.morning", fileExtension: "caf"),
        BundledSound(id: "birds", localizationKey: "sound.birds", fileExtension: "caf"),
        BundledSound(id: "marimba", localizationKey: "sound.marimba", fileExtension: "caf"),
        BundledSound(id: "sleepy", localizationKey: "sound.sleepy", fileExtension: "caf"),
    ]

    static func fileExtension(for id: String) -> String {
        bundled.first { $0.id == id }?.fileExtension ?? "wav"
    }

    static func isBundled(_ id: String) -> Bool {
        bundled.contains { $0.id == id }
    }
}

/// The sound a newly created alarm starts with. Stored on this iPhone only.
enum DefaultAlarmSound {
    static let key = "wakito.defaultAlarmSound"

    static func soundID(in defaults: UserDefaults) -> String {
        let stored = defaults.string(forKey: key) ?? ""
        return stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SoundCatalog.defaultID : stored
    }

    static func setSoundID(_ id: String, in defaults: UserDefaults) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(trimmed.isEmpty ? SoundCatalog.defaultID : trimmed, forKey: key)
    }

    /// The sound a new alarm should use right now. Reads storage again so a choice made in Settings is not a value cached at launch.
    static func forNewAlarm(in defaults: UserDefaults, availableCustomIDs: Set<String>) -> String {
        resolved(soundID(in: defaults), availableCustomIDs: availableCustomIDs)
    }

    /// Bundled sounds and custom sounds still on this phone are kept. Anything else falls back to the built-in sound.
    /// An imported ringtone's id is the file's UUID. The same ringtone is kept when that id differs only by letter case or a leading `custom-`.
    static func resolved(_ id: String, availableCustomIDs: Set<String>) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if let bundled = bundledID(trimmed) { return bundled }
        if let match = libraryID(trimmed, availableCustomIDs: availableCustomIDs) { return match }
        return SoundCatalog.defaultID
    }

    /// The id this phone actually has for a custom ringtone. Nil for a bundled sound or one that is not on the phone.
    static func libraryID(_ id: String, availableCustomIDs: Set<String>) -> String? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, bundledID(trimmed) == nil else { return nil }
        if availableCustomIDs.contains(trimmed) { return trimmed }
        let wanted = identity(trimmed)
        let matches = availableCustomIDs.filter { identity($0) == wanted }
        guard !matches.isEmpty else { return nil }
        return matches.min { lhs, rhs in
            let leftExact = lhs.caseInsensitiveCompare(trimmed) == .orderedSame
            let rightExact = rhs.caseInsensitiveCompare(trimmed) == .orderedSame
            if leftExact != rightExact { return leftExact }
            return lhs < rhs
        }
    }

    /// Writes a canonical id. A missing ringtone is left stored so a later backup can still bring it back.
    static func persists(_ resolved: String, replacing stored: String) -> Bool {
        guard resolved != stored else { return false }
        if resolved != SoundCatalog.defaultID { return true }
        return bundledID(stored) != nil
    }

    static func bundledID(_ id: String) -> String? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return SoundCatalog.bundled.first { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }?.id
    }

    /// Comparison key. One leading `custom-` is ignored and letter case does not count.
    static func identity(_ id: String) -> String {
        var value = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "custom-"
        if value.lowercased().hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count))
        }
        return value.lowercased()
    }
}

/// Rows in the sound menu. One list, so a custom ringtone is a real choice and not replaced by the first bundled sound.
enum SoundMenu {
    static func optionIDs(bundled: [String], voiceIDs: [String], importedIDs: [String]) -> [String] {
        var seen: Set<String> = []
        var ordered: [String] = []
        for id in bundled + voiceIDs + importedIDs {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard seen.insert(DefaultAlarmSound.identity(trimmed)).inserted else { continue }
            ordered.append(trimmed)
        }
        return ordered
    }

    /// The tag the menu must select. A custom id that only differs by case or a `custom-` prefix still selects that ringtone.
    static func tag(stored: String, options: [String]) -> String {
        let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        if let bundled = DefaultAlarmSound.bundledID(trimmed), options.contains(bundled) {
            return bundled
        }
        if let match = DefaultAlarmSound.libraryID(trimmed, availableCustomIDs: Set(options)) {
            return match
        }
        return trimmed.isEmpty ? SoundCatalog.defaultID : trimmed
    }
}

enum VoiceRemoval {
    /// Deleting the recording selects the fallback sound and must not start playback.
    static func sound(afterClearing current: String, fallback: String) -> String {
        current.hasPrefix("voice-") ? fallback : current
    }
}

enum SoundChoicePreview {
    /// The menu starts a preview only when the person picks a sound. A selection written by the editor does not.
    static func plays(whenPickerChanges: Bool) -> Bool {
        whenPickerChanges
    }
}

/// Import from Files on the Settings screen. The picker, trim sheet, and name field are the shared import.
enum SettingsSoundImport {
    /// Shown in Default alarm sound. The nap list reads the same library and does not repeat the button.
    static let showsOnDefaultSound = true
    static let showsOnNapSound = false

    /// The ringtone joins the library. The default stays until the person picks the new one.
    static func defaultSoundID(afterImporting _: String, currentDefault: String) -> String {
        currentDefault
    }
}

enum SoundLibraryEdit {
    static func isVoiceRecording(_ id: String) -> Bool {
        id.hasPrefix("voice-")
    }

    static func voiceRecordings(in sounds: [CustomSound]) -> [CustomSound] {
        sounds.filter { isVoiceRecording($0.id) }
    }

    /// Files imported as ringtones. Every sound list reads this, separate from voice messages.
    static func importedRingtones(in sounds: [CustomSound]) -> [CustomSound] {
        sounds.filter { !isVoiceRecording($0.id) }
    }

    static func appended(_ sound: CustomSound, to sounds: [CustomSound]) -> [CustomSound] {
        sounds + [sound]
    }

    static func renamed(_ sounds: [CustomSound], id: String, to name: String) -> [CustomSound]? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = sounds.firstIndex(where: { $0.id == id }) else { return nil }
        var copy = sounds
        copy[index].displayName = trimmed
        return copy
    }

    static func removed(_ sounds: [CustomSound], id: String) -> [CustomSound] {
        sounds.filter { $0.id != id }
    }

    /// Alarms that used a deleted recording fall back to the built-in sound.
    static func clearing(_ soundID: String, in alarms: [Alarm]) -> [Alarm] {
        alarms.map { alarm in
            guard alarm.soundID == soundID else { return alarm }
            var copy = alarm
            copy.soundID = SoundCatalog.defaultID
            return copy
        }
    }
}

struct CustomSound: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var displayName: String
    /// File name inside `Library/Sounds`, including the extension.
    var filename: String
    /// Name of the file in Files, without its extension. Nil when this sound was saved before that name was kept.
    var sourceFileName: String? = nil
}

struct LibrarySnapshot: Codable, Equatable {
    var library: AlarmLibrary
    var permissions: PermissionCenter
    var customSounds: [CustomSound]
    var profile: Participant
    var simulatedFriend: Participant?
    var appliedCommandIDs: [UUID]
    var pendingOutbox: [RemoteAlarmCommand]
    /// Alarms this phone sent to someone else. They are not scheduled here.
    var sentAlarms: [SentAlarm] = []
    /// Remote alarms that have fired here and may still need a wake-up report.
    var wakeTracking: [WakeTracking] = []
    /// Friend groups on this phone. They are not synced.
    var friendGroups: [FriendGroup] = []
    /// Alarms that show on the calendar tab only. They are not part of the Alarms list.
    var calendarAlarms: [CalendarAlarm] = []
    /// Sound ids the person deleted. Orphan recovery and iCloud restore must not bring them back.
    var deletedSoundIDs: [String] = []
    /// Ringtones someone sent, waiting for this phone to download them.
    var soundOffers: [SharedRingtoneOffer] = []

    static func empty(profile: Participant) -> LibrarySnapshot {
        LibrarySnapshot(
            library: AlarmLibrary(),
            permissions: PermissionCenter(),
            customSounds: [],
            profile: profile,
            simulatedFriend: nil,
            appliedCommandIDs: [],
            pendingOutbox: []
        )
    }
}

extension LibrarySnapshot {
    private enum CodingKeys: String, CodingKey {
        case library, permissions, customSounds, profile, simulatedFriend
        case appliedCommandIDs, pendingOutbox, sentAlarms, wakeTracking, friendGroups, calendarAlarms
        case deletedSoundIDs, soundOffers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        library = try container.decode(AlarmLibrary.self, forKey: .library)
        permissions = try container.decode(PermissionCenter.self, forKey: .permissions)
        customSounds = try container.decode([CustomSound].self, forKey: .customSounds)
        profile = try container.decode(Participant.self, forKey: .profile)
        simulatedFriend = try container.decodeIfPresent(Participant.self, forKey: .simulatedFriend)
        appliedCommandIDs = try container.decode([UUID].self, forKey: .appliedCommandIDs)
        pendingOutbox = try container.decode([RemoteAlarmCommand].self, forKey: .pendingOutbox)
        sentAlarms = try container.decodeIfPresent([SentAlarm].self, forKey: .sentAlarms) ?? []
        wakeTracking = try container.decodeIfPresent([WakeTracking].self, forKey: .wakeTracking) ?? []
        friendGroups = try container.decodeIfPresent([FriendGroup].self, forKey: .friendGroups) ?? []
        calendarAlarms = try container.decodeIfPresent([CalendarAlarm].self, forKey: .calendarAlarms) ?? []
        deletedSoundIDs = try container.decodeIfPresent([String].self, forKey: .deletedSoundIDs) ?? []
        soundOffers = try container.decodeIfPresent([SharedRingtoneOffer].self, forKey: .soundOffers) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(library, forKey: .library)
        try container.encode(permissions, forKey: .permissions)
        try container.encode(customSounds, forKey: .customSounds)
        try container.encode(profile, forKey: .profile)
        try container.encodeIfPresent(simulatedFriend, forKey: .simulatedFriend)
        try container.encode(appliedCommandIDs, forKey: .appliedCommandIDs)
        try container.encode(pendingOutbox, forKey: .pendingOutbox)
        try container.encode(sentAlarms, forKey: .sentAlarms)
        try container.encode(wakeTracking, forKey: .wakeTracking)
        try container.encode(friendGroups, forKey: .friendGroups)
        try container.encode(calendarAlarms, forKey: .calendarAlarms)
        try container.encode(deletedSoundIDs, forKey: .deletedSoundIDs)
        try container.encode(soundOffers, forKey: .soundOffers)
    }
}

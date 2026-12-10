import Foundation

struct CloudRecord<Value: Codable & Equatable>: Codable, Equatable {
    var id: UUID
    var value: Value?
    var modifiedAt: Date
    var deleted: Bool
}

enum CloudLedger {
    /// Later modification wins. An equal date keeps the record that arrives second, which is the remote copy.
    static func merge<Value>(local: [CloudRecord<Value>], remote: [CloudRecord<Value>]) -> [CloudRecord<Value>] {
        var byID: [UUID: CloudRecord<Value>] = [:]
        for record in local {
            byID[record.id] = record
        }
        for record in remote {
            if let existing = byID[record.id], record.modifiedAt < existing.modifiedAt {
                continue
            }
            byID[record.id] = record
        }
        return byID.values.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    static func live<Value>(_ records: [CloudRecord<Value>]) -> [Value] {
        records.compactMap { $0.deleted ? nil : $0.value }
    }
}

struct PersonalSettings: Codable, Equatable {
    var modifiedAt: Date
    var displayName: String
    var profileID: UUID
    var speakTime: Bool
    var defaultSoundID: String
    var snoozeMinutes: Int
    var napMinutes: Int
    var napSoundID: String
    var theme: String
    var accent: String
    var icon: String

    static func merging(_ local: PersonalSettings, _ remote: PersonalSettings) -> PersonalSettings {
        remote.modifiedAt >= local.modifiedAt ? remote : local
    }
}

struct PersonalCloudDocument: Codable, Equatable {
    var alarms: [CloudRecord<Alarm>]
    var groups: [CloudRecord<AlarmGroup>]
    var friendGroups: [CloudRecord<FriendGroup>]
    var grants: [CloudRecord<ShareGrant>]
    var sentAlarms: [CloudRecord<SentAlarm>]
    var calendarAlarms: [CloudRecord<CalendarAlarm>]
    var settings: PersonalSettings
    /// Nil on backups saved before ringtones were included. An empty list is a backup that has no ringtones.
    var customSounds: [CustomSound]? = nil
    /// Sound ids removed on purpose. Nil on older backups, which must not be treated as "nothing was deleted".
    var deletedSoundIDs: [String]? = nil

    static func merge(local: PersonalCloudDocument, remote: PersonalCloudDocument) -> PersonalCloudDocument {
        let sounds = CustomSoundLibrary.merge(
            localSounds: local.customSounds ?? [],
            localDeleted: local.deletedSoundIDs ?? [],
            remoteSounds: remote.customSounds,
            remoteDeleted: remote.deletedSoundIDs
        )
        let hadSoundFields = local.customSounds != nil || local.deletedSoundIDs != nil
            || remote.customSounds != nil || remote.deletedSoundIDs != nil
        return PersonalCloudDocument(
            alarms: CloudLedger.merge(local: local.alarms, remote: remote.alarms),
            groups: CloudLedger.merge(local: local.groups, remote: remote.groups),
            friendGroups: CloudLedger.merge(local: local.friendGroups, remote: remote.friendGroups),
            grants: CloudLedger.merge(local: local.grants, remote: remote.grants),
            sentAlarms: CloudLedger.merge(local: local.sentAlarms, remote: remote.sentAlarms),
            calendarAlarms: CloudLedger.merge(local: local.calendarAlarms, remote: remote.calendarAlarms),
            settings: PersonalSettings.merging(local.settings, remote.settings),
            customSounds: hadSoundFields ? sounds.sounds : nil,
            deletedSoundIDs: hadSoundFields ? sounds.deletedIDs : nil
        )
    }

    func applying(to base: LibrarySnapshot) -> LibrarySnapshot {
        var copy = base
        copy.library.alarms = CloudLedger.live(alarms)
        copy.library.groups = CloudLedger.live(groups)
        copy.friendGroups = CloudLedger.live(friendGroups)
        copy.permissions.grants = CloudLedger.live(grants)
        copy.sentAlarms = CloudLedger.live(sentAlarms)
        copy.calendarAlarms = CloudLedger.live(calendarAlarms)
        if let name = PersonName.nonempty(settings.displayName) {
            copy.profile.displayName = name
        }
        let sounds = CustomSoundLibrary.merge(
            localSounds: base.customSounds,
            localDeleted: base.deletedSoundIDs,
            remoteSounds: customSounds,
            remoteDeleted: deletedSoundIDs
        )
        copy.customSounds = sounds.sounds
        copy.deletedSoundIDs = sounds.deletedIDs
        return copy
    }

    static func json(_ document: PersonalCloudDocument) -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(document) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ json: String) -> PersonalCloudDocument? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PersonalCloudDocument.self, from: Data(json.utf8))
    }
}

struct PersonalRevisions: Codable, Equatable {
    var alarms: [UUID: Date] = [:]
    var deletedAlarms: [UUID: Date] = [:]
    var groups: [UUID: Date] = [:]
    var deletedGroups: [UUID: Date] = [:]
    var friendGroups: [UUID: Date] = [:]
    var deletedFriendGroups: [UUID: Date] = [:]
    var grants: [UUID: Date] = [:]
    var deletedGrants: [UUID: Date] = [:]
    var sentAlarms: [UUID: Date] = [:]
    var deletedSentAlarms: [UUID: Date] = [:]
    var calendarAlarms: [UUID: Date] = [:]
    var deletedCalendarAlarms: [UUID: Date] = [:]
    var settingsModifiedAt: Date = .distantPast

    init() {}

    init(document: PersonalCloudDocument) {
        let alarms = Self.dates(document.alarms)
        self.alarms = alarms.live
        deletedAlarms = alarms.deleted
        let groups = Self.dates(document.groups)
        self.groups = groups.live
        deletedGroups = groups.deleted
        let friendGroups = Self.dates(document.friendGroups)
        self.friendGroups = friendGroups.live
        deletedFriendGroups = friendGroups.deleted
        let grants = Self.dates(document.grants)
        self.grants = grants.live
        deletedGrants = grants.deleted
        let sentAlarms = Self.dates(document.sentAlarms)
        self.sentAlarms = sentAlarms.live
        deletedSentAlarms = sentAlarms.deleted
        let calendarAlarms = Self.dates(document.calendarAlarms)
        self.calendarAlarms = calendarAlarms.live
        deletedCalendarAlarms = calendarAlarms.deleted
        settingsModifiedAt = document.settings.modifiedAt
    }

    private static func dates<Value>(_ records: [CloudRecord<Value>]) -> (live: [UUID: Date], deleted: [UUID: Date]) {
        var live: [UUID: Date] = [:]
        var deleted: [UUID: Date] = [:]
        for record in records {
            if record.deleted {
                deleted[record.id] = record.modifiedAt
            } else {
                live[record.id] = record.modifiedAt
            }
        }
        return (live, deleted)
    }

    static let storageKey = "wakito.personal.revisions"

    static func load(from defaults: UserDefaults) -> PersonalRevisions {
        guard let data = defaults.data(forKey: storageKey),
              let stored = try? JSONDecoder().decode(PersonalRevisions.self, from: data) else {
            return PersonalRevisions()
        }
        return stored
    }

    func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    mutating func note(previous: LibrarySnapshot, next: LibrarySnapshot, now: Date) {
        (alarms, deletedAlarms) = Self.noted(previous: previous.library.alarms, next: next.library.alarms, live: alarms, deleted: deletedAlarms, id: \.id, now: now)
        (groups, deletedGroups) = Self.noted(previous: previous.library.groups, next: next.library.groups, live: groups, deleted: deletedGroups, id: \.id, now: now)
        (friendGroups, deletedFriendGroups) = Self.noted(previous: previous.friendGroups, next: next.friendGroups, live: friendGroups, deleted: deletedFriendGroups, id: \.id, now: now)
        (grants, deletedGrants) = Self.noted(previous: previous.permissions.grants, next: next.permissions.grants, live: grants, deleted: deletedGrants, id: \.id, now: now)
        (sentAlarms, deletedSentAlarms) = Self.noted(previous: previous.sentAlarms, next: next.sentAlarms, live: sentAlarms, deleted: deletedSentAlarms, id: \.commandID, now: now)
        (calendarAlarms, deletedCalendarAlarms) = Self.noted(previous: previous.calendarAlarms, next: next.calendarAlarms, live: calendarAlarms, deleted: deletedCalendarAlarms, id: \.id, now: now)
        if previous.profile != next.profile {
            touchSettings(at: now)
        }
    }

    mutating func touchSettings(at now: Date) {
        settingsModifiedAt = now
    }

    private static func noted<T: Equatable>(
        previous: [T],
        next: [T],
        live: [UUID: Date],
        deleted: [UUID: Date],
        id: KeyPath<T, UUID>,
        now: Date
    ) -> (live: [UUID: Date], deleted: [UUID: Date]) {
        var live = live
        var deleted = deleted
        let before = Dictionary(previous.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { _, latest in latest })
        let after = Dictionary(next.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { _, latest in latest })
        for (itemID, item) in after where before[itemID] != item {
            live[itemID] = now
            deleted[itemID] = nil
        }
        for itemID in before.keys where after[itemID] == nil {
            deleted[itemID] = now
            live[itemID] = nil
        }
        return (live, deleted)
    }

    func document(from snapshot: LibrarySnapshot, settings: PersonalSettings) -> PersonalCloudDocument {
        PersonalCloudDocument(
            alarms: records(snapshot.library.alarms, live: alarms, deleted: deletedAlarms, id: \.id),
            groups: records(snapshot.library.groups, live: groups, deleted: deletedGroups, id: \.id),
            friendGroups: records(snapshot.friendGroups, live: friendGroups, deleted: deletedFriendGroups, id: \.id),
            grants: records(snapshot.permissions.grants, live: grants, deleted: deletedGrants, id: \.id),
            sentAlarms: records(snapshot.sentAlarms, live: sentAlarms, deleted: deletedSentAlarms, id: \.commandID),
            calendarAlarms: records(snapshot.calendarAlarms, live: calendarAlarms, deleted: deletedCalendarAlarms, id: \.id),
            settings: settings,
            customSounds: snapshot.customSounds,
            deletedSoundIDs: snapshot.deletedSoundIDs
        )
    }

    private func records<T: Codable & Equatable>(
        _ values: [T],
        live: [UUID: Date],
        deleted: [UUID: Date],
        id: KeyPath<T, UUID>
    ) -> [CloudRecord<T>] {
        var records = values.map { value in
            CloudRecord(id: value[keyPath: id], value: value, modifiedAt: live[value[keyPath: id]] ?? .distantPast, deleted: false)
        }
        for (itemID, when) in deleted where !values.contains(where: { $0[keyPath: id] == itemID }) {
            records.append(CloudRecord(id: itemID, value: nil, modifiedAt: when, deleted: true))
        }
        return records.sorted { $0.id.uuidString < $1.id.uuidString }
    }
}

enum PersonalSettingsStore {
    static func capture(profile: Participant, defaults: UserDefaults, modifiedAt: Date) -> PersonalSettings {
        let appearance = AppearanceRecord.load(from: defaults)
        return PersonalSettings(
            modifiedAt: modifiedAt,
            displayName: profile.displayName,
            profileID: profile.id,
            speakTime: SpeakTimeSetting.isEnabled(in: defaults),
            defaultSoundID: DefaultAlarmSound.soundID(in: defaults),
            snoozeMinutes: DefaultSnooze.minutes(in: defaults),
            napMinutes: NapSettings.minutes(in: defaults),
            napSoundID: NapSettings.soundID(in: defaults),
            theme: appearance.theme.rawValue,
            accent: appearance.accent.rawValue,
            icon: appearance.icon.rawValue
        )
    }

    static func apply(_ settings: PersonalSettings, defaults: UserDefaults) {
        SpeakTimeSetting.setEnabled(settings.speakTime, in: defaults)
        DefaultAlarmSound.setSoundID(settings.defaultSoundID, in: defaults)
        DefaultSnooze.setMinutes(settings.snoozeMinutes, in: defaults)
        NapSettings.setMinutes(settings.napMinutes, in: defaults)
        NapSettings.setSoundID(settings.napSoundID, in: defaults)
        let appearance = AppearanceRecord(
            theme: AppTheme(rawValue: settings.theme) ?? .system,
            accent: AppAccent(rawValue: settings.accent) ?? .orange,
            icon: AppIconChoice(rawValue: settings.icon) ?? .primary
        )
        appearance.save(to: defaults)
    }
}

enum PersonalCloudRecord {
    /// Production already has `WMRoot` and its String field `grantJSON`. A fixed record name in the private zone holds the library. Grant roots are named `grant-<uuid>`, so this record is never a share.
    static let type = "WMRoot"
    static let name = "personal-library"
    static let field = "grantJSON"
}

enum AlarmHistoryRecord {
    /// Earlier copies of this phone's own alarms, including the one copy saved by hand. A second private `WMRoot` record, same `grantJSON` field, so saving the personal library cannot erase them and Production needs no new field. The name does not start with `grant-`, so this is not a share.
    static let type = PersonalCloudRecord.type
    static let name = "personal-alarm-history"
    static let field = PersonalCloudRecord.field
}

enum PersonalCloudAvailability {
    static func shouldBlockForRestore(snapshot: LibrarySnapshot, demo: Bool) -> Bool {
        guard !demo else { return false }
        return snapshot.library.alarms.isEmpty
            && snapshot.library.groups.isEmpty
            && snapshot.permissions.grants.isEmpty
            && snapshot.sentAlarms.isEmpty
            && snapshot.friendGroups.isEmpty
    }
}

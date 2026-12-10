import Foundation

/// How many earlier copies to keep. The newest automatic copy is never discarded.
/// A copy taken just before several alarms change together is kept even when later edits would otherwise push it out.
/// The one copy saved by hand is kept as well, at any age, and it does not take a slot from these automatic copies.
enum AlarmHistoryLimits {
    /// Copies older than this are dropped, except the newest automatic one. The manual copy is kept separately.
    static let retentionDays = 21
    /// One copy for each of the most recent days inside the retention window.
    static let dailyCount = 14
    /// Extra copies from the latest edits, including several on the same day.
    static let recentCount = 8
    /// Copies taken immediately before a change that touched more than one alarm.
    static let massChangeCount = 8
    /// A change of at least this many own alarms is remembered as a mass change.
    static let massChangeMinimum = 2
    /// Hard cap after the rules above, so the iCloud record stays small.
    static let maxVersions = 20
    /// Soft cap on the JSON stored in CloudKit. Oldest copies are dropped until it fits.
    static let maxJSONBytes = 180_000
}

/// The fields a person can put back: time, repeat days, date, on or off, sound, name, and group.
struct AlarmHistoryAlarm: Codable, Equatable, Identifiable {
    var id: UUID
    var hour: Int
    var minute: Int
    var repeatDays: [Weekday]
    /// The day a non-repeating wall-clock alarm rings. Nil when it repeats.
    var ringsOn: Date?
    /// Set for a one-shot schedule. Nil for a normal wall-clock alarm.
    var oneShotAt: Date?
    /// The on/off choice. A disabled group stores that choice separately and forces the alarm off.
    var isEnabled: Bool
    var soundID: String
    var label: String
    var groupID: UUID?

    static func capturing(_ alarms: [Alarm], calendar: Calendar) -> [AlarmHistoryAlarm] {
        alarms.compactMap { capture($0, calendar: calendar) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
    }

    static func capture(_ alarm: Alarm, calendar: Calendar) -> AlarmHistoryAlarm? {
        guard !alarm.origin.isFromSomeoneElse else { return nil }
        let hour: Int
        let minute: Int
        let repeatDays: [Weekday]
        let oneShotAt: Date?
        switch alarm.schedule {
        case let .wallClock(wallHour, wallMinute, days):
            hour = wallHour
            minute = wallMinute
            repeatDays = days.normalized()
            oneShotAt = nil
        case let .oneShot(fireAt):
            hour = calendar.component(.hour, from: fireAt)
            minute = calendar.component(.minute, from: fireAt)
            repeatDays = []
            oneShotAt = fireAt
        }
        return AlarmHistoryAlarm(
            id: alarm.id,
            hour: hour,
            minute: minute,
            repeatDays: repeatDays,
            ringsOn: alarm.firesOnceAt,
            oneShotAt: oneShotAt,
            isEnabled: alarm.resumeWhenGroupEnables ?? alarm.isEnabled,
            soundID: alarm.soundID,
            label: alarm.label,
            groupID: alarm.groupID
        )
    }
}

struct AlarmHistoryVersion: Codable, Equatable, Identifiable {
    var id: UUID
    var capturedAt: Date
    /// True when this copy is the state from immediately before one edit changed more than one alarm.
    var beforeMassChange: Bool
    /// True for the one copy the owner saved from Settings. Automatic copies leave this false.
    /// Copies saved before this existed omit the key and are not manual.
    var manual: Bool
    var alarms: [AlarmHistoryAlarm]

    init(
        id: UUID,
        capturedAt: Date,
        beforeMassChange: Bool,
        alarms: [AlarmHistoryAlarm],
        manual: Bool = false
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.beforeMassChange = beforeMassChange
        self.alarms = alarms
        self.manual = manual
    }

    private enum CodingKeys: String, CodingKey {
        case id, capturedAt, beforeMassChange, manual, alarms
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        capturedAt = try container.decode(Date.self, forKey: .capturedAt)
        beforeMassChange = try container.decode(Bool.self, forKey: .beforeMassChange)
        manual = try container.decodeIfPresent(Bool.self, forKey: .manual) ?? false
        alarms = try container.decode([AlarmHistoryAlarm].self, forKey: .alarms)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(capturedAt, forKey: .capturedAt)
        try container.encode(beforeMassChange, forKey: .beforeMassChange)
        try container.encode(manual, forKey: .manual)
        try container.encode(alarms, forKey: .alarms)
    }
}

struct AlarmHistoryLog: Codable, Equatable {
    var versions: [AlarmHistoryVersion] = []

    static let storageKey = "wakito.alarm.history"

    /// The single copy saved from Settings, after pruning has collapsed any duplicates.
    var manualCopy: AlarmHistoryVersion? {
        versions.first { $0.manual }
    }

    /// Appends the own alarms from `previous` when their restorable fields differ from `next`.
    /// The new state is not what gets stored. A later save of that new state cannot replace this copy.
    static func recording(
        previous: [Alarm],
        next: [Alarm],
        into log: AlarmHistoryLog,
        at now: Date,
        calendar: Calendar,
        id: UUID = UUID()
    ) -> AlarmHistoryLog {
        let before = AlarmHistoryAlarm.capturing(previous, calendar: calendar)
        let after = AlarmHistoryAlarm.capturing(next, calendar: calendar)
        guard before != after, !before.isEmpty else { return log }
        let massChange = changedCount(previous: before, next: after) >= AlarmHistoryLimits.massChangeMinimum
        var copy = log.normalized()
        if let index = newestAutomaticIndex(in: copy.versions), copy.versions[index].alarms == before {
            guard massChange, !copy.versions[index].beforeMassChange else { return copy }
            copy.versions[index].beforeMassChange = true
            return copy.pruned(now: now, calendar: calendar)
        }
        copy.versions.append(AlarmHistoryVersion(
            id: id,
            capturedAt: timestamp(now),
            beforeMassChange: massChange,
            alarms: before
        ))
        return copy.pruned(now: now, calendar: calendar)
    }

    /// Stores the owner's alarms as they are now. The first call adds one manual copy.
    /// A later call keeps that copy's id and replaces its alarms and date. Automatic copies are left as they are.
    static func savingManual(
        alarms: [Alarm],
        into log: AlarmHistoryLog,
        at now: Date,
        calendar: Calendar,
        id: UUID = UUID()
    ) -> AlarmHistoryLog {
        let captured = AlarmHistoryAlarm.capturing(alarms, calendar: calendar)
        var versions = collapsingManualCopies(log.normalized().versions)
        if let index = versions.firstIndex(where: { $0.manual }) {
            versions[index].alarms = captured
            versions[index].capturedAt = timestamp(now)
            versions[index].manual = true
        } else {
            versions.append(AlarmHistoryVersion(
                id: id,
                capturedAt: timestamp(now),
                beforeMassChange: false,
                alarms: captured,
                manual: true
            ))
        }
        return AlarmHistoryLog(versions: versions).pruned(now: now, calendar: calendar)
    }

    /// Union by copy id. A history that only contains the state after a mass change does not erase the copy from before it.
    static func merge(local: AlarmHistoryLog, remote: AlarmHistoryLog, now: Date, calendar: Calendar) -> AlarmHistoryLog {
        var byID: [UUID: AlarmHistoryVersion] = [:]
        for version in local.normalized().versions {
            byID[version.id] = version
        }
        for version in remote.normalized().versions {
            if let existing = byID[version.id] {
                byID[version.id] = preferred(existing, version)
            } else {
                byID[version.id] = version
            }
        }
        return AlarmHistoryLog(versions: Array(byID.values)).pruned(now: now, calendar: calendar)
    }

    /// Nil when `remoteJSON` is present but cannot be read. Callers must not replace that record with a new one.
    static func merging(local: AlarmHistoryLog, remoteJSON: String?, now: Date, calendar: Calendar) -> AlarmHistoryLog? {
        guard let remoteJSON else {
            return local.pruned(now: now, calendar: calendar)
        }
        guard let remote = decode(remoteJSON) else { return nil }
        return merge(local: local, remote: remote, now: now, calendar: calendar)
    }

    func pruned(now: Date, calendar: Calendar) -> AlarmHistoryLog {
        let collapsed = Self.collapsingManualCopies(normalized().versions)
        let manuals = collapsed.filter(\.manual)
        let automatic = Self.prunedAutomatic(collapsed.filter { !$0.manual }, now: now, calendar: calendar)
        guard let manual = manuals.first else { return automatic }
        guard let newestAutomatic = automatic.versions.first else {
            return AlarmHistoryLog(versions: [manual])
        }
        let combined = Self.fitted(automatic.versions + [manual], newestID: newestAutomatic.id)
        return AlarmHistoryLog(versions: combined.sorted(by: Self.newestFirst))
    }

    /// Retention for copies taken automatically. The manual copy is not part of this count.
    private static func prunedAutomatic(
        _ versions: [AlarmHistoryVersion],
        now: Date,
        calendar: Calendar
    ) -> AlarmHistoryLog {
        let cutoff = now.addingTimeInterval(-TimeInterval(AlarmHistoryLimits.retentionDays * 24 * 60 * 60))
        let sorted = versions.sorted(by: newestFirst)
        guard let newest = sorted.first else { return AlarmHistoryLog() }
        let eligible = sorted.filter { $0.id == newest.id || $0.capturedAt >= cutoff }
        var keep: Set<UUID> = [newest.id]
        for version in eligible.prefix(AlarmHistoryLimits.recentCount) {
            keep.insert(version.id)
        }
        var massKept = 0
        for version in eligible where version.beforeMassChange && massKept < AlarmHistoryLimits.massChangeCount {
            keep.insert(version.id)
            massKept += 1
        }
        var days: Set<String> = []
        for version in eligible {
            let parts = calendar.dateComponents([.year, .month, .day], from: version.capturedAt)
            let key = "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
            if days.contains(key) { continue }
            if days.count >= AlarmHistoryLimits.dailyCount { continue }
            days.insert(key)
            keep.insert(version.id)
        }
        var kept = eligible.filter { keep.contains($0.id) }
        kept = capped(kept, newestID: newest.id)
        kept = fitted(kept, newestID: newest.id)
        return AlarmHistoryLog(versions: kept.sorted(by: newestFirst))
    }

    func normalized() -> AlarmHistoryLog {
        AlarmHistoryLog(versions: versions.map { version in
            var copy = version
            copy.alarms.sort { $0.id.uuidString < $1.id.uuidString }
            return copy
        })
    }

    static func load(from defaults: UserDefaults, now: Date = .now, calendar: Calendar = .current) -> AlarmHistoryLog {
        guard let data = defaults.data(forKey: storageKey),
              let text = String(data: data, encoding: .utf8),
              let stored = decode(text) else {
            return AlarmHistoryLog()
        }
        let pruned = stored.pruned(now: now, calendar: calendar)
        if pruned != stored {
            pruned.save(to: defaults)
        }
        return pruned
    }

    func save(to defaults: UserDefaults) {
        guard let text = Self.json(self), let data = text.data(using: .utf8) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    static func json(_ log: AlarmHistoryLog) -> String? {
        guard let data = jsonData(log) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ json: String) -> AlarmHistoryLog? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let log = try? decoder.decode(AlarmHistoryLog.self, from: Data(json.utf8)) else { return nil }
        return log.normalized()
    }

    private static func jsonData(_ log: AlarmHistoryLog) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(log)
    }

    private static func changedCount(previous: [AlarmHistoryAlarm], next: [AlarmHistoryAlarm]) -> Int {
        let before = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let after = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var count = 0
        for (id, item) in before where after[id] != item {
            count += 1
        }
        for id in after.keys where before[id] == nil {
            count += 1
        }
        return count
    }

    /// Same id with different alarms: keep the copy from before a mass change, otherwise the fuller one, otherwise the one already stored.
    /// A manual copy is never replaced by an automatic copy of the same id. Two manual writes keep the later one.
    private static func preferred(_ current: AlarmHistoryVersion, _ incoming: AlarmHistoryVersion) -> AlarmHistoryVersion {
        if current.manual || incoming.manual {
            var winner: AlarmHistoryVersion
            switch (current.manual, incoming.manual) {
            case (true, false):
                winner = current
            case (false, true):
                winner = incoming
            default:
                winner = incoming.capturedAt > current.capturedAt ? incoming : current
            }
            winner.manual = true
            if current.alarms == incoming.alarms {
                winner.beforeMassChange = current.beforeMassChange || incoming.beforeMassChange
            }
            return winner
        }
        if current.alarms == incoming.alarms {
            if incoming.beforeMassChange && !current.beforeMassChange { return incoming }
            return current
        }
        if current.beforeMassChange != incoming.beforeMassChange {
            return current.beforeMassChange ? current : incoming
        }
        if current.alarms.count != incoming.alarms.count {
            return current.alarms.count > incoming.alarms.count ? current : incoming
        }
        return current
    }

    /// The newest copy that was taken automatically. A manual copy is not updated in its place.
    private static func newestAutomaticIndex(in versions: [AlarmHistoryVersion]) -> Int? {
        versions.indices.filter { !versions[$0].manual }.max { lhs, rhs in
            if versions[lhs].capturedAt != versions[rhs].capturedAt {
                return versions[lhs].capturedAt < versions[rhs].capturedAt
            }
            return versions[lhs].id.uuidString < versions[rhs].id.uuidString
        }
    }

    /// More than one manual flag can arrive when two phones saved before they synced. The later one stays manual.
    private static func collapsingManualCopies(_ versions: [AlarmHistoryVersion]) -> [AlarmHistoryVersion] {
        let manuals = versions.filter(\.manual)
        guard manuals.count > 1, let keep = manuals.max(by: { lhs, rhs in
            if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt < rhs.capturedAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }) else {
            return versions
        }
        return versions.map { version in
            guard version.manual, version.id != keep.id else { return version }
            var copy = version
            copy.manual = false
            return copy
        }
    }

    private static func newestFirst(_ lhs: AlarmHistoryVersion, _ rhs: AlarmHistoryVersion) -> Bool {
        if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt > rhs.capturedAt }
        return lhs.id.uuidString > rhs.id.uuidString
    }

    private static func capped(_ versions: [AlarmHistoryVersion], newestID: UUID) -> [AlarmHistoryVersion] {
        var kept = versions.sorted(by: newestFirst)
        while kept.count > AlarmHistoryLimits.maxVersions {
            let oldestFirst = kept.sorted { lhs, rhs in
                if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt < rhs.capturedAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            let drop = oldestFirst.first { $0.id != newestID && !$0.manual && !$0.beforeMassChange }
                ?? oldestFirst.first { $0.id != newestID && !$0.manual }
            guard let drop else { break }
            kept.removeAll { $0.id == drop.id }
        }
        return kept
    }

    /// Drops the oldest ordinary copies first. The newest automatic copy, the manual copy, then copies from before a mass change, stay until the JSON fits.
    private static func fitted(_ versions: [AlarmHistoryVersion], newestID: UUID) -> [AlarmHistoryVersion] {
        var kept = versions
        func tooBig() -> Bool {
            guard kept.count > 1, let data = jsonData(AlarmHistoryLog(versions: kept)) else { return false }
            return data.count > AlarmHistoryLimits.maxJSONBytes
        }
        while tooBig() {
            let oldestFirst = kept.sorted { lhs, rhs in
                if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt < rhs.capturedAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            let drop = oldestFirst.first { $0.id != newestID && !$0.manual && !$0.beforeMassChange }
                ?? oldestFirst.first { $0.id != newestID && !$0.manual }
            guard let drop else { break }
            kept.removeAll { $0.id == drop.id }
        }
        return kept
    }

    private static func timestamp(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}

struct AlarmHistoryRestorePlan: Equatable {
    var alarms: [Alarm]
    /// Own alarms whose time, repeat days, date, on/off, sound, name, or group will change.
    var updatedCount: Int
    /// Own alarms that are not in the copy. They stay.
    var newerOwnCount: Int
    /// Alarms that are in the copy and no longer on the phone. They are not recreated.
    var removedCount: Int
}

enum AlarmHistoryRestore {
    static func plan(
        version: AlarmHistoryVersion,
        alarms: [Alarm],
        groups: [AlarmGroup],
        calendar: Calendar
    ) -> AlarmHistoryRestorePlan {
        let savedByID = Dictionary(version.alarms.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var updatedCount = 0
        var newerOwnCount = 0
        let restored = alarms.map { alarm -> Alarm in
            guard !alarm.origin.isFromSomeoneElse else { return alarm }
            guard let saved = savedByID[alarm.id] else {
                newerOwnCount += 1
                return alarm
            }
            let edited = applying(saved, to: alarm, groups: groups)
            let before = AlarmHistoryAlarm.capturing([alarm], calendar: calendar)
            let after = AlarmHistoryAlarm.capturing([edited], calendar: calendar)
            if before != after { updatedCount += 1 }
            return edited
        }
        let ownIDs = Set(alarms.compactMap { $0.origin.isFromSomeoneElse ? nil : $0.id })
        let removedCount = version.alarms.filter { !ownIDs.contains($0.id) }.count
        return AlarmHistoryRestorePlan(
            alarms: restored,
            updatedCount: updatedCount,
            newerOwnCount: newerOwnCount,
            removedCount: removedCount
        )
    }

    static func applying(_ saved: AlarmHistoryAlarm, to alarm: Alarm, groups: [AlarmGroup]) -> Alarm {
        var copy = alarm
        if let oneShotAt = saved.oneShotAt {
            copy.schedule = .oneShot(fireAt: oneShotAt)
        } else {
            copy.schedule = .wallClock(
                hour: min(23, max(0, saved.hour)),
                minute: min(59, max(0, saved.minute)),
                repeatDays: saved.repeatDays.normalized()
            )
        }
        copy.firesOnceAt = saved.ringsOn
        copy.soundID = saved.soundID
        copy.label = saved.label
        let groupID = saved.groupID.flatMap { id in groups.contains(where: { $0.id == id }) ? id : nil }
        copy.groupID = groupID
        if let groupID, groups.first(where: { $0.id == groupID })?.isEnabled == false {
            copy.isEnabled = false
            copy.resumeWhenGroupEnables = saved.isEnabled
        } else {
            copy.isEnabled = saved.isEnabled
            copy.resumeWhenGroupEnables = nil
        }
        return copy
    }
}

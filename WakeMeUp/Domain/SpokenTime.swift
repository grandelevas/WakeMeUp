import Foundation

/// An unanswered alarm is scheduled again every five minutes, each with the clock time it will actually ring.
enum SpokenTimePlan {
    static let intervalMinutes = 5
    /// The original ring plus eleven later ones: one hour, then the chain stops.
    static let repeatCount = 12
    static let filePrefix = "spoken-"
    /// AlarmKit loops a named sound. Keep the composed file short of the 30 second limit.
    static let maximumSeconds = 12

    struct Slot: Equatable {
        var offsetMinutes: Int
        var hour: Int
        var minute: Int
        var weekdays: [Weekday]
        var fixed: Date?

        var isPrimary: Bool { offsetMinutes == 0 }
    }

    static func slots(for alarm: Alarm, calendar: Calendar) -> [Slot] {
        switch alarm.schedule {
        case let .oneShot(fireAt):
            return slots(hour: calendar.component(.hour, from: fireAt), minute: calendar.component(.minute, from: fireAt), weekdays: [], fixed: fireAt, calendar: calendar)
        case let .wallClock(hour, minute, days):
            if days.isEmpty, let once = alarm.firesOnceAt {
                return slots(hour: hour, minute: minute, weekdays: [], fixed: once, calendar: calendar)
            }
            return slots(hour: hour, minute: minute, weekdays: days, fixed: nil, calendar: calendar)
        }
    }

    static func slots(
        hour: Int,
        minute: Int,
        weekdays: [Weekday],
        fixed: Date?,
        calendar: Calendar
    ) -> [Slot] {
        (0..<repeatCount).map { index in
            let offset = index * intervalMinutes
            if let fixed {
                let date = calendar.date(byAdding: .minute, value: offset, to: fixed) ?? fixed
                return Slot(
                    offsetMinutes: offset,
                    hour: calendar.component(.hour, from: date),
                    minute: calendar.component(.minute, from: date),
                    weekdays: [],
                    fixed: date
                )
            }
            let clock = Self.clock(hour: hour, minute: minute, addingMinutes: offset)
            return Slot(
                offsetMinutes: offset,
                hour: clock.hour,
                minute: clock.minute,
                weekdays: shifted(weekdays, by: clock.dayShift),
                fixed: nil
            )
        }
    }

    static func clock(hour: Int, minute: Int, addingMinutes: Int) -> (hour: Int, minute: Int, dayShift: Int) {
        let total = hour * 60 + minute + addingMinutes
        let perDay = 24 * 60
        let dayShift = total >= 0 ? total / perDay : 0
        let minutes = total >= 0 ? total % perDay : 0
        return (minutes / 60, minutes % 60, dayShift)
    }

    static func shifted(_ days: [Weekday], by dayShift: Int) -> [Weekday] {
        guard dayShift != 0 else { return days.normalized() }
        return days.map { day in
            let moved = (day.gregorianIndex - 1 + dayShift) % 7
            let index = moved + 1
            return Weekday.allCases.first { $0.gregorianIndex == index } ?? day
        }.normalized()
    }

    static func alarmID(parent: UUID, offsetMinutes: Int) -> UUID {
        guard offsetMinutes != 0 else { return parent }
        var bytes = withUnsafeBytes(of: parent.uuid) { Array($0) }
        bytes[15] = bytes[15] &+ UInt8(truncatingIfNeeded: offsetMinutes)
        bytes[14] = bytes[14] ^ 0xA5
        bytes[13] = bytes[13] &+ UInt8(truncatingIfNeeded: offsetMinutes / intervalMinutes)
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// A repeat must never reuse an alarm that already rings on its own. Nil means skip that repeat.
    static func companionID(parent: UUID, offsetMinutes: Int, reserved: Set<UUID>) -> UUID? {
        guard offsetMinutes != 0 else { return nil }
        let identifier = alarmID(parent: parent, offsetMinutes: offsetMinutes)
        guard identifier != parent, !reserved.contains(identifier) else { return nil }
        return identifier
    }

    static func filename(parent: UUID, hour: Int, minute: Int) -> String {
        String(format: "%@%@-%02d%02d.caf", filePrefix, parent.uuidString.lowercased(), hour, minute)
    }

    /// Polish uses 24-hour speech. English uses a 12-hour clock with AM or PM.
    static func phrase(hour: Int, minute: Int, languageCode: String) -> String {
        let hour = min(23, max(0, hour))
        let minute = min(59, max(0, minute))
        if languageCode.lowercased().hasPrefix("pl") {
            return String(format: "Jest %d:%02d", hour, minute)
        }
        let period = hour >= 12 ? "PM" : "AM"
        let hour12 = hour % 12 == 0 ? 12 : hour % 12
        return String(format: "It's %d:%02d %@", hour12, minute, period)
    }

    static func currentPhrase(at date: Date, languageCode: String, calendar: Calendar) -> String {
        phrase(
            hour: calendar.component(.hour, from: date),
            minute: calendar.component(.minute, from: date),
            languageCode: languageCode
        )
    }

    static func voiceLanguage(languageCode: String) -> String {
        languageCode.lowercased().hasPrefix("pl") ? "pl-PL" : "en-US"
    }

    static func staleNames(existing: [String], keeping: Set<String>) -> [String] {
        existing.filter { name in
            name.hasPrefix(filePrefix) && name.hasSuffix(".caf") && !keeping.contains(name)
        }
    }
}

enum AlarmPresence {
    /// Enabled alarms that AlarmKit is not holding. A nil snapshot means the list could not be read, so every enabled alarm is scheduled again.
    static func missing(enabled: [UUID], present: Set<UUID>?) -> [UUID] {
        guard let present else { return enabled }
        return enabled.filter { !present.contains($0) }
    }
}

enum AlarmScheduleHeal {
    static func ids(changed: [UUID], missing: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return (changed + missing).filter { seen.insert($0).inserted }
    }
}

enum DismissSpeech {
    enum Action: Equatable {
        case stop
        case snooze
    }

    /// The time is spoken after Stop. Snooze stays quiet. The toggle defaults to on.
    static func shouldSpeak(enabled: Bool, action: Action) -> Bool {
        enabled && action == .stop
    }
}

/// Later rings use the same tone as the original alarm. They are separate AlarmKit alarms so each can be stopped on its own.
enum SpokenTimeRepeats {
    static func companions(for alarm: Alarm, reserved: Set<UUID>, now: Date, calendar: Calendar) -> [Alarm] {
        SpokenTimePlan.slots(for: alarm, calendar: calendar).compactMap { slot in
            guard !slot.isPrimary else { return nil }
            if let fixed = slot.fixed, fixed < now.addingTimeInterval(-60) { return nil }
            guard let id = SpokenTimePlan.companionID(parent: alarm.id, offsetMinutes: slot.offsetMinutes, reserved: reserved) else {
                return nil
            }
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
}

enum AlarmKitRoster {
    /// AlarmKit ids that are not an enabled, future alarm or one of its remaining repeats.
    static func unexpected(present: Set<UUID>, keep: Set<UUID>) -> [UUID] {
        present.subtracting(keep).sorted { $0.uuidString < $1.uuidString }
    }

    /// Every id this phone may leave scheduled: enabled alarms, the repeats still wanted for them, and extras such as a nap.
    static func keep(
        alarms: [Alarm],
        extras: Set<UUID>,
        suppressedUntil: [UUID: Date],
        includeRepeats: Bool,
        now: Date,
        calendar: Calendar
    ) -> Set<UUID> {
        var keep = extras
        for alarm in alarms where alarm.isEnabled {
            let slots = SpokenTimePlan.slots(for: alarm, calendar: calendar)
            if keepsPrimary(alarm, slot: slots.first { $0.isPrimary }, now: now) {
                keep.insert(alarm.id)
            }
            guard includeRepeats else { continue }
            for slot in slots where !slot.isPrimary {
                guard keepsCompanion(slot, parent: alarm.id, suppressedUntil: suppressedUntil, now: now, calendar: calendar) else {
                    continue
                }
                keep.insert(SpokenTimePlan.alarmID(parent: alarm.id, offsetMinutes: slot.offsetMinutes))
            }
        }
        return keep
    }

    static func chainIDs(parent: UUID) -> Set<UUID> {
        var ids: Set<UUID> = []
        for index in 1..<SpokenTimePlan.repeatCount {
            ids.insert(SpokenTimePlan.alarmID(parent: parent, offsetMinutes: index * SpokenTimePlan.intervalMinutes))
        }
        return ids
    }

    static func keepsPrimary(_ alarm: Alarm, slot: SpokenTimePlan.Slot?, now: Date) -> Bool {
        guard alarm.isEnabled else { return false }
        if let fixed = slot?.fixed { return fixed > now }
        if case let .oneShot(fireAt) = alarm.schedule { return fireAt > now }
        return true
    }

    static func keepsCompanion(
        _ slot: SpokenTimePlan.Slot,
        parent: UUID,
        suppressedUntil: [UUID: Date],
        now: Date,
        calendar: Calendar
    ) -> Bool {
        guard let next = nextFire(slot, now: now, calendar: calendar) else { return false }
        if let until = suppressedUntil[parent], next < until { return false }
        return next > now
    }

    static func nextFire(_ slot: SpokenTimePlan.Slot, now: Date, calendar: Calendar) -> Date? {
        if let fixed = slot.fixed { return fixed }
        return NextFireDate.wallClock(
            hour: slot.hour,
            minute: slot.minute,
            repeatDays: Set(slot.weekdays),
            from: now.addingTimeInterval(-1),
            calendar: calendar
        )
    }
}

enum RepeatSuppression {
    private static let key = "wakito.spokenTime.suppressedUntil"

    static func deadline(from now: Date) -> Date {
        now.addingTimeInterval(TimeInterval((SpokenTimePlan.repeatCount - 1) * SpokenTimePlan.intervalMinutes * 60))
    }

    static func record(_ parent: UUID, now: Date = .now, defaults: UserDefaults = .standard) {
        var map = load(defaults: defaults)
        map[parent] = deadline(from: now)
        save(pruning(map, now: now), defaults: defaults)
    }

    static func load(defaults: UserDefaults = .standard) -> [UUID: Date] {
        guard let data = defaults.data(forKey: key),
              let raw = try? JSONDecoder().decode([String: Date].self, from: data) else {
            return [:]
        }
        var map: [UUID: Date] = [:]
        for (parent, until) in raw {
            guard let id = UUID(uuidString: parent) else { continue }
            map[id] = until
        }
        return pruning(map, now: .now)
    }

    static func pruning(_ map: [UUID: Date], now: Date) -> [UUID: Date] {
        map.filter { $0.value > now }
    }

    static func save(_ map: [UUID: Date], defaults: UserDefaults = .standard) {
        let raw = Dictionary(uniqueKeysWithValues: map.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: key)
        }
    }
}

enum SpeakTimeSetting {
    static let key = "wakito.speakTime"

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        if defaults.object(forKey: key) == nil { return true }
        return defaults.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool, in defaults: UserDefaults) {
        defaults.set(enabled, forKey: key)
    }
}

enum SpokenTimeFamily {
    private static let key = "wakito.spokenTime.companions"

    static func load(defaults: UserDefaults = .standard) -> [UUID: [UUID]] {
        guard let data = defaults.data(forKey: key),
              let raw = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return [:]
        }
        var map: [UUID: [UUID]] = [:]
        for (parent, companions) in raw {
            guard let parentID = UUID(uuidString: parent) else { continue }
            map[parentID] = companions.compactMap(UUID.init(uuidString:))
        }
        return map
    }

    static func save(_ map: [UUID: [UUID]], defaults: UserDefaults = .standard) {
        let raw = Dictionary(uniqueKeysWithValues: map.map { parent, companions in
            (parent.uuidString, companions.map(\.uuidString))
        })
        if let data = try? JSONEncoder().encode(raw) {
            defaults.set(data, forKey: key)
        }
    }

    static func companions(of parent: UUID, defaults: UserDefaults = .standard) -> [UUID] {
        load(defaults: defaults)[parent] ?? []
    }

    static func parent(of identifier: UUID, defaults: UserDefaults = .standard) -> UUID? {
        load(defaults: defaults).first { _, companions in companions.contains(identifier) }?.key
    }

    static func allCompanionIDs(defaults: UserDefaults = .standard) -> [UUID] {
        load(defaults: defaults).values.flatMap { $0 }
    }
}

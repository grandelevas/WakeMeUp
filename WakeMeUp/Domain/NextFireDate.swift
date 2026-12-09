import Foundation

enum NextFireDate {
    /// The next strict-future moment that matches the wall-clock time.
    /// An empty `repeatDays` means "the next occurrence, once".
    static func wallClock(
        hour: Int,
        minute: Int,
        repeatDays: Set<Weekday>,
        from now: Date,
        calendar: Calendar
    ) -> Date? {
        let hour = min(23, max(0, hour))
        let minute = min(59, max(0, minute))
        for offset in 0..<8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else {
                continue
            }
            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.hour = hour
            components.minute = minute
            components.second = 0
            guard let candidate = calendar.date(from: components), candidate > now else { continue }
            if repeatDays.isEmpty {
                return candidate
            }
            if let weekday = Weekday.from(date: candidate, calendar: calendar), repeatDays.contains(weekday) {
                return candidate
            }
        }
        return nil
    }
}

enum AlarmFireMoment {
    /// The clock time on the chosen calendar day. The day is taken from `day`; the clock time replaces whatever time that date carried.
    static func combining(day: Date, hour: Int, minute: Int, calendar: Calendar) -> Date {
        var parts = calendar.dateComponents([.year, .month, .day], from: day)
        parts.hour = min(23, max(0, hour))
        parts.minute = min(59, max(0, minute))
        parts.second = 0
        return calendar.date(from: parts) ?? day
    }
}

enum AlarmSystemSchedule {
    /// The exact instant to hand to AlarmKit. A repeating alarm has no single date.
    static func fixedDate(for alarm: Alarm, now: Date = .now) -> Date? {
        switch alarm.schedule {
        case let .oneShot(fireAt):
            return fireAt
        case let .wallClock(_, _, days):
            guard days.isEmpty, let once = alarm.firesOnceAt, once > now else { return nil }
            return once
        }
    }
}

/// A past chosen day is treated as no date, so the alarm uses the next clock time instead of staying silent.
/// The minute that just rang is kept: clearing it made Stop look like "no date", and the alarm was scheduled again.
enum OptionalAlarmDate {
    static func withoutPastDate(
        _ alarm: Alarm,
        now: Date,
        calendar: Calendar = .current,
        preserveRingingMinute: Bool = true
    ) -> Alarm {
        guard let once = alarm.firesOnceAt, once <= now else { return alarm }
        guard case .wallClock = alarm.schedule else { return alarm }
        if preserveRingingMinute, AlarmStopSchedule.isCurrentOccurrence(once, now: now, calendar: calendar) {
            return alarm
        }
        var copy = alarm
        copy.firesOnceAt = nil
        return copy
    }
}

/// AlarmKit error 0 is `schedule(id:)` for an id that is already registered. Cancel that id, then schedule.
enum AlarmReschedule {
    static func mustCancelBeforeSchedule(alreadyRegistered: Bool) -> Bool {
        alreadyRegistered
    }
}

/// What to do when a refresh schedules an alarm around the minute it is ringing.
///
/// Stop runs in the system first. A one-shot is deleted. A repeating alarm stays registered for its next time.
/// The Stop intent then launches the app, and a refresh that cancels and schedules this same minute makes AlarmKit alert again.
enum AlarmStopSchedule {
    /// How long a Stop still counts, including the next minute, when a slow launch schedules late.
    static let occurrenceHold: TimeInterval = 120

    enum Action: Equatable {
        /// Leave the system alarm alone.
        case leave
        /// This occurrence is over. Cancel it if it is still registered.
        case drop
        /// Register the alarm. A date, when set, is the following occurrence, after this minute.
        case schedule(fixedOverride: Date?)
    }

    /// The fire that is ringing now, or that Stop just ended.
    static func isCurrentOccurrence(_ fire: Date, now: Date, calendar: Calendar) -> Bool {
        guard fire <= now else { return false }
        if calendar.isDate(fire, equalTo: now, toGranularity: .minute) { return true }
        return now.timeIntervalSince(fire) < occurrenceHold
    }

    /// The schedule `AlarmKitEngine` would submit alerts as soon as it is registered.
    /// A relative schedule for the clock minute that is happening now does that. A fixed date in the future does not.
    static func wouldAlertImmediately(_ alarm: Alarm, now: Date, calendar: Calendar) -> Bool {
        switch alarm.schedule {
        case let .oneShot(fireAt):
            return fireAt <= now
        case let .wallClock(hour, minute, days):
            if days.isEmpty, let once = alarm.firesOnceAt, once > now {
                return false
            }
            guard hour == calendar.component(.hour, from: now),
                  minute == calendar.component(.minute, from: now) else {
                return false
            }
            if days.isEmpty { return true }
            guard let weekday = Weekday.from(date: now, calendar: calendar) else { return true }
            return days.contains(weekday)
        }
    }

    /// The next fire strictly after the minute that is happening now.
    static func nextOccurrence(alarm: Alarm, after now: Date, calendar: Calendar) -> Date? {
        let end = calendar.dateInterval(of: .minute, for: now)?.end ?? now.addingTimeInterval(60)
        return alarm.schedule.nextFireDate(from: end.addingTimeInterval(-1), calendar: calendar)
    }

    static func action(
        alarm: Alarm,
        now: Date,
        calendar: Calendar,
        registered: Bool,
        alerting: Bool,
        countingDown: Bool,
        stopped: Bool,
        armedThisMinute: Bool
    ) -> Action {
        // A snooze or a pre-alert countdown is still the system's alarm. Cancelling it drops the snooze.
        if countingDown && !alerting {
            return .leave
        }
        // A ring the person has not stopped must keep ringing. Spoken audio is already on that registration.
        if alerting && !stopped {
            return .leave
        }
        let immediate = wouldAlertImmediately(alarm, now: now, calendar: calendar)
        let repeating = OneTimeAlarmExpiry.isRepeating(alarm.schedule)
        if stopped && immediate {
            // Stop already happened, and this registration would alert again. End it.
            if alerting || armedThisMinute {
                if repeating, let next = nextOccurrence(alarm: alarm, after: now, calendar: calendar) {
                    return .schedule(fixedOverride: next)
                }
                return .drop
            }
            if !repeating {
                // AlarmKit deleted the one-shot. Scheduling it again is the restart.
                return .drop
            }
            if registered {
                // The repeating alarm is already waiting for its next day. Leave that registration.
                return .leave
            }
            if let next = nextOccurrence(alarm: alarm, after: now, calendar: calendar) {
                return .schedule(fixedOverride: next)
            }
            return .drop
        }
        if immediate && registered {
            // Cancelling an alarm that is already registered for this minute schedules it again, and it rings.
            return .leave
        }
        return .schedule(fixedOverride: nil)
    }
}

/// The alarm Stop just ended. Written before any await so a launch that schedules in parallel can see it.
enum AlarmStopLedger {
    private static let stopsKey = "wakito.stopLedger"
    private static let armsKey = "wakito.stopLedger.armed"

    static func record(_ id: UUID, now: Date = .now, defaults: UserDefaults = .standard) {
        var map = doubles(stopsKey, defaults)
        map[id.uuidString] = now.timeIntervalSince1970
        defaults.set(map, forKey: stopsKey)
    }

    static func contains(_ id: UUID, now: Date = .now, defaults: UserDefaults = .standard) -> Bool {
        ids(now: now, defaults: defaults).contains(id)
    }

    static func ids(now: Date = .now, defaults: UserDefaults = .standard) -> Set<UUID> {
        let map = doubles(stopsKey, defaults)
        let live = map.filter { now.timeIntervalSince1970 - $0.value < AlarmStopSchedule.occurrenceHold }
        if live.count != map.count {
            defaults.set(live, forKey: stopsKey)
        }
        return Set(live.keys.compactMap(UUID.init(uuidString:)))
    }

    /// This process registered the alarm for the minute that is happening now. That registration is the restart.
    static func noteImmediateArm(_ id: UUID, now: Date = .now, defaults: UserDefaults = .standard) {
        var map = doubles(armsKey, defaults)
        map[id.uuidString] = now.timeIntervalSince1970
        defaults.set(map, forKey: armsKey)
    }

    static func armedImmediately(_ id: UUID, now: Date = .now, defaults: UserDefaults = .standard) -> Bool {
        guard let stamp = doubles(armsKey, defaults)[id.uuidString] else { return false }
        if now.timeIntervalSince1970 - stamp >= AlarmStopSchedule.occurrenceHold {
            clearImmediateArm(id, defaults: defaults)
            return false
        }
        return true
    }

    static func clearImmediateArm(_ id: UUID, defaults: UserDefaults = .standard) {
        var map = doubles(armsKey, defaults)
        map[id.uuidString] = nil
        defaults.set(map, forKey: armsKey)
    }

    private static func doubles(_ key: String, _ defaults: UserDefaults) -> [String: Double] {
        defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
    }
}

enum AlarmDateLabel {
    /// Short day label such as "pt, 4 gru" or "Fri, Dec 4".
    static func text(for date: Date, locale: Locale, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.dateFormat = "EEE, d MMM"
        return formatter.string(from: date)
    }
}

enum AlarmRepeatCaption {
    static func text(for alarm: Alarm, locale: Locale = .current, calendar: Calendar = .current) -> String {
        if alarm.schedule.repeatDays.isEmpty, let date = AlarmSystemSchedule.fixedDate(for: alarm) {
            return AlarmDateLabel.text(for: date, locale: locale, calendar: calendar)
        }
        switch RepeatPatternClassifier.classify(alarm.schedule.repeatDays) {
        case .never: return String(localized: "repeat.never")
        case .everyDay: return String(localized: "repeat.everyDay")
        case .weekdays: return String(localized: "repeat.weekdays")
        case .weekends: return String(localized: "repeat.weekends")
        case .custom:
            return Weekday.sorted(alarm.schedule.repeatDays, calendar: calendar)
                .map { $0.veryShortSymbol(calendar: calendar) }
                .joined(separator: " ")
        }
    }
}

enum SentAlarmRowText {
    static let separator = " · "

    static func detail(label: String, when: String, recipient: String) -> String {
        [label, when, recipient].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: separator)
    }

    static func status(delivery: String?, wake: String?) -> String? {
        let parts = [delivery, wake].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: separator)
    }
}

enum SentAlarmResend {
    /// A one-time alarm whose moment has passed can be sent again. Repeating alarms stay as they are.
    /// A past chosen day is not handed to AlarmKit, but it still means this delivery already happened.
    static func isDue(_ item: SentAlarm, now: Date) -> Bool {
        guard !OneTimeAlarmExpiry.isRepeating(item.alarm.schedule) else { return false }
        if item.wakeStatus != nil { return true }
        if let once = item.alarm.firesOnceAt {
            return once <= now
        }
        guard let fire = AlarmSystemSchedule.fixedDate(for: item.alarm, now: now) else { return false }
        return fire <= now
    }

    /// A resend is a new delivery. A pause blocks it the same way it blocks a new alarm.
    static func isBlocked(profileID: UUID, otherID: UUID, grants: [ShareGrant]) -> Bool {
        CollaborationPause.isPaused(profileID: profileID, otherID: otherID, grants: grants)
    }

    /// Finished one-time alarms keep the tile. An edit that has not been sent shows it as well.
    static func showsTile(_ item: SentAlarm, now: Date) -> Bool {
        isDue(item, now: now) || SentAlarmEdit.hasUnsentEdit(item)
    }
}

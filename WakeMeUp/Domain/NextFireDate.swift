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
enum OptionalAlarmDate {
    static func withoutPastDate(_ alarm: Alarm, now: Date) -> Alarm {
        guard let once = alarm.firesOnceAt, once <= now else { return alarm }
        guard case .wallClock = alarm.schedule else { return alarm }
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

import Foundation

enum IncomingCommandPolicy {
    /// Commands this phone wrote for someone else are not alarms for this phone.
    static func shouldApply(command: RemoteAlarmCommand, profileID: UUID) -> Bool {
        command.recipientID == profileID && command.senderID != profileID
    }
}

enum SelfAlarmCleanup {
    static func isSelfAuthored(_ alarm: Alarm, profileID: UUID) -> Bool {
        guard case let .remote(senderID, _, _) = alarm.origin else { return false }
        return senderID == profileID
    }

    static func removingSelfAuthored(from alarms: [Alarm], profileID: UUID) -> [Alarm] {
        alarms.filter { !isSelfAuthored($0, profileID: profileID) }
    }
}

enum OneTimeAlarmExpiry {
    static func isRepeating(_ schedule: AlarmSchedule) -> Bool {
        switch schedule {
        case .oneShot:
            false
        case let .wallClock(_, _, days):
            !days.isEmpty
        }
    }

    /// The one-time occurrence has rung or its moment has passed. The alarm stays; it is switched off.
    static func shouldRemove(
        schedule: AlarmSchedule,
        firesOnceAt: Date?,
        now: Date,
        hasRung: Bool
    ) -> Bool {
        if isRepeating(schedule) { return false }
        if hasRung { return true }
        switch schedule {
        case let .oneShot(fireAt):
            return fireAt <= now
        case .wallClock:
            guard let firesOnceAt else { return false }
            return firesOnceAt <= now
        }
    }

    static func stamped(_ alarm: Alarm, now: Date, calendar: Calendar) -> Alarm {
        OptionalAlarmDate.withoutPastDate(alarm, now: now, calendar: calendar)
    }

    /// Switch a finished one-time alarm off. An alarm that is still alerting or snoozed stays on.
    /// `rungIDs` are stops, so they are switched off even if AlarmKit has not caught up.
    /// `stillScheduled` is what AlarmKit still holds. A one-time whose moment just passed stays on while the system has it, so a refresh does not cancel the ring. Once Stop has deleted it, it switches off.
    static func partition(
        alarms: [Alarm],
        sent: [SentAlarm],
        now: Date,
        calendar: Calendar,
        rungIDs: Set<UUID>,
        keepAwake: Set<UUID> = [],
        stillScheduled: Set<UUID> = []
    ) -> (alarms: [Alarm], sent: [SentAlarm]) {
        let awake = keepAwake.subtracting(rungIDs)
        let keptAlarms = alarms.compactMap { alarm -> Alarm? in
            let stamped = stamped(alarm, now: now, calendar: calendar)
            let finished = shouldRemove(
                schedule: stamped.schedule,
                firesOnceAt: stamped.firesOnceAt,
                now: now,
                hasRung: rungIDs.contains(stamped.id)
            )
            let heldBySystem = stillScheduled.contains(alarm.id) && !rungIDs.contains(alarm.id)
            guard finished, !awake.contains(stamped.id), !heldBySystem else { return stamped }
            // A one-time alarm someone else set is finished once it has rung. This phone's own one-time alarms stay, switched off.
            if stamped.origin.isFromSomeoneElse {
                return nil
            }
            var copy = stamped
            copy.isEnabled = false
            return copy
        }
        let sentMigrated = sent.map { item -> SentAlarm in
            var copy = item
            copy.alarm = OptionalAlarmDate.withoutPastDate(copy.alarm, now: now, calendar: calendar, preserveRingingMinute: false)
            return copy
        }
        return (keptAlarms, sentMigrated)
    }

    /// Turning a finished one-time alarm back on aims it at the next time that clock time occurs.
    static func armed(_ alarm: Alarm, now: Date, calendar: Calendar) -> Alarm {
        guard !isRepeating(alarm.schedule) else { return alarm }
        var copy = alarm
        copy.isEnabled = true
        switch copy.schedule {
        case let .oneShot(fireAt):
            guard fireAt <= now else { return copy }
            let hour = calendar.component(.hour, from: fireAt)
            let minute = calendar.component(.minute, from: fireAt)
            let wall = AlarmSchedule.wallClock(hour: hour, minute: minute, repeatDays: [])
            if let next = wall.nextFireDate(from: now, calendar: calendar) {
                copy.schedule = .oneShot(fireAt: next)
            }
        case .wallClock:
            if let once = copy.firesOnceAt, once <= now {
                copy.firesOnceAt = nil
            }
        }
        return copy
    }
}

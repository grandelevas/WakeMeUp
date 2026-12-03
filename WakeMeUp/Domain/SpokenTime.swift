import Foundation

/// An unanswered alarm is scheduled again every five minutes, each with the clock time it will actually ring.
enum SpokenTimePlan {
    static let intervalMinutes = 5
    /// The original ring plus eleven later ones: one hour, then the chain stops.
    static let repeatCount = 12
    static let filePrefix = "spoken-"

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

    /// `spoken-<alarm id>-<hhmm>.caf`, the name #73 and #75 scheduled.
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

    static func languageCode(preferredLocalizations: [String]) -> String {
        preferredLocalizations.first.map { String($0.prefix(2)).lowercased() } ?? "en"
    }

    static func staleNames(existing: [String], keeping: Set<String>) -> [String] {
        existing.filter { name in
            name.hasPrefix(filePrefix) && name.hasSuffix(".caf") && !keeping.contains(name)
        }
    }
}

/// #73/#75 spoke the time every few seconds because the file was two seconds of tone plus speech, and AlarmKit looped that short file.
/// The mix is the whole ringtone, then the phrase once. A ringtone that would push the file past 30 seconds is shortened, with a short fade, so the phrase still fits.
enum SpokenTimeMix {
    static let maximumSeconds: TimeInterval = AlarmSoundCheck.maximumSeconds
    /// Fade only a ringtone that had to be shortened.
    static let fadeSeconds: TimeInterval = 0.5

    struct Plan: Equatable {
        var toneFrames: Int
        var fadeFrames: Int
        var trimmed: Bool
    }

    static func accepts(toneSeconds: TimeInterval, speechSeconds: TimeInterval) -> Bool {
        toneSeconds >= 0.2
            && speechSeconds >= 0.2
            && toneSeconds + speechSeconds <= maximumSeconds
    }

    /// Use every frame of the ringtone. A two-second slice is what made the phrase repeat so often.
    static func toneFrameCount(available: Int) -> Int {
        max(0, available)
    }

    /// Frames of ringtone to keep so the ringtone plus the phrase fits in `maximumSeconds`.
    /// A ringtone that already fits is unchanged. A longer one is shortened.
    static func plan(
        toneFrames: Int,
        speechFrames: Int,
        sampleRate: Double,
        maximumSeconds: TimeInterval = SpokenTimeMix.maximumSeconds
    ) -> Plan? {
        guard toneFrames > 0, speechFrames > 0, sampleRate > 0 else { return nil }
        let limit = Int((maximumSeconds * sampleRate).rounded(.down))
        guard speechFrames < limit else { return nil }
        let kept = min(toneFrames, limit - speechFrames)
        guard kept > 0 else { return nil }
        let trimmed = kept < toneFrames
        let fadeBudget = Int((fadeSeconds * sampleRate).rounded())
        let fade = trimmed ? min(kept, max(fadeBudget, 2)) : 0
        return Plan(toneFrames: kept, fadeFrames: fade, trimmed: trimmed)
    }

    /// Linear fade to silence over the last `fadeFrames` samples.
    static func fadeOut(samples: UnsafeMutablePointer<Int16>, count: Int, fadeFrames: Int) {
        let fade = min(max(fadeFrames, 0), count)
        guard fade > 1 else { return }
        let start = count - fade
        let denom = Float(fade - 1)
        for index in 0..<fade {
            let gain = Float(fade - 1 - index) / denom
            let scaled = Int((Float(samples[start + index]) * gain).rounded())
            samples[start + index] = Int16(clamping: scaled)
        }
    }
}

/// The CAF #73 and #75 wrote, which AlarmKit played: 16-bit mono linear PCM at 22,050 Hz.
enum SpokenFileFormat {
    static let sampleRate: Double = 22_050
    static let channels = 1
    static let bitDepth = 16
    static let maximumSeconds = AlarmSoundCheck.maximumSeconds
    /// Every generated file that has actually rung was at most this long. Bundled tones are 12 seconds.
    /// A longer file was accepted by AlarmKit and then the alarm never alerted.
    static let alertingSeconds: TimeInterval = 12
}

/// The catalog tone is stored under the alarm id first. The spoken file replaces that same id.
/// A rejected replace does not cancel the id, so the catalog alarm is still there.
struct AlarmScheduleBook: Equatable {
    var sounds: [UUID: String]
    var cancelled: Set<UUID>

    static func afterSave(
        id: UUID,
        catalog: String,
        catalogAccepted: Bool,
        spoken: String?,
        spokenAccepted: Bool
    ) -> AlarmScheduleBook {
        var sounds: [UUID: String] = [:]
        if catalogAccepted {
            sounds[id] = catalog
        }
        if spokenAccepted, let spoken, !spoken.isEmpty {
            sounds[id] = spoken
        }
        return AlarmScheduleBook(sounds: sounds, cancelled: [])
    }
}

/// `AVSpeechSynthesizer.write` calls back with an empty buffer before any audio and again when it is done.
/// Treating the first empty buffer as the end drops the phrase, and the alarm keeps the plain ringtone.
enum SpeechBufferGate {
    static func shouldFinish(frameCount: Int, heardAudio: Bool) -> Bool {
        frameCount <= 0 && heardAudio
    }
}

/// The sound AlarmKit should use. The spoken file counts only when it is already in Library/Sounds and contains speech.
enum SpokenTimeSchedule {
    struct Choice: Equatable {
        var soundName: String
        var usesSpokenFile: Bool
        var reason: String
    }

    static func choose(
        catalogName: String,
        spokenFilename: String?,
        existsInLibrarySounds: Bool,
        duration: TimeInterval?,
        byteCount: Int?,
        speechPeak: Int
    ) -> Choice {
        guard let spokenFilename, !spokenFilename.isEmpty else {
            return Choice(soundName: catalogName, usesSpokenFile: false, reason: "no spoken file")
        }
        guard existsInLibrarySounds else {
            return Choice(soundName: catalogName, usesSpokenFile: false, reason: "missing from Library/Sounds")
        }
        guard speechPeak > 0 else {
            return Choice(soundName: catalogName, usesSpokenFile: false, reason: "spoken file has no speech audio")
        }
        let guarded = AlarmKitSoundGuard.filename(
            override: spokenFilename,
            fallback: catalogName,
            byteCount: byteCount,
            duration: duration
        )
        if guarded == spokenFilename {
            return Choice(soundName: spokenFilename, usesSpokenFile: true, reason: "scheduled from Library/Sounds")
        }
        return Choice(soundName: catalogName, usesSpokenFile: false, reason: "sound guard kept the plain tone")
    }
}

enum AlarmSoundCheck {
    static let maximumSeconds: TimeInterval = 30
    static let allowedExtensions: Set<String> = ["caf", "aiff", "aif", "wav"]

    /// AlarmKit plays a named file only when it is a short linear PCM (or IMA4 / µ-law) clip.
    static func isUsable(
        filename: String,
        exists: Bool,
        byteCount: Int,
        duration: TimeInterval?,
        readable: Bool,
        supportedEncoding: Bool
    ) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else { return false }
        guard exists, byteCount > 44, readable, supportedEncoding else { return false }
        guard let duration, duration > 0.05, duration <= maximumSeconds else { return false }
        return true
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

enum SpokenTimeUpgrade {
    /// The spoken file replaces the alarm tone only after the file has been checked.
    static func soundName(candidate: String?, usable: Bool) -> String? {
        guard usable, let candidate, !candidate.isEmpty else { return nil }
        return candidate
    }
}

enum RepeatFollowUp {
    /// The alarm sound loops for this long. The next ring is five minutes after that minute ends.
    static let ringSeconds: TimeInterval = 60
    static let laterMinutes = 5
    static var delay: TimeInterval { ringSeconds + TimeInterval(laterMinutes * 60) }

    enum Ending: Equatable {
        case userStopped
        case timedOut
        case snoozed
    }

    static func date(afterFire fire: Date) -> Date {
        fire.addingTimeInterval(delay)
    }

    /// One pending repeat per alarm. The salt does not match the old five-minute chain.
    static func id(parent: UUID) -> UUID {
        var bytes = withUnsafeBytes(of: parent.uuid) { Array($0) }
        bytes[0] = bytes[0] ^ 0x5A
        bytes[1] = bytes[1] &+ 0x6E
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    static func ending(elapsed: TimeInterval, enteredCountdown: Bool) -> Ending {
        if enteredCountdown { return .snoozed }
        if elapsed + 5 >= ringSeconds { return .timedOut }
        return .userStopped
    }

    static func shouldScheduleAnother(_ ending: Ending) -> Bool {
        ending == .timedOut
    }

    /// The fire we are in, or the next one if it has not started. Nil when nothing is left to ring.
    static func occurrenceFire(alarm: Alarm, now: Date, calendar: Calendar) -> Date? {
        let lookback = now.addingTimeInterval(-delay)
        if let recent = alarm.schedule.nextFireDate(from: lookback, calendar: calendar),
           recent <= now,
           now < date(afterFire: recent) {
            return recent
        }
        return alarm.schedule.nextFireDate(from: now, calendar: calendar)
    }

    static func pending(
        alarm: Alarm,
        suppressedUntil: Date?,
        now: Date,
        calendar: Calendar
    ) -> (id: UUID, fire: Date)? {
        guard alarm.isEnabled else { return nil }
        if let saved = RepeatFollowUpPlan.fire(parent: alarm.id), saved > now {
            if let suppressedUntil, saved < suppressedUntil { return nil }
            return (id(parent: alarm.id), saved)
        }
        guard let started = occurrenceFire(alarm: alarm, now: now, calendar: calendar) else { return nil }
        let follow = date(afterFire: started)
        if let suppressedUntil, follow < suppressedUntil { return nil }
        guard follow > now else { return nil }
        return (id(parent: alarm.id), follow)
    }

    static func alarm(_ pending: (id: UUID, fire: Date), basedOn alarm: Alarm) -> Alarm {
        var copy = alarm
        copy.id = pending.id
        copy.schedule = .oneShot(fireAt: pending.fire)
        copy.firesOnceAt = pending.fire
        copy.isEnabled = true
        return copy
    }
}

enum RepeatFollowUpPlan {
    private static let key = "wakito.repeat.followFire"

    static func save(parent: UUID, fire: Date, defaults: UserDefaults = .standard) {
        var map = stored(defaults)
        map[parent.uuidString] = fire.timeIntervalSince1970
        defaults.set(map, forKey: key)
    }

    static func clear(parent: UUID, defaults: UserDefaults = .standard) {
        var map = stored(defaults)
        map[parent.uuidString] = nil
        defaults.set(map, forKey: key)
    }

    static func fire(parent: UUID, defaults: UserDefaults = .standard) -> Date? {
        guard let stamp = stored(defaults)[parent.uuidString] else { return nil }
        return Date(timeIntervalSince1970: stamp)
    }

    private static func stored(_ defaults: UserDefaults) -> [String: Double] {
        defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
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
            if let pending = RepeatFollowUp.pending(
                alarm: alarm,
                suppressedUntil: suppressedUntil[alarm.id],
                now: now,
                calendar: calendar
            ) {
                keep.insert(pending.id)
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
        record(parent, until: now.addingTimeInterval(RepeatFollowUp.delay + 60), now: now, defaults: defaults)
    }

    static func record(_ parent: UUID, until: Date, now: Date = .now, defaults: UserDefaults = .standard) {
        var map = load(defaults: defaults)
        map[parent] = until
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

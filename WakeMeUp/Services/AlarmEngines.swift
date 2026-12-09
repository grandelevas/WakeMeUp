import ActivityKit
import AlarmKit
import AppIntents
import Foundation
import os
import SwiftUI
import UserNotifications

/// Our model is also named `Alarm`, so AlarmKit's type has to be qualified.
private typealias SystemAlarm = AlarmKit.Alarm

private let alarmLog = Logger(subsystem: "com.grandelevas.wakemeup", category: "AlarmKit")

struct AlarmKitAttempt: Equatable {
    var permission: AlarmAccessState
    /// Set when the named file could not be scheduled. Nil means that attempt succeeded.
    var namedSoundError: String?
    /// Set when the system alarm sound also failed. Nil means it was not needed or it succeeded.
    var defaultSoundError: String?
    /// The filename AlarmKit accepted. Nil when nothing was scheduled.
    var scheduledSound: String? = nil
    /// The registration was left in place. Cancelling it to schedule this minute would ring again.
    var keptExistingRegistration: Bool = false
    /// Stop already ended this occurrence, so nothing was registered.
    var skippedOccurrence: Bool = false
}

@MainActor
final class AlarmKitEngine {
    private let manager = AlarmManager.shared

    func accessState() -> AlarmAccessState {
        map(manager.authorizationState)
    }

    func requestAccess() async -> AlarmAccessState {
        if Bundle.main.object(forInfoDictionaryKey: "NSAlarmKitUsageDescription") == nil {
            alarmLog.error("NSAlarmKitUsageDescription is missing from the built app")
        }
        switch manager.authorizationState {
        case .authorized:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            do {
                let state = try await manager.requestAuthorization()
                let mapped = map(state)
                alarmLog.info("AlarmKit authorization is \(String(describing: mapped), privacy: .public)")
                return mapped
            } catch {
                alarmLog.error("AlarmKit authorization failed: \(error.localizedDescription, privacy: .public)")
                return map(manager.authorizationState)
            }
        @unknown default:
            return .unknown
        }
    }

    /// Schedules a full-screen AlarmKit alarm. A missing custom sound retries with the system sound.
    /// This does not schedule a notification.
    func schedule(
        _ alarm: Alarm,
        customSounds: [CustomSound],
        soundOverride: String? = nil,
        overrideDuration: TimeInterval? = nil,
        replaceAttempt: Bool = false
    ) async -> AlarmKitAttempt {
        let permission = await requestAccess()
        guard permission == .authorized else {
            alarmLog.error("AlarmKit schedule skipped; authorization is \(String(describing: permission), privacy: .public)")
            return AlarmKitAttempt(permission: permission, namedSoundError: nil, defaultSoundError: nil)
        }
        if case .done(let attempt) = gate(alarm) {
            return attempt
        }
        let fallback = SoundFiles.alarmKitName(for: alarm.soundID, customSounds: customSounds)
        let filename = AlarmKitSoundGuard.filename(
            override: soundOverride,
            fallback: fallback,
            byteCount: Self.libraryByteCount(soundOverride),
            duration: overrideDuration
        )
        let choice = AlarmSoundResolver.choose(
            preferredFilename: filename,
            present: presentSoundNames(preferred: filename)
        )
        switch choice {
        case .named(let name):
            do {
                let attempt = try await finishScheduling(alarm, sound: .named(name), scheduledSound: name)
                if attempt.keptExistingRegistration || attempt.skippedOccurrence {
                    return attempt
                }
                alarmLog.info("Scheduled AlarmKit alarm \(alarm.id.uuidString, privacy: .public) with \(name, privacy: .public)")
                AlarmScheduleMemory.remember(alarm.id, sound: name)
                AlarmScheduleLog.append("scheduled \(alarm.id.uuidString) sound \(name)")
                return attempt
            } catch {
                let namedError = error.localizedDescription
                alarmLog.error("AlarmKit sound \(name, privacy: .public) failed: \(namedError, privacy: .public)")
                AlarmScheduleLog.append("replace-or-schedule \(alarm.id.uuidString) named \(name) failed: \(namedError)")
                if replaceAttempt {
                    return AlarmKitAttempt(permission: .authorized, namedSoundError: namedError, defaultSoundError: nil, scheduledSound: nil)
                }
                return await scheduleSystemSound(alarm, namedError: namedError)
            }
        case .systemDefault:
            let namedError = "No alarm file named \(filename) in the app bundle or Library/Sounds."
            alarmLog.error("\(namedError, privacy: .public)")
            AlarmScheduleLog.append("\(alarm.id.uuidString) \(namedError)")
            if replaceAttempt {
                return AlarmKitAttempt(permission: .authorized, namedSoundError: namedError, defaultSoundError: nil, scheduledSound: nil)
            }
            return await scheduleSystemSound(alarm, namedError: namedError)
        }
    }

    private func scheduleSystemSound(
        _ alarm: Alarm,
        namedError: String
    ) async -> AlarmKitAttempt {
        do {
            let attempt = try await finishScheduling(alarm, sound: .default, scheduledSound: "default")
            if attempt.keptExistingRegistration || attempt.skippedOccurrence {
                return attempt
            }
            alarmLog.info("Scheduled AlarmKit alarm \(alarm.id.uuidString, privacy: .public) with the system sound")
            AlarmScheduleMemory.remember(alarm.id, sound: "default")
            AlarmScheduleLog.append("scheduled \(alarm.id.uuidString) system sound after \(namedError)")
            return AlarmKitAttempt(
                permission: .authorized,
                namedSoundError: namedError,
                defaultSoundError: nil,
                scheduledSound: "default"
            )
        } catch {
            let message = error.localizedDescription
            alarmLog.error("AlarmKit system sound failed: \(message, privacy: .public)")
            return AlarmKitAttempt(permission: .authorized, namedSoundError: namedError, defaultSoundError: message)
        }
    }

    private enum StopGate {
        case done(AlarmKitAttempt)
        case proceed(Date?)
    }

    /// Reads Stop again immediately before registering. The intent writes the ledger on another thread while this runs.
    private func gate(_ alarm: Alarm) -> StopGate {
        switch AlarmStopSchedule.action(
            alarm: alarm,
            now: .now,
            calendar: .current,
            registered: scheduledIDs()?.contains(alarm.id) == true,
            alerting: alertingIDs()?.contains(alarm.id) == true,
            countingDown: countingDownIDs()?.contains(alarm.id) == true,
            stopped: AlarmStopLedger.contains(alarm.id),
            armedThisMinute: AlarmStopLedger.armedImmediately(alarm.id)
        ) {
        case .leave:
            return .done(leftInPlace(alarm))
        case .drop:
            return .done(skipOccurrence(alarm))
        case .schedule(let fixed):
            return .proceed(fixed)
        }
    }

    private func leftInPlace(_ alarm: Alarm) -> AlarmKitAttempt {
        let sound = AlarmScheduleMemory.sound(for: alarm.id)
        AlarmScheduleLog.append("left \(alarm.id.uuidString) registered; scheduling this minute again would ring")
        return AlarmKitAttempt(
            permission: .authorized,
            namedSoundError: nil,
            defaultSoundError: nil,
            scheduledSound: sound ?? "left",
            keptExistingRegistration: true
        )
    }

    private func skipOccurrence(_ alarm: Alarm) -> AlarmKitAttempt {
        if alertingIDs()?.contains(alarm.id) == true {
            stop(id: alarm.id)
        }
        cancel(id: alarm.id)
        AlarmStopLedger.clearImmediateArm(alarm.id)
        AlarmScheduleLog.append("skipped \(alarm.id.uuidString) so Stop does not start it again")
        return AlarmKitAttempt(
            permission: .authorized,
            namedSoundError: nil,
            defaultSoundError: nil,
            skippedOccurrence: true
        )
    }

    /// Registers unless Stop landed while the sound was chosen. A schedule for this minute is undone if Stop is already recorded.
    private func finishScheduling(
        _ alarm: Alarm,
        sound: AlertConfiguration.AlertSound,
        scheduledSound: String
    ) async throws -> AlarmKitAttempt {
        let fixed: Date?
        switch gate(alarm) {
        case .done(let attempt):
            return attempt
        case .proceed(let override):
            fixed = override
        }
        if alertingIDs()?.contains(alarm.id) == true {
            stop(id: alarm.id)
        }
        if AlarmReschedule.mustCancelBeforeSchedule(alreadyRegistered: scheduledIDs()?.contains(alarm.id) == true) {
            cancel(id: alarm.id)
            AlarmScheduleLog.append("cancelled \(alarm.id.uuidString) before scheduling \(scheduledSound). AlarmKit error 0 is a second schedule of an id that is already registered.")
        }
        let immediate = fixed == nil && AlarmStopSchedule.wouldAlertImmediately(alarm, now: .now, calendar: .current)
        if immediate {
            AlarmStopLedger.noteImmediateArm(alarm.id)
        } else {
            AlarmStopLedger.clearImmediateArm(alarm.id)
        }
        try await submit(alarm, sound: sound, fixedOverride: fixed)
        if immediate {
            await undoImmediateIfStopped(alarm, sound: sound)
        }
        if immediate, AlarmStopLedger.contains(alarm.id), scheduledIDs()?.contains(alarm.id) != true {
            return AlarmKitAttempt(
                permission: .authorized,
                namedSoundError: nil,
                defaultSoundError: nil,
                skippedOccurrence: true
            )
        }
        return AlarmKitAttempt(
            permission: .authorized,
            namedSoundError: nil,
            defaultSoundError: nil,
            scheduledSound: scheduledSound
        )
    }

    /// Stop can land while `schedule(id:)` is in flight. A one-shot is removed. A repeat that has not alerted yet is moved to the following occurrence.
    private func undoImmediateIfStopped(_ alarm: Alarm, sound: AlertConfiguration.AlertSound) async {
        guard AlarmStopLedger.contains(alarm.id) else { return }
        guard AlarmStopSchedule.wouldAlertImmediately(alarm, now: .now, calendar: .current) else { return }
        guard let state = state(of: alarm.id) else {
            AlarmStopLedger.clearImmediateArm(alarm.id)
            return
        }
        switch state {
        case .alerting:
            stop(id: alarm.id)
            AlarmStopLedger.clearImmediateArm(alarm.id)
            AlarmScheduleLog.append("stopped restart of \(alarm.id.uuidString)")
        case .scheduled:
            cancel(id: alarm.id)
            AlarmStopLedger.clearImmediateArm(alarm.id)
            guard OneTimeAlarmExpiry.isRepeating(alarm.schedule),
                  let next = AlarmStopSchedule.nextOccurrence(alarm: alarm, after: .now, calendar: .current) else {
                AlarmScheduleLog.append("removed restart of \(alarm.id.uuidString)")
                return
            }
            do {
                try await submit(alarm, sound: sound, fixedOverride: next)
                AlarmScheduleLog.append("armed next occurrence of \(alarm.id.uuidString)")
            } catch {
                AlarmScheduleLog.append("next occurrence of \(alarm.id.uuidString) failed: \(error.localizedDescription)")
            }
        case .countdown, .paused:
            AlarmStopLedger.clearImmediateArm(alarm.id)
        @unknown default:
            break
        }
    }

    private func state(of id: UUID) -> SystemAlarm.State? {
        guard let alarms = try? manager.alarms else { return nil }
        return alarms.first { $0.id == id }?.state
    }

    private func submit(
        _ alarm: Alarm,
        sound: AlertConfiguration.AlertSound,
        fixedOverride: Date? = nil
    ) async throws {
        let configuration = makeConfiguration(for: alarm, sound: sound, fixedOverride: fixedOverride)
        _ = try await manager.schedule(id: alarm.id, configuration: configuration)
    }

    /// Names AlarmKit can load: bundle root, or a file already in Library/Sounds.
    private func presentSoundNames(preferred: String) -> Set<String> {
        var names = Set<String>()
        let base = (preferred as NSString).deletingPathExtension
        let ext = (preferred as NSString).pathExtension
        if !ext.isEmpty, Bundle.main.url(forResource: base, withExtension: ext) != nil {
            names.insert(preferred)
        }
        if let directory = try? SoundFiles.librarySoundsDirectory(),
           FileManager.default.fileExists(atPath: directory.appendingPathComponent(preferred).path) {
            names.insert(preferred)
        }
        return names
    }

    private static func libraryByteCount(_ filename: String?) -> Int? {
        guard let filename, let directory = try? SoundFiles.librarySoundsDirectory() else { return nil }
        let url = directory.appendingPathComponent(filename)
        guard let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber else { return nil }
        return size.intValue
    }

    private func map(_ state: AlarmManager.AuthorizationState) -> AlarmAccessState {
        switch state {
        case .notDetermined: .notDetermined
        case .authorized: .authorized
        case .denied: .denied
        @unknown default: .unknown
        }
    }

    func cancel(id: UUID) {
        try? manager.cancel(id: id)
    }

    /// Every alarm AlarmKit currently holds, including ones that are not ringing. Nil means the list could not be read.
    func scheduledIDs() -> Set<UUID>? {
        guard let alarms = try? manager.alarms else { return nil }
        return Set(alarms.map(\.id))
    }

    func scheduledDescriptions() -> [ScheduledAlarmInfo] {
        guard let alarms = try? manager.alarms else { return [] }
        return alarms.map { ScheduledAlarmInfo(id: $0.id, state: Self.stateName($0.state)) }
    }

    private static func stateName(_ state: SystemAlarm.State) -> String {
        switch state {
        case .scheduled: return "scheduled"
        case .countdown: return "countdown"
        case .paused: return "paused"
        case .alerting: return "alerting"
        @unknown default: return "unknown"
        }
    }

    func stop(id: UUID) {
        try? manager.stop(id: id)
    }

    /// Removes every 5-minute repeat for this occurrence, including ids the app has forgotten.
    func cancelChain(of id: UUID, stopParent: Bool) {
        let parent = SpokenTimeFamily.parent(of: id) ?? id
        if stopParent {
            // Only a real Stop. A snooze also leaves the alerting state, and that must not count as Stop.
            AlarmStopLedger.record(parent)
            stop(id: parent)
        }
        RepeatSuppression.record(parent)
        var companions = AlarmKitRoster.chainIDs(parent: parent)
        companions.insert(RepeatFollowUp.id(parent: parent))
        companions.formUnion(SpokenTimeFamily.companions(of: parent))
        for companion in companions {
            stop(id: companion)
            cancel(id: companion)
        }
        var map = SpokenTimeFamily.load()
        map[parent] = nil
        SpokenTimeFamily.save(map)
        RepeatFollowUpPlan.clear(parent: parent)
    }

    func snooze(id: UUID) {
        try? manager.countdown(id: id)
    }

    func pause(id: UUID) {
        try? manager.pause(id: id)
    }

    func alertingIDs() -> Set<UUID>? {
        guard let alarms = try? manager.alarms else { return nil }
        return Set(alarms.compactMap { $0.state == .alerting ? $0.id : nil })
    }

    /// Countdown or paused means the alarm was snoozed, not stopped.
    func countingDownIDs() -> Set<UUID>? {
        guard let alarms = try? manager.alarms else { return nil }
        return Self.countingDownIDs(in: alarms)
    }

    /// AlarmKit publishes on an arbitrary executor. The caller applies the sets on the main actor.
    func observe(
        _ onUpdate: @escaping @MainActor (
            _ alerting: Set<UUID>,
            _ countingDown: Set<UUID>,
            _ rawAlerting: Set<UUID>,
            _ rawCountdown: Set<UUID>
        ) -> Void
    ) async {
        let updates = manager.alarmUpdates
        for await alarms in updates {
            let rawAlerting = Set(alarms.compactMap { $0.state == .alerting ? $0.id : nil })
            let rawCountdown = Self.countingDownIDs(in: alarms)
            let alerting = Set(rawAlerting.map { SpokenTimeFamily.parent(of: $0) ?? $0 })
            let countingDown = Set(rawCountdown.map { SpokenTimeFamily.parent(of: $0) ?? $0 })
            await MainActor.run {
                onUpdate(alerting, countingDown, rawAlerting, rawCountdown)
            }
        }
    }

    private static func countingDownIDs(in alarms: some Sequence<SystemAlarm>) -> Set<UUID> {
        Set(alarms.compactMap { alarm in
            switch alarm.state {
            case .countdown, .paused: alarm.id
            default: nil
            }
        })
    }

    private func makeConfiguration(
        for alarm: Alarm,
        sound: AlertConfiguration.AlertSound,
        fixedOverride: Date? = nil
    ) -> AlarmManager.AlarmConfiguration<WakeMeUpAlarmMetadata> {
        let title = alarm.label.isEmpty ? String(localized: "alarm.defaultLabel") : alarm.label
        let localizedTitle = LocalizedStringResource(stringLiteral: title)
        let speakTime = SpeakTimeSetting.isEnabled(in: .standard) && !LaunchConfiguration.seedDemo
        let turnOff = AlarmButton(
            text: LocalizedStringResource(stringLiteral: String(localized: "ringing.turnOff")),
            textColor: .white,
            systemImageName: "stop.circle"
        )
        let wantsSong = alarm.songLink != nil
        let secondaryBehavior: AlarmPresentation.Alert.SecondaryButtonBehavior? = {
            if wantsSong { return .custom }
            if alarm.snoozeEnabled { return .countdown }
            return nil
        }()
        let secondaryButton: AlarmButton? = {
            guard let secondaryBehavior else { return nil }
            switch secondaryBehavior {
            case .custom:
                return AlarmButton(
                    text: LocalizedStringResource(stringLiteral: String(localized: "song.play")),
                    textColor: .white,
                    systemImageName: "music.note"
                )
            case .countdown:
                return AlarmButton(
                    text: LocalizedStringResource(stringLiteral: String(localized: "ringing.snooze")),
                    textColor: .white,
                    systemImageName: "zzz"
                )
            @unknown default:
                return nil
            }
        }()
        let alert = AlarmPresentation.Alert(
            title: localizedTitle,
            stopButton: turnOff,
            secondaryButton: secondaryButton,
            secondaryButtonBehavior: secondaryBehavior
        )
        let paused = AlarmPresentation.Paused(
            title: localizedTitle,
            resumeButton: AlarmButton(
                text: LocalizedStringResource(stringLiteral: String(localized: "ringing.resume")),
                textColor: .white,
                systemImageName: "play.fill"
            )
        )
        let shape = AlarmScheduleShape.decide(
            speakTime: speakTime,
            snoozeEnabled: alarm.snoozeEnabled,
            countdownLead: alarm.countdownLead
        )
        let presentation: AlarmPresentation
        let countdown: SystemAlarm.CountdownDuration?
        if let lead = alarm.countdownLead, lead > 0 {
            let countdownUI = AlarmPresentation.Countdown(title: localizedTitle, pauseButton: nil)
            presentation = AlarmPresentation(alert: alert, countdown: countdownUI, paused: shape.includesPaused ? paused : nil)
            countdown = SystemAlarm.CountdownDuration(preAlert: lead, postAlert: nil)
        } else if shape.hasCountdown, alarm.snoozeEnabled {
            let countdownUI = AlarmPresentation.Countdown(title: localizedTitle, pauseButton: nil)
            presentation = AlarmPresentation(alert: alert, countdown: countdownUI, paused: shape.includesPaused ? paused : nil)
            countdown = SystemAlarm.CountdownDuration(preAlert: nil, postAlert: TimeInterval(alarm.snoozeMinutes * 60))
        } else {
            presentation = AlarmPresentation(alert: alert)
            countdown = nil
        }
        let attributes = AlarmAttributes<WakeMeUpAlarmMetadata>(
            presentation: presentation,
            metadata: WakeMeUpAlarmMetadata(
                alarmID: alarm.id.uuidString,
                label: title,
                songURL: alarm.songLink?.url.absoluteString
            ),
            tintColor: AppearanceSettings.storedAccent.color
        )
        let intent: (any LiveActivityIntent)? = {
            guard let link = alarm.songLink else { return nil }
            return PlaySongIntent(alarmID: alarm.id.uuidString, songURL: link.url.absoluteString)
        }()
        return AlarmManager.AlarmConfiguration(
            countdownDuration: countdown,
            schedule: systemSchedule(for: alarm, fixedOverride: fixedOverride),
            attributes: attributes,
            stopIntent: SpeakTimeOnStopIntent(alarmID: alarm.id.uuidString),
            secondaryIntent: intent,
            sound: sound
        )
    }

    private func systemSchedule(for alarm: Alarm, fixedOverride: Date? = nil) -> SystemAlarm.Schedule {
        if let fixedOverride {
            return .fixed(fixedOverride)
        }
        if let fixed = AlarmSystemSchedule.fixedDate(for: alarm) {
            return .fixed(fixed)
        }
        switch alarm.schedule {
        case let .wallClock(hour, minute, days):
            let weekdays = days.map(\.localeWeekday)
            let repeats: SystemAlarm.Schedule.Relative.Recurrence = weekdays.isEmpty ? .never : .weekly(weekdays)
            return .relative(.init(time: .init(hour: hour, minute: minute), repeats: repeats))
        case let .oneShot(fireAt):
            return .fixed(fireAt)
        }
    }
}

@MainActor
final class NotificationAlarmEngine {
    private let center = UNUserNotificationCenter.current()

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func requestAccess() async -> Bool {
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        if granted { registerCategories() }
        return granted
    }

    func registerCategories() {
        let stop = UNNotificationAction(identifier: NotificationAction.stop, title: String(localized: "song.stop"), options: [])
        let snooze = UNNotificationAction(identifier: NotificationAction.snooze, title: String(localized: "ringing.snooze"), options: [])
        let play = UNNotificationAction(
            identifier: NotificationAction.playSong,
            title: String(localized: "song.play"),
            options: [.foreground]
        )
        let withSong = UNNotificationCategory(
            identifier: NotificationAction.categorySong,
            actions: [stop, snooze, play],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        let plain = UNNotificationCategory(
            identifier: NotificationAction.categoryPlain,
            actions: [stop, snooze],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([withSong, plain])
    }

    func schedule(_ alarm: Alarm, customSounds: [CustomSound], soundOverride: String? = nil) async {
        guard await requestAccess() else { return }
        await cancel(id: alarm.id)
        let content = UNMutableNotificationContent()
        content.title = alarm.label.isEmpty ? String(localized: "alarm.defaultLabel") : alarm.label
        content.body = String(localized: "ringing.title")
        let soundName = soundOverride ?? SoundFiles.notificationName(for: alarm.soundID, customSounds: customSounds)
        content.sound = UNNotificationSound(named: UNNotificationSoundName(soundName))
        content.categoryIdentifier = alarm.songLink == nil ? NotificationAction.categoryPlain : NotificationAction.categorySong
        content.interruptionLevel = .timeSensitive
        if let song = alarm.songLink?.url.absoluteString {
            content.userInfo = ["song": song, "alarmID": alarm.id.uuidString]
        } else {
            content.userInfo = ["alarmID": alarm.id.uuidString]
        }
        if let fixed = AlarmSystemSchedule.fixedDate(for: alarm) {
            let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fixed)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(identifier: "\(alarm.id.uuidString).once", content: content, trigger: trigger)
            try? await center.add(request)
            return
        }
        switch alarm.schedule {
        case let .oneShot(fireAt):
            let interval = max(1, fireAt.timeIntervalSinceNow)
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            let request = UNNotificationRequest(identifier: "\(alarm.id.uuidString).once", content: content, trigger: trigger)
            try? await center.add(request)
        case let .wallClock(hour, minute, days):
            if days.isEmpty, let next = alarm.schedule.nextFireDate(from: .now, calendar: .current) {
                let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: next)
                let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                let request = UNNotificationRequest(identifier: "\(alarm.id.uuidString).once", content: content, trigger: trigger)
                try? await center.add(request)
            } else {
                for day in days {
                    var components = DateComponents()
                    components.hour = hour
                    components.minute = minute
                    components.weekday = day.gregorianIndex
                    let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
                    let request = UNNotificationRequest(
                        identifier: "\(alarm.id.uuidString).\(day.rawValue)",
                        content: content,
                        trigger: trigger
                    )
                    try? await center.add(request)
                }
            }
        }
    }

    /// Drops every quiet banner this app scheduled, including alarms that were deleted.
    func cancelAllAlarmNotifications() async {
        let pending = await center.pendingNotificationRequests()
        let identifiers = pending.filter {
            $0.content.categoryIdentifier == NotificationAction.categoryPlain
                || $0.content.categoryIdentifier == NotificationAction.categorySong
        }.map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func cancel(id: UUID) async {
        let pending = await center.pendingNotificationRequests()
        let identifiers = pending.map(\.identifier).filter { $0.hasPrefix(id.uuidString) }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    /// Notification-only snooze. AlarmKit alarms snooze through `AlarmManager.countdown`.
    func scheduleSnooze(_ alarm: Alarm, customSounds: [CustomSound]) async {
        guard await requestAccess() else { return }
        let content = UNMutableNotificationContent()
        content.title = alarm.label.isEmpty ? String(localized: "alarm.defaultLabel") : alarm.label
        content.body = String(localized: "ringing.snooze")
        content.sound = UNNotificationSound(
            named: UNNotificationSoundName(SoundFiles.notificationName(for: alarm.soundID, customSounds: customSounds))
        )
        content.categoryIdentifier = alarm.songLink == nil ? NotificationAction.categoryPlain : NotificationAction.categorySong
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: TimeInterval(max(60, alarm.snoozeMinutes * 60)),
            repeats: false
        )
        let request = UNNotificationRequest(identifier: "\(alarm.id.uuidString).snooze", content: content, trigger: trigger)
        try? await center.add(request)
    }
}

enum NotificationAction {
    static let stop = "STOP"
    static let snooze = "SNOOZE"
    static let playSong = "PLAY_SONG"
    static let categoryPlain = "ALARM"
    static let categorySong = "ALARM_SONG"
}

@MainActor
final class AlarmCoordinator {
    private let alarmKit = AlarmKitEngine()
    private let notifications = NotificationAlarmEngine()
    private var lastSynced: [Alarm] = []
    private var alarmKitIDs = Set<UUID>()
    private var notificationIDs = Set<UUID>()
    private var standaloneIDs = Set<UUID>()
    private var lastCustomSounds: [CustomSound] = []

    func accessState() -> AlarmAccessState {
        alarmKit.accessState()
    }

    func requestAccess() async -> AlarmAccessState {
        await alarmKit.requestAccess()
    }

    func notificationStatus() async -> UNAuthorizationStatus {
        await notifications.authorizationStatus()
    }

    /// Re-schedules enabled alarms through AlarmKit and removes pending notification banners.
    /// Returns the first AlarmKit failure that was not replaced by the system alarm sound.
    func markDirty() {
        for id in alarmKitIDs {
            alarmKit.cancel(id: id)
        }
        alarmKitIDs = []
        lastSynced = []
    }

    func scheduleStandalone(_ alarm: Alarm, customSounds: [CustomSound]) async -> String? {
        let attempt = await alarmKit.schedule(alarm, customSounds: customSounds)
        let delivery = AlarmDeliveryPolicy.decide(
            permission: attempt.permission,
            alarmKitAvailable: true,
            namedSoundError: attempt.namedSoundError,
            defaultSoundError: attempt.defaultSoundError
        )
        switch delivery {
        case .alarmKit, .alarmKitSystemSound:
            standaloneIDs.insert(alarm.id)
            return nil
        case .notificationFallback:
            await notifications.schedule(alarm, customSounds: customSounds)
            standaloneIDs.insert(alarm.id)
            return nil
        case .blocked(let message):
            alarmLog.error("AlarmKit nap blocked: \(message, privacy: .public)")
            return message
        }
    }

    func cancelStandalone(id: UUID) async {
        alarmKit.cancel(id: id)
        await notifications.cancel(id: id)
        standaloneIDs.remove(id)
    }

    func sync(alarms: [Alarm], customSounds: [CustomSound], speakTime: Bool) async -> String? {
        let includeRepeats = false
        let keep = AlarmKitRoster.keep(
            alarms: alarms,
            extras: standaloneIDs,
            suppressedUntil: RepeatSuppression.load(),
            includeRepeats: includeRepeats,
            now: .now,
            calendar: .current
        )
        if let present = alarmKit.scheduledIDs() {
            let orphans = AlarmKitRoster.unexpected(present: present, keep: keep)
            if !orphans.isEmpty {
                alarmLog.error("cancelling \(orphans.count, privacy: .public) AlarmKit alarms that are no longer enabled")
            }
            for id in orphans {
                alarmKit.cancel(id: id)
                alarmKitIDs.remove(id)
            }
        }
        lastCustomSounds = customSounds
        let failure = await schedulePrimaries(alarms, customSounds: customSounds)
        if speakTime && !LaunchConfiguration.seedDemo {
            await upgradeSpokenFiles(alarms, customSounds: customSounds)
        } else if let directory = try? SoundFiles.librarySoundsDirectory() {
            SpokenTimeAudio.removeStale(in: directory, keeping: [])
        }
        SpokenTimeFamily.save([:])
        return failure
    }

    /// The catalog tone is already scheduled. This replaces it only with a file in the format #73 played.
    private func upgradeSpokenFiles(_ alarms: [Alarm], customSounds: [CustomSound]) async {
        guard let directory = try? SoundFiles.librarySoundsDirectory() else { return }
        let code = SpokenTimePlan.languageCode(preferredLocalizations: Bundle.main.preferredLocalizations)
        var keep = Set<String>()
        for alarm in alarms where alarm.isEnabled {
            let hour: Int
            let minute: Int
            switch alarm.schedule {
            case let .wallClock(wallHour, wallMinute, _):
                hour = wallHour
                minute = wallMinute
            case let .oneShot(fireAt):
                hour = Calendar.current.component(.hour, from: fireAt)
                minute = Calendar.current.component(.minute, from: fireAt)
            }
            let name = SpokenTimePlan.filename(parent: alarm.id, hour: hour, minute: minute)
            let destination = directory.appendingPathComponent(name)
            let catalog = SoundFiles.alarmKitName(for: alarm.soundID, customSounds: customSounds)
            let report = await SpokenTimeAudio.render(
                phrase: SpokenTimePlan.phrase(hour: hour, minute: minute, languageCode: code),
                languageCode: code,
                toneURL: SoundFiles.previewURL(for: alarm.soundID, customSounds: customSounds),
                destination: destination
            )
            let duration = SpokenTimeAudio.duration(destination)
            let bytes = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            let speechPeak = report.ready ? SpokenTimeAudio.peak(in: destination, afterFrame: 0) : 0
            AlarmScheduleLog.append("render \(alarm.id.uuidString) samples \(report.speechSamples) file \(report.fileSeconds ?? -1)s tone \(report.toneSeconds ?? -1)s ready \(report.ready)")
            let choice = SpokenTimeSchedule.choose(
                catalogName: catalog,
                spokenFilename: name,
                existsInLibrarySounds: FileManager.default.fileExists(atPath: destination.path),
                duration: duration,
                byteCount: bytes,
                speechPeak: speechPeak
            )
            guard choice.usesSpokenFile, let duration else {
                AlarmScheduleLog.append("replace not attempted for \(alarm.id.uuidString): \(choice.reason). scheduled sound stays \(catalog)")
                alarmLog.error("spoken file not used for \(alarm.id.uuidString, privacy: .public): \(choice.reason, privacy: .public)")
                continue
            }
            keep.insert(name)
            AlarmScheduleLog.append("replace attempted for \(alarm.id.uuidString) sound \(name) file \(duration)s tone \(report.toneSeconds ?? -1)s samples \(report.speechSamples)")
            let attempt = await alarmKit.schedule(
                alarm,
                customSounds: customSounds,
                soundOverride: name,
                overrideDuration: duration,
                replaceAttempt: true
            )
            if attempt.keptExistingRegistration || attempt.skippedOccurrence {
                AlarmScheduleLog.append("replace skipped for \(alarm.id.uuidString); the ringing minute stays as it is")
                continue
            }
            let spokenHeld = attempt.scheduledSound == name && attempt.namedSoundError == nil && attempt.permission == .authorized
            let stillThere = alarmKit.scheduledIDs()?.contains(alarm.id) ?? false
            if spokenHeld && stillThere {
                AlarmScheduleLog.append("replace succeeded for \(alarm.id.uuidString) scheduled sound \(name) \(duration)s")
            } else {
                let reason = attempt.namedSoundError ?? (stillThere ? "sound was \(attempt.scheduledSound ?? "missing")" : "alarm id missing after replace")
                AlarmScheduleLog.append("replace \(name) rejected for \(alarm.id.uuidString): \(reason); restoring \(catalog)")
                let restored = await alarmKit.schedule(alarm, customSounds: customSounds, soundOverride: nil)
                if restored.scheduledSound == nil || alarmKit.scheduledIDs()?.contains(alarm.id) == false {
                    AlarmScheduleLog.append("catalog restore failed for \(alarm.id.uuidString)")
                } else {
                    AlarmScheduleLog.append("catalog \(catalog) restored for \(alarm.id.uuidString); one alarm remains")
                }
            }
        }
        SpokenTimeAudio.removeStale(in: directory, keeping: keep)
    }

    /// Catalog tone first, for every enabled alarm, so a later spoken file cannot be the only schedule.
    private func schedulePrimaries(_ alarms: [Alarm], customSounds: [CustomSound]) async -> String? {
        let plan = AlarmSyncPlan.make(previous: lastSynced, current: alarms)
        let present = alarmKit.scheduledIDs()
        let heal = AlarmPresence.missing(enabled: alarms.filter(\.isEnabled).map(\.id), present: present)
        var scheduleIDs = AlarmScheduleHeal.ids(changed: plan.schedule, missing: heal)
        // Every enabled alarm is offered a schedule, so one AlarmKit lost still rings.
        // An alarm already registered for the minute that is ringing is left alone. Cancelling it schedules that minute again.
        for alarm in alarms where alarm.isEnabled && !scheduleIDs.contains(alarm.id) {
            scheduleIDs.append(alarm.id)
        }
        if !heal.isEmpty {
            alarmLog.error("healing \(heal.count, privacy: .public) alarms missing from AlarmKit")
        }
        let byID = Dictionary(uniqueKeysWithValues: alarms.map { ($0.id, $0) })
        await notifications.cancelAllAlarmNotifications()
        for id in plan.cancel {
            alarmKit.cancel(id: id)
            for companion in SpokenTimeFamily.companions(of: id) {
                alarmKit.cancel(id: companion)
            }
            alarmKitIDs.remove(id)
            notificationIDs.remove(id)
        }
        var failure: String?
        for id in scheduleIDs {
            guard let alarm = byID[id] else { continue }
            let attempt = await alarmKit.schedule(alarm, customSounds: customSounds, soundOverride: nil)
            let delivery = AlarmDeliveryPolicy.decide(
                permission: attempt.permission,
                alarmKitAvailable: true,
                namedSoundError: attempt.namedSoundError,
                defaultSoundError: attempt.defaultSoundError
            )
            switch delivery {
            case .alarmKit, .alarmKitSystemSound:
                alarmKitIDs.insert(id)
                notificationIDs.remove(id)
                alarmLog.info("catalog schedule succeeded for \(id.uuidString, privacy: .public) sound \(attempt.scheduledSound ?? "system", privacy: .public)")
                AlarmScheduleLog.append("catalog \(attempt.scheduledSound ?? "system") held for \(id.uuidString)")
                if alarmKit.scheduledIDs()?.contains(id) == false {
                    AlarmScheduleLog.append("catalog call returned but \(id.uuidString) is not in AlarmKit")
                }
            case .notificationFallback:
                alarmKitIDs.remove(id)
                notificationIDs.insert(id)
                await notifications.schedule(alarm, customSounds: customSounds, soundOverride: nil)
            case .blocked(let message):
                alarmKitIDs.remove(id)
                notificationIDs.remove(id)
                alarmLog.error("AlarmKit schedule blocked: \(message, privacy: .public)")
                if failure == nil { failure = message }
            }
        }
        lastSynced = alarms
        return failure
    }

    func stop(id: UUID) async {
        alarmKit.cancelChain(of: id, stopParent: true)
        await notifications.cancel(id: SpokenTimeFamily.parent(of: id) ?? id)
    }

    func snooze(_ alarm: Alarm, customSounds: [CustomSound]) async {
        if alarmKitIDs.contains(alarm.id) {
            alarmKit.snooze(id: alarm.id)
        } else if notificationIDs.contains(alarm.id) {
            await notifications.scheduleSnooze(alarm, customSounds: customSounds)
        }
    }

    func alertingIDs() -> Set<UUID>? {
        guard let ids = alarmKit.alertingIDs() else { return nil }
        return Set(ids.map { SpokenTimeFamily.parent(of: $0) ?? $0 })
    }

    func scheduledAlarmInfo() -> [ScheduledAlarmInfo] {
        alarmKit.scheduledDescriptions()
    }

    func scheduledIDs() -> Set<UUID>? {
        alarmKit.scheduledIDs()
    }

    /// After Stop, put a repeating alarm back on its next occurrence, or remove a one-shot that was registered again.
    func correctAfterStop(_ alarm: Alarm) async {
        _ = await alarmKit.schedule(alarm, customSounds: lastCustomSounds)
    }

    func cancelPrimary(_ id: UUID) {
        alarmKit.stop(id: id)
        alarmKit.cancel(id: id)
    }

    func countingDownIDs() -> Set<UUID>? {
        alarmKit.countingDownIDs()
    }

    func observeAlerting(_ onChange: @escaping @MainActor (Set<UUID>, Set<UUID>) -> Void) async {
        var previous: Set<UUID> = []
        await alarmKit.observe { alerting, countingDown, rawAlerting, rawCountdown in
            let started = rawAlerting.subtracting(previous)
            let ended = previous.subtracting(rawAlerting)
            previous = rawAlerting
            _ = started
            for id in ended {
                self.cancelLeftoverRepeats(id)
            }
            onChange(alerting, countingDown)
        }
    }

    /// Older builds left extra AlarmKit ids. Stop removes them without cancelling the alarm that just finished.
    private func cancelLeftoverRepeats(_ id: UUID) {
        let parent = SpokenTimeFamily.parent(of: id) ?? id
        alarmKit.cancelChain(of: parent, stopParent: false)
    }
}

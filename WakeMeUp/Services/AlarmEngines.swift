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
        overrideDuration: TimeInterval? = nil
    ) async -> AlarmKitAttempt {
        let permission = await requestAccess()
        guard permission == .authorized else {
            alarmLog.error("AlarmKit schedule skipped; authorization is \(String(describing: permission), privacy: .public)")
            return AlarmKitAttempt(permission: permission, namedSoundError: nil, defaultSoundError: nil)
        }
        cancel(id: alarm.id)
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
                try await submit(alarm, sound: .named(name))
                alarmLog.info("Scheduled AlarmKit alarm \(alarm.id.uuidString, privacy: .public) with \(name, privacy: .public)")
                return AlarmKitAttempt(permission: .authorized, namedSoundError: nil, defaultSoundError: nil)
            } catch {
                let namedError = error.localizedDescription
                alarmLog.error("AlarmKit sound \(name, privacy: .public) failed: \(namedError, privacy: .public)")
                return await scheduleSystemSound(alarm, namedError: namedError)
            }
        case .systemDefault:
            let namedError = "No alarm file named \(filename) in the app bundle or Library/Sounds."
            alarmLog.error("\(namedError, privacy: .public)")
            return await scheduleSystemSound(alarm, namedError: namedError)
        }
    }

    private func scheduleSystemSound(
        _ alarm: Alarm,
        namedError: String
    ) async -> AlarmKitAttempt {
        do {
            try await submit(alarm, sound: .default)
            alarmLog.info("Scheduled AlarmKit alarm \(alarm.id.uuidString, privacy: .public) with the system sound")
            return AlarmKitAttempt(permission: .authorized, namedSoundError: namedError, defaultSoundError: nil)
        } catch {
            let message = error.localizedDescription
            alarmLog.error("AlarmKit system sound failed: \(message, privacy: .public)")
            return AlarmKitAttempt(permission: .authorized, namedSoundError: namedError, defaultSoundError: message)
        }
    }

    private func submit(
        _ alarm: Alarm,
        sound: AlertConfiguration.AlertSound
    ) async throws {
        let configuration = makeConfiguration(for: alarm, sound: sound)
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

    func stop(id: UUID) {
        try? manager.stop(id: id)
    }

    /// Removes every 5-minute repeat for this occurrence, including ids the app has forgotten.
    func cancelChain(of id: UUID, stopParent: Bool) {
        let parent = SpokenTimeFamily.parent(of: id) ?? id
        if stopParent {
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
        AskTimePause.clear(parent)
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
        sound: AlertConfiguration.AlertSound
    ) -> AlarmManager.AlarmConfiguration<WakeMeUpAlarmMetadata> {
        let title = alarm.label.isEmpty ? String(localized: "alarm.defaultLabel") : alarm.label
        let localizedTitle = LocalizedStringResource(stringLiteral: title)
        let speakTime = SpeakTimeSetting.isEnabled(in: .standard) && !LaunchConfiguration.seedDemo
        let wantsSong = alarm.songLink != nil && !speakTime
        let secondaryBehavior: AlarmPresentation.Alert.SecondaryButtonBehavior? = {
            if speakTime || wantsSong { return .custom }
            if alarm.snoozeEnabled { return .countdown }
            return nil
        }()
        let secondaryButton: AlarmButton? = {
            guard let secondaryBehavior else { return nil }
            if speakTime {
                return AlarmButton(
                    text: LocalizedStringResource(stringLiteral: String(localized: "ringing.askTime")),
                    textColor: .white,
                    systemImageName: "speaker.wave.2"
                )
            }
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
        let presentation: AlarmPresentation
        let countdown: SystemAlarm.CountdownDuration?
        if let lead = alarm.countdownLead, lead > 0 {
            let countdownUI = AlarmPresentation.Countdown(title: localizedTitle, pauseButton: nil)
            presentation = AlarmPresentation(alert: alert, countdown: countdownUI, paused: paused)
            countdown = SystemAlarm.CountdownDuration(preAlert: lead, postAlert: nil)
        } else if alarm.snoozeEnabled && !speakTime {
            let countdownUI = AlarmPresentation.Countdown(title: localizedTitle, pauseButton: nil)
            presentation = AlarmPresentation(alert: alert, countdown: countdownUI, paused: paused)
            countdown = SystemAlarm.CountdownDuration(preAlert: nil, postAlert: TimeInterval(alarm.snoozeMinutes * 60))
        } else {
            presentation = AlarmPresentation(alert: alert, paused: paused)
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
            if speakTime { return AskTimeIntent(alarmID: alarm.id.uuidString) }
            guard let link = alarm.songLink else { return nil }
            return PlaySongIntent(alarmID: alarm.id.uuidString, songURL: link.url.absoluteString)
        }()
        return AlarmManager.AlarmConfiguration(
            countdownDuration: countdown,
            schedule: systemSchedule(for: alarm),
            attributes: attributes,
            stopIntent: SpeakTimeOnStopIntent(alarmID: alarm.id.uuidString),
            secondaryIntent: intent,
            sound: sound
        )
    }

    private func systemSchedule(for alarm: Alarm) -> SystemAlarm.Schedule {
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
    private var ringStarted: [UUID: Date] = [:]
    private var ringWindows: [UUID: Task<Void, Never>] = [:]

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
        _ = speakTime
        let includeRepeats = !LaunchConfiguration.seedDemo
        var keep = AlarmKitRoster.keep(
            alarms: alarms,
            extras: standaloneIDs,
            suppressedUntil: RepeatSuppression.load(),
            includeRepeats: includeRepeats,
            now: .now,
            calendar: .current
        )
        keep.formUnion(AskTimePause.identifiers())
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
        if let directory = try? SoundFiles.librarySoundsDirectory() {
            SpokenTimeAudio.removeStale(in: directory, keeping: [])
        }
        var family: [UUID: [UUID]] = [:]
        let suppressed = RepeatSuppression.load()
        if includeRepeats {
            for alarm in alarms where alarm.isEnabled {
                guard let pending = RepeatFollowUp.pending(
                    alarm: alarm,
                    suppressedUntil: suppressed[alarm.id],
                    now: .now,
                    calendar: .current
                ), keep.contains(pending.id) else { continue }
                let copy = RepeatFollowUp.alarm(pending, basedOn: alarm)
                _ = await alarmKit.schedule(copy, customSounds: customSounds, soundOverride: nil)
                RepeatFollowUpPlan.save(parent: alarm.id, fire: pending.fire)
                family[alarm.id] = [pending.id]
            }
        }
        SpokenTimeFamily.save(family)
        await applyQuietRing(alarms.filter(\.isEnabled), customSounds: customSounds)
        return failure
    }

    /// The catalog tone is already scheduled. A quiet file is attempted only after that, and only
    /// when it passes the size and format checks. A rejected file schedules the catalog tone again.
    private func applyQuietRing(_ alarms: [Alarm], customSounds: [CustomSound]) async {
        guard QuietRingSetting.isEnabled(in: .standard), !LaunchConfiguration.seedDemo else {
            QuietRingLog.record(QuietRingPlan.status(fallback: "catalog", scheduled: "catalog", detail: "experiment off"))
            return
        }
        var notes: [String] = []
        for alarm in alarms {
            let fallback = SoundFiles.alarmKitName(for: alarm.soundID, customSounds: customSounds)
            let report = await QuietRingBuilder.prepare(alarmKitName: fallback)
            let steps = QuietRingPlan.steps(experimentOn: true, report: report)
            guard let name = steps.compactMap({ step -> String? in
                if case let .quietFile(name) = step { return name }
                return nil
            }).first, let report else {
                notes.append(QuietRingPlan.status(fallback: fallback, scheduled: fallback, detail: "quiet file not used"))
                continue
            }
            let attempt = await alarmKit.schedule(
                alarm,
                customSounds: customSounds,
                soundOverride: name,
                overrideDuration: report.duration
            )
            let accepted = attempt.permission == .authorized && attempt.namedSoundError == nil
            if QuietRingPlan.afterQuietAttempt(namedSoundAccepted: accepted) != nil {
                _ = await alarmKit.schedule(alarm, customSounds: customSounds, soundOverride: nil)
                notes.append(QuietRingPlan.status(
                    fallback: fallback,
                    scheduled: fallback,
                    detail: "quiet file rejected (\(attempt.namedSoundError ?? "unknown"))"
                ))
            } else {
                notes.append(QuietRingPlan.status(
                    fallback: fallback,
                    scheduled: name,
                    detail: String(format: "quiet file %.0fs %.1fKB", report.duration, Double(report.byteCount) / 1024)
                ))
            }
        }
        let text = notes.joined(separator: "\n")
        QuietRingLog.record(text)
        alarmLog.error("quiet ring \(text, privacy: .public)")
    }

    /// Puts every enabled alarm on AlarmKit with its normal tone before any speech is rendered.
    private func schedulePrimaries(_ alarms: [Alarm], customSounds: [CustomSound]) async -> String? {
        let plan = AlarmSyncPlan.make(previous: lastSynced, current: alarms)
        let present = alarmKit.scheduledIDs()
        let heal = AlarmPresence.missing(enabled: alarms.filter(\.isEnabled).map(\.id), present: present)
        let scheduleIDs = AlarmScheduleHeal.ids(changed: plan.schedule, missing: heal)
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
            if AskTimePause.contains(id) { continue }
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
                alarmLog.info("scheduled \(id.uuidString, privacy: .public) with its tone")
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

    func countingDownIDs() -> Set<UUID>? {
        alarmKit.countingDownIDs()
    }

    func observeAlerting(_ onChange: @escaping @MainActor (Set<UUID>, Set<UUID>) -> Void) async {
        var previous: Set<UUID> = []
        await alarmKit.observe { alerting, countingDown, rawAlerting, rawCountdown in
            let started = rawAlerting.subtracting(previous)
            let ended = previous.subtracting(rawAlerting)
            previous = rawAlerting
            for id in started {
                self.noteRingStarted(id)
            }
            for id in ended {
                let countdown = rawCountdown.contains(id)
                self.noteRingEnded(id, enteredCountdown: countdown)
            }
            onChange(alerting, countingDown)
        }
    }

    private func noteRingStarted(_ id: UUID) {
        ringStarted[id] = .now
        ringWindows[id]?.cancel()
        ringWindows[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(RepeatFollowUp.ringSeconds))
            guard !Task.isCancelled else { return }
            await self?.finishRingWindow(id)
        }
        let parent = SpokenTimeFamily.parent(of: id) ?? id
        if id == parent {
            Task { await self.scheduleSafetyFollowUp(parent: parent) }
        }
    }

    private func noteRingEnded(_ id: UUID, enteredCountdown: Bool) {
        let started = ringStarted.removeValue(forKey: id) ?? .now
        ringWindows[id]?.cancel()
        ringWindows[id] = nil
        let elapsed = Date().timeIntervalSince(started)
        let ending = RepeatFollowUp.ending(elapsed: elapsed, enteredCountdown: enteredCountdown)
        let parent = SpokenTimeFamily.parent(of: id) ?? id
        if AskTimePause.contains(parent) {
            return
        }
        switch ending {
        case .userStopped:
            alarmKit.cancelChain(of: parent, stopParent: false)
        case .snoozed:
            alarmKit.cancel(id: RepeatFollowUp.id(parent: parent))
        case .timedOut:
            if id == RepeatFollowUp.id(parent: parent) {
                Task { await self.scheduleNextFollowUp(parent: parent) }
            }
        }
    }

    private func finishRingWindow(_ id: UUID) async {
        let parent = SpokenTimeFamily.parent(of: id) ?? id
        guard RepeatSuppression.load()[parent] == nil else { return }
        guard !AskTimePause.contains(parent) else { return }
        alarmKit.stop(id: id)
    }

    func pauseForTime(id: UUID) {
        let parent = SpokenTimeFamily.parent(of: id) ?? id
        AskTimePause.mark(parent)
        alarmKit.pause(id: id)
        if parent != id {
            alarmKit.pause(id: parent)
        }
    }

    /// One pending alarm, six minutes after this ring starts (one minute of ringing, then five minutes).
    private func scheduleSafetyFollowUp(parent: UUID) async {
        guard RepeatSuppression.load()[parent] == nil else { return }
        guard let alarm = lastSynced.first(where: { $0.id == parent }), alarm.isEnabled else { return }
        let fire = Date().addingTimeInterval(RepeatFollowUp.delay)
        let pending = (id: RepeatFollowUp.id(parent: parent), fire: fire)
        let copy = RepeatFollowUp.alarm(pending, basedOn: alarm)
        _ = await alarmKit.schedule(copy, customSounds: lastCustomSounds, soundOverride: nil)
        RepeatFollowUpPlan.save(parent: parent, fire: fire)
        var family = SpokenTimeFamily.load()
        family[parent] = [pending.id]
        SpokenTimeFamily.save(family)
    }

    private func scheduleNextFollowUp(parent: UUID) async {
        guard RepeatSuppression.load()[parent] == nil else { return }
        guard let alarm = lastSynced.first(where: { $0.id == parent }), alarm.isEnabled else { return }
        let fire = Date().addingTimeInterval(TimeInterval(RepeatFollowUp.laterMinutes * 60))
        let pending = (id: RepeatFollowUp.id(parent: parent), fire: fire)
        let copy = RepeatFollowUp.alarm(pending, basedOn: alarm)
        _ = await alarmKit.schedule(copy, customSounds: lastCustomSounds, soundOverride: nil)
        RepeatFollowUpPlan.save(parent: parent, fire: fire)
        var family = SpokenTimeFamily.load()
        family[parent] = [pending.id]
        SpokenTimeFamily.save(family)
    }
}

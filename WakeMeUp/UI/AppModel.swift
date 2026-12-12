import CloudKit
import Foundation
import Network
import Observation
import os
import UIKit
import UserNotifications

let remoteLog = Logger(subsystem: "com.grandelevas.wakemeup", category: "RemoteSync")

struct UserFacingError: Equatable {
    var summary: String
    var detail: String
}

enum AppTab: Hashable {
    case nap
    case alarms
    case sharing
    case calendar
    case achievements
}

@MainActor
enum AppRuntime {
    static var model: AppModel?
    private static var pendingShare: CKShare.Metadata?

    private static var pendingURL: URL?

    static func acceptWhenReady(_ metadata: CKShare.Metadata) async {
        pendingShare = metadata
        await model?.acceptPendingShare()
    }

    static func acceptURLWhenReady(_ url: URL) async {
        guard InviteLinkPolicy.isCloudShare(url) else { return }
        if let model {
            await model.acceptShareLink(url)
        } else {
            pendingURL = url
        }
    }

    static func takePendingShare() -> CKShare.Metadata? {
        let metadata = pendingShare
        pendingShare = nil
        return metadata
    }

    static func takePendingURL() -> URL? {
        let url = pendingURL
        pendingURL = nil
        return url
    }
}

@MainActor
@Observable
final class AppModel {
    private(set) var snapshot: LibrarySnapshot
    var editor: AlarmDraft?
    /// True while the camera is up, so a sheet dismissal cannot throw the draft away.
    var videoCaptureActive = false
    /// Video file to play after the user taps the recorded-message notification.
    var playingVideoFileID: String?
    /// When set, saving the editor sends the alarm to this grant instead of storing it locally.
    var editorRecipientGrantID: UUID?
    /// When set, saving the editor sends the alarm to every member of this friend group.
    var editorFriendGroupID: UUID?
    /// When set, saving the editor updates this sent alarm instead of creating a local one.
    var editingSentCommandID: UUID?
    /// Sent rows whose resend is still writing, so the tile cannot be tapped twice.
    var resendingSentCommandIDs: Set<UUID> = []
    var ringingAlarmID: UUID?
    private var heldRingingAlarm: Alarm?
    /// In-app snooze, recorded before AlarmKit reports the countdown.
    private var snoozedVideoAlarmIDs: Set<UUID> = []
    /// Stops a second notice when both the stop button and AlarmKit report the same dismiss.
    private var deliveredVideoNoticeAlarms: Set<UUID> = []
    var showGroups = false
    var selectedTab: AppTab = .alarms
    var authorization: AlarmAccessState = .unknown
    var notificationAllowed = false
    var scheduleFailure: String?
    var presentedError: UserFacingError?
    var statusNotice: String?
    var statusNoticeTitle: String?
    /// Grants whose shared zone was missing on the last refresh or send.
    var unreachableGrantIDs: Set<UUID> = []
    var shareURL: URL?
    var shareMessage = ""
    var shareStatus: String?
    var needsOwnName = false
    var friendDraftName = ""
    var remoteLabel = ""
    var remoteHour = 7
    var remoteMinute = 0
    let suppressPermissionBanner: Bool

    private let store: LibraryStore
    private let coordinator: AlarmCoordinator
    private let cloudKit: CloudKitSharingClient?
    private let ownNames = OwnNameStore(
        local: UserDefaultsStringStore(defaults: .standard),
        cloud: UbiquitousStringStore(store: .default)
    )
    private var started = false
    private var applyingCloud = false
    private var personalRevisions = PersonalRevisions.load(from: .standard)
    private(set) var alarmHistory = AlarmHistoryLog.load(from: .standard)
    private var personalPush: Task<Void, Never>?
    private var refreshing = false
    /// A refresh that starts while one is already running must not be dropped.
    private var refreshAgain = false
    private var pathMonitor: NWPathMonitor?
    private var acceptingReturn = false
    /// Grants whose commands already on the server must not become alarms.
    private var grantsToSeal: Set<UUID> = []
    private var heldShare: CKShare.Metadata?
    private var heldURL: URL?
    private var wakeCheck: Task<Void, Never>?
    private var publishingWake = false
    private var wakePublishAgain = false
    private var acceptingOffers: Set<UUID> = []
    private var protectedDataObserver: NSObjectProtocol?
    /// What the last orphan-ringtone scan did. Diagnostyka prints this.
    private var recoveryActions: [String] = []

    var ownName: String {
        let stored = ownNames.load()
        if let name = PersonName.nonempty(stored) { return name }
        return PersonName.nonempty(snapshot.profile.displayName) ?? ""
    }

    var library: AlarmLibrary { snapshot.library }
    var usesCloudKit: Bool { cloudKit != nil }

    /// Release and TestFlight never show the on-device friend. Debug builds use it only until CloudKit is on.
    var showsSimulatedPreview: Bool {
        #if DEBUG
        cloudKit == nil
        #else
        false
        #endif
    }
    var profile: Participant { snapshot.profile }
    var simulatedFriend: Participant? { snapshot.simulatedFriend }
    var grants: [ShareGrant] { snapshot.permissions.grants }
    var customSounds: [CustomSound] { snapshot.customSounds }
    var soundOffers: [SharedRingtoneOffer] { snapshot.soundOffers }
    var calendarAlarms: [CalendarAlarm] { snapshot.calendarAlarms }
    var napMinutes: Int = NapSettings.defaultMinutes
    var napSoundID: String = SoundCatalog.defaultID
    var defaultAlarmSoundID: String = SoundCatalog.defaultID
    var speakTime = true
    var restoringFromICloud = false
    var iCloudNotice: String?
    var appearanceRevision = 0
    var defaultSnoozeMinutes: Int = DefaultSnooze.fallback
    /// Local nap timer. The Nap tab reads this directly. It is not an entry in the alarm list.
    var napSession: NapSession?

    var ringingAlarm: Alarm? {
        guard let ringingAlarmID else { return nil }
        if let alarm = snapshot.library.alarm(ringingAlarmID) { return alarm }
        if let calendar = snapshot.calendarAlarms.first(where: { $0.id == ringingAlarmID }) {
            return calendar.alarmForScheduling(now: .now, calendar: .current)
        }
        if heldRingingAlarm?.id == ringingAlarmID { return heldRingingAlarm }
        return nil
    }

    var videoMessageURL: URL? {
        guard let playingVideoFileID else { return nil }
        return VideoFiles.url(id: playingVideoFileID)
    }

    init(store: LibraryStore? = nil, cloudKit explicitCloudKit: CloudKitSharingClient? = nil, screenshot: Bool? = nil) {
        let store = store ?? LibraryStore(url: LibraryStore.applicationSupportURL())
        self.store = store
        napMinutes = NapSettings.minutes(in: .standard)
        napSoundID = NapSettings.soundID(in: .standard)
        defaultAlarmSoundID = DefaultAlarmSound.soundID(in: .standard)
        speakTime = SpeakTimeSetting.isEnabled(in: .standard)
        defaultSnoozeMinutes = DefaultSnooze.minutes(in: .standard)
        napSession = NapSessionStore.load(from: .standard, now: .now)
        let screenshot = screenshot ?? LaunchConfiguration.seedDemo
        suppressPermissionBanner = screenshot
        let loaded = store.load()
        if screenshot && LaunchConfiguration.storeScreenshots {
            DemoMedia.install()
            snapshot = DemoData.storeSnapshot()
        } else if screenshot {
            snapshot = DemoData.make()
        } else {
            switch loaded {
            case .loaded(let library):
                snapshot = library
                restoringFromICloud = PersonalCloudAvailability.shouldBlockForRestore(snapshot: library, demo: false)
            case .missing:
                let empty = LibrarySnapshot.empty(profile: Participant(id: UUID(), displayName: ""))
                snapshot = empty
                restoringFromICloud = PersonalCloudAvailability.shouldBlockForRestore(snapshot: empty, demo: false)
            case .unreadable:
                snapshot = LibrarySnapshot.empty(profile: Participant(id: UUID(), displayName: ""))
                restoringFromICloud = false
            }
        }
        coordinator = AlarmCoordinator()
        if let explicitCloudKit {
            cloudKit = explicitCloudKit
        } else if AppConfig.activatesCloudKit && !screenshot {
            cloudKit = CloudKitSharingClient(containerID: AppConfig.cloudKitContainerID)
        } else {
            cloudKit = nil
        }
        if !screenshot {
            if store.canPersist {
                recoverOrphanRingtones()
                restoreOwnName()
            }
            watchProtectedData()
        }
        AppRuntime.model = self
        Task {
            await acceptPendingShare()
            if let url = AppRuntime.takePendingURL() {
                await acceptShareLink(url)
            }
        }
        friendDraftName = String(localized: "demo.friend")
        remoteLabel = String(localized: "demo.morning")
        switch LaunchConfiguration.screen {
        case .editor:
            editor = DemoData.lovedOneDraft(in: snapshot)
        case .groups:
            showGroups = true
        case .sharing:
            selectedTab = .sharing
        case .ringing:
            ringingAlarmID = DemoData.ringingAlarmID
            heldRingingAlarm = snapshot.library.alarm(DemoData.ringingAlarmID)
        case .nap:
            selectedTab = .nap
            let session = DemoData.napSession()
            napMinutes = session.minutes
            napSession = session
        case .calendar:
            selectedTab = .calendar
        case .achievements:
            selectedTab = .achievements
        case .alarms:
            break
        }
    }

    static func preview() -> AppModel {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wakemeup-preview.json")
        return AppModel(store: LibraryStore(url: url), cloudKit: nil, screenshot: true)
    }

    func start() async {
        guard !started else { return }
        guard !suppressPermissionBanner else {
            started = true
            return
        }
        if !store.canPersist {
            guard reloadSavedLibrary() else { return }
        }
        started = true
        update { $0.permissions.removeUnsharedInvites() }
        dropSelfAuthoredAlarms()
        await removeNapsFromAlarmList()
        retireOneTimeAlarms()
        retireCalendarAlarms()
        if personalRevisions.settingsModifiedAt == .distantPast {
            personalRevisions.note(previous: .empty(profile: snapshot.profile), next: snapshot, now: .now)
            personalRevisions.touchSettings(at: .now)
            personalRevisions.save(to: .standard)
        }
        authorization = coordinator.accessState()
        notificationAllowed = await coordinator.notificationStatus() == .authorized
        if restoringFromICloud {
            await syncPersonalCloud()
            restoringFromICloud = false
        } else {
            Task { await syncPersonalCloud() }
        }
        await reschedule(requestAccess: false)
        await restoreNapAlarm()
        if let ids = coordinator.alertingIDs() {
            applyAlerting(ids, countingDown: coordinator.countingDownIDs())
        }
        if let handoff = LaunchHandoff.consume() {
            presentResolved(handoff.alarmID)
            await UIApplication.shared.open(handoff.songURL)
        }
        watchConnectivity()
        Task { await refreshRemote() }
        Task { await cloudKit?.ensureSilentSubscription() }
        Task { await publishDueWakeReports() }
        await coordinator.observeAlerting { [weak self] ids, countingDown in
            self?.applyAlerting(ids, countingDown: countingDown)
        }
    }

    /// A write that failed offline is sent again as soon as the path is usable.
    private func watchConnectivity() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, !self.snapshot.pendingOutbox.isEmpty else { return }
                await self.refreshRemote()
            }
        }
        monitor.start(queue: DispatchQueue(label: "wakemeup.connectivity"))
    }

    /// Reads AlarmKit again after the app returns from the background and drops repeats that no longer belong.
    func reconcileRingingWithSystem() {
        guard let ids = coordinator.alertingIDs() else { return }
        applyAlerting(ids, countingDown: coordinator.countingDownIDs())
    }

    func reconcileScheduledAlarms() async {
        await reschedule(requestAccess: false)
    }

    func allowAlarms() async {
        authorization = await coordinator.requestAccess()
        notificationAllowed = await coordinator.notificationStatus() == .authorized
        await reschedule(requestAccess: false)
    }

    func addAlarm() {
        editorRecipientGrantID = nil
        editorFriendGroupID = nil
        editingSentCommandID = nil
        editor = .makeNew(snoozeMinutes: defaultSnoozeMinutes, soundID: soundForNewAlarm())
    }

    func edit(_ alarm: Alarm) {
        editorRecipientGrantID = nil
        editorFriendGroupID = nil
        editingSentCommandID = nil
        editor = AlarmDraft(alarm: alarm)
    }

    func closeEditor() {
        editor = nil
        editorRecipientGrantID = nil
        editorFriendGroupID = nil
        editingSentCommandID = nil
    }

    func editSentAlarm(_ sent: SentAlarm) {
        editorRecipientGrantID = nil
        editorFriendGroupID = nil
        editingSentCommandID = sent.commandID
        editor = AlarmDraft(alarm: sent.alarm)
    }

    func editAlarm(forContactGrant grantID: UUID) {
        editingSentCommandID = nil
        editorFriendGroupID = nil
        editorRecipientGrantID = grantID
        editor = .makeNew(snoozeMinutes: defaultSnoozeMinutes, soundID: soundForNewAlarm())
    }

    func editAlarm(forFriendGroup groupID: UUID) {
        editingSentCommandID = nil
        editorRecipientGrantID = nil
        editorFriendGroupID = groupID
        editor = .makeNew(snoozeMinutes: defaultSnoozeMinutes, soundID: soundForNewAlarm())
    }

    func installLocalVoice(_ url: URL) -> String? {
        let stem = url.deletingPathExtension().lastPathComponent
        let name = stem.hasPrefix("voice-") ? stem : "voice-\(UUID().uuidString)"
        guard let sound = try? VoiceFiles.install(from: url, soundID: name) else { return nil }
        update {
            $0.customSounds.removeAll { $0.id == sound.id }
            $0.customSounds.append(sound)
        }
        return sound.id
    }

    func installVideo(from url: URL) async -> String? {
        defer {
            if url.deletingLastPathComponent().lastPathComponent == "Inbox" {
                try? FileManager.default.removeItem(at: url)
            }
        }
        let id = VideoMessagePolicy.makeID()
        do {
            return try await VideoFiles.install(from: url, id: id)
        } catch {
            report(summary: String(localized: "video.unreadable"))
            return nil
        }
    }

    func removeVideo(_ id: String) {
        VideoFiles.remove(id: id)
    }

    func removeLocalVoice(_ soundID: String) {
        let filename = snapshot.customSounds.first { $0.id == soundID }?.filename
        update { $0.customSounds.removeAll { $0.id == soundID } }
        if let filename {
            VoiceFiles.remove(relativeFilename: filename)
        }
    }

    func save(draft: AlarmDraft) {
        guard let alarm = draft.makeAlarm() else {
            report(summary: String(localized: "song.invalid"))
            return
        }
        let recipient = editorRecipientGrantID
        let friendGroupID = editorFriendGroupID
        let sentCommandID = editingSentCommandID
        editor = nil
        editorRecipientGrantID = nil
        editorFriendGroupID = nil
        editingSentCommandID = nil
        if let sentCommandID {
            updateSentAlarm(commandID: sentCommandID, to: alarm)
            return
        }
        if let friendGroupID {
            let voice = voiceFile(for: alarm.soundID)
            Task { await sendPreparedToFriendGroup(id: friendGroupID, alarm: alarm, voiceFile: voice) }
            return
        }
        if let recipient {
            let voice = voiceFile(for: alarm.soundID)
            Task { await sendToPhone(grantID: recipient, immediately: false, voiceFile: voice, prepared: alarm) }
            return
        }
        update { $0.library.upsert(alarm) }
        Task { await reschedule(requestAccess: true) }
    }

    private func voiceFile(for soundID: String) -> URL? {
        guard soundID.hasPrefix("voice-") else { return nil }
        return SoundFiles.previewURL(for: soundID, customSounds: snapshot.customSounds)
    }

    func delete(alarmID: UUID) {
        if napSession?.id == alarmID || NapSettings.activeAlarmID(in: .standard) == alarmID {
            clearNapSession()
        }
        update { $0.library.delete(id: alarmID) }
        Task { await reschedule(requestAccess: false) }
    }

    func setNapMinutes(_ minutes: Int) {
        let clamped = NapSettings.clamped(minutes)
        napMinutes = clamped
        NapSettings.setMinutes(clamped, in: .standard)
        notePersonalSettingsChanged()
    }

    func setDefaultSnoozeMinutes(_ minutes: Int) {
        let clamped = DefaultSnooze.clamped(minutes)
        defaultSnoozeMinutes = clamped
        DefaultSnooze.setMinutes(clamped, in: .standard)
        notePersonalSettingsChanged()
    }

    func setNapSoundID(_ id: String) {
        let sound = id.isEmpty ? SoundCatalog.defaultID : id
        napSoundID = sound
        NapSettings.setSoundID(sound, in: .standard)
        notePersonalSettingsChanged()
    }

    func setSpeakTime(_ enabled: Bool) {
        speakTime = enabled
        SpeakTimeSetting.setEnabled(enabled, in: .standard)
        notePersonalSettingsChanged()
        coordinator.markDirty()
        Task { await reschedule(requestAccess: false) }
    }

    func diagnosticsReport() -> String {
        let sounds = snapshot.customSounds
        let alarms = AlarmDiagnosticsText.make(
            alarms: snapshot.library.alarms,
            kit: coordinator.scheduledAlarmInfo(),
            soundName: { alarm in
                AlarmScheduleMemory.sound(for: alarm.id)
                    ?? SoundFiles.alarmKitName(for: alarm.soundID, customSounds: sounds)
            },
            log: AlarmScheduleLog.lines()
        )
        return alarms + "\n\n" + soundLibraryReport()
    }

    private func soundLibraryReport() -> String {
        let sounds = snapshot.customSounds
        let deleted = snapshot.deletedSoundIDs
        let fallback = String(localized: "sound.recovered")
        guard let directory = try? SoundFiles.librarySoundsDirectory() else {
            return SoundLibraryReport.text(
                files: [],
                notes: [],
                sounds: sounds,
                deletedIDs: deleted,
                defaultSoundID: defaultAlarmSoundID,
                recoveryActions: ["Library/Sounds could not be opened"] + recoveryActions
            )
        }
        let names = PersonalSoundFiles.filenames(in: directory).sorted()
        let files = names.map { name in
            (name, VoiceFileCheck.byteCount(at: directory.appendingPathComponent(name)))
        }
        let stored = RingtoneNames.loadAll(in: directory)
        let plan = OrphanRingtoneRecovery.plan(
            filenames: names,
            existing: sounds,
            deletedIDs: deleted,
            recoveredName: fallback,
            storedNames: stored
        )
        return SoundLibraryReport.text(
            files: files,
            notes: plan.notes,
            sounds: sounds,
            deletedIDs: deleted,
            defaultSoundID: defaultAlarmSoundID,
            recoveryActions: recoveryActions,
            storedNames: stored
        )
    }

    func setDefaultAlarmSoundID(_ id: String) {
        let resolved = DefaultAlarmSound.resolved(id, availableCustomIDs: Set(snapshot.customSounds.map(\.id)))
        defaultAlarmSoundID = resolved
        DefaultAlarmSound.setSoundID(resolved, in: .standard)
        notePersonalSettingsChanged()
    }

    /// Reads Settings again. A value remembered at launch is not used for a new alarm.
    func soundForNewAlarm() -> String {
        let ids = Set(snapshot.customSounds.map(\.id))
        let stored = DefaultAlarmSound.soundID(in: .standard)
        let resolved = DefaultAlarmSound.resolved(stored, availableCustomIDs: ids)
        defaultAlarmSoundID = resolved
        if DefaultAlarmSound.persists(resolved, replacing: stored) {
            DefaultAlarmSound.setSoundID(resolved, in: .standard)
            notePersonalSettingsChanged()
        }
        return resolved
    }

    var activeNapFireDate: Date? {
        guard let napSession, napSession.isRunning(at: .now) else { return nil }
        return napSession.fireAt
    }

    @discardableResult
    func startNap(now: Date = .now) async -> String? {
        if let previous = napSession {
            await coordinator.cancelStandalone(id: previous.id)
        }
        let session = NapSession.make(minutes: napMinutes, soundID: napSoundID, now: now)
        napSession = session
        NapSessionStore.save(session, to: .standard)
        NapSettings.setActiveAlarmID(nil, in: .standard)
        await removeNapsFromAlarmList()
        await reschedule(requestAccess: true)
        if let failure = await coordinator.scheduleStandalone(session.alarm(), customSounds: snapshot.customSounds) {
            scheduleFailure = failure
            return NapFailure.message(authorization: authorization, scheduleFailure: failure) ?? failure
        }
        if let message = NapFailure.message(authorization: authorization, scheduleFailure: nil) {
            scheduleFailure = message
            return message
        }
        scheduleFailure = nil
        return nil
    }

    func cancelNap() async {
        let id = napSession?.id
        clearNapSession()
        if let id {
            await coordinator.cancelStandalone(id: id)
        }
    }

    private func clearNapSession() {
        napSession = nil
        NapSessionStore.save(nil, to: .standard)
        NapSettings.setActiveAlarmID(nil, in: .standard)
    }

    private func removeNapsFromAlarmList() async {
        let legacyID = NapSettings.activeAlarmID(in: .standard)
        let cancelIDs = NapListCleanup.idsToCancel(
            in: snapshot.library.alarms,
            sessionID: napSession?.id,
            legacyID: legacyID
        )
        let cleaned = NapListCleanup.removing(from: snapshot.library.alarms, sessionID: napSession?.id)
        if cleaned != snapshot.library.alarms {
            update { $0.library.alarms = cleaned }
        }
        for id in cancelIDs {
            await coordinator.cancelStandalone(id: id)
        }
    }

    private func restoreNapAlarm() async {
        guard let napSession, napSession.isRunning(at: .now) else { return }
        if let failure = await coordinator.scheduleStandalone(napSession.alarm(), customSounds: snapshot.customSounds) {
            scheduleFailure = failure
        }
    }

    func addSpokenAlarm(at date: Date) async {
        let alarm = SpokenAlarm.make(at: date, snoozeMinutes: defaultSnoozeMinutes, soundID: soundForNewAlarm())
        update { $0.library.upsert(alarm) }
        await reschedule(requestAccess: true)
    }

    @discardableResult
    func wakeContact(named name: String) async -> Bool {
        let contacts = ContactRoster.contacts(profileID: snapshot.profile.id, grants: snapshot.permissions.grants)
        guard let contact = SpokenContactMatch.match(name: name, contacts: contacts),
              let grantID = contact.wakeGrantID else { return false }
        await sendToPhone(grantID: grantID, immediately: true)
        return true
    }

    func saveCalendarAlarm(_ alarm: CalendarAlarm) {
        update {
            if let index = $0.calendarAlarms.firstIndex(where: { $0.id == alarm.id }) {
                $0.calendarAlarms[index] = alarm
            } else {
                $0.calendarAlarms.append(alarm)
            }
        }
        Task { await reschedule(requestAccess: true) }
    }

    func deleteCalendarAlarm(_ id: UUID) {
        update { $0.calendarAlarms.removeAll { $0.id == id } }
        Task { await reschedule(requestAccess: false) }
    }

    func toggle(alarmID: UUID) {
        guard let alarm = snapshot.library.alarm(alarmID) else { return }
        let turningOn = !alarm.isEnabled
        update {
            $0.library.setEnabled(turningOn, alarmID: alarmID)
            if turningOn, let current = $0.library.alarm(alarmID) {
                $0.library.upsert(OneTimeAlarmExpiry.armed(current, now: .now, calendar: .current))
            }
        }
        Task { await reschedule(requestAccess: true) }
    }

    func toggle(groupID: UUID) {
        guard let group = snapshot.library.group(groupID) else { return }
        update { $0.library.setGroupEnabled(!group.isEnabled, groupID: groupID) }
        Task { await reschedule(requestAccess: true) }
    }

    func renameAlarm(_ alarmID: UUID, to label: String) {
        update { $0.library.rename(alarmID: alarmID, to: label) }
        Task { await reschedule(requestAccess: false) }
    }

    func renameCustomSound(_ soundID: String, to name: String) {
        update {
            guard let sounds = SoundLibraryEdit.renamed($0.customSounds, id: soundID, to: name) else { return }
            $0.customSounds = sounds
        }
        guard let sound = snapshot.customSounds.first(where: { $0.id == soundID }),
              let directory = try? SoundFiles.librarySoundsDirectory() else { return }
        let existing = RingtoneNames.load(soundID: soundID, in: directory)
        guard let record = RingtoneNames.recording(
            existing: existing,
            displayName: sound.displayName,
            sourceFileName: sound.sourceFileName
        ) else { return }
        RingtoneNames.save(record, soundID: soundID, in: directory)
        if sound.sourceFileName != record.sourceName {
            update { snapshot in
                guard let index = snapshot.customSounds.firstIndex(where: { $0.id == soundID }) else { return }
                snapshot.customSounds[index].sourceFileName = record.sourceName
            }
        }
    }

    func deleteCustomSound(_ soundID: String) {
        let filename = snapshot.customSounds.first { $0.id == soundID }?.filename
        guard snapshot.customSounds.contains(where: { $0.id == soundID }) else { return }
        update {
            $0.customSounds = SoundLibraryEdit.removed($0.customSounds, id: soundID)
            if !$0.deletedSoundIDs.contains(where: { $0.caseInsensitiveCompare(soundID) == .orderedSame }) {
                $0.deletedSoundIDs.append(soundID)
            }
            $0.library.alarms = SoundLibraryEdit.clearing(soundID, in: $0.library.alarms)
            for index in $0.sentAlarms.indices where $0.sentAlarms[index].alarm.soundID == soundID {
                $0.sentAlarms[index].alarm.soundID = SoundCatalog.defaultID
            }
        }
        if DefaultAlarmSound.libraryID(defaultAlarmSoundID, availableCustomIDs: [soundID]) != nil {
            setDefaultAlarmSoundID(SoundCatalog.defaultID)
        }
        if let filename {
            VoiceFiles.remove(relativeFilename: filename)
        }
        if let directory = try? SoundFiles.librarySoundsDirectory() {
            RingtoneNames.remove(soundID: soundID, in: directory)
        }
        Task { await reschedule(requestAccess: false) }
    }

    func applyBulk(_ patch: BulkAlarmPatch, to alarmIDs: Set<UUID>) {
        guard !alarmIDs.isEmpty else { return }
        update { $0.library.apply(patch, to: alarmIDs) }
        Task { await reschedule(requestAccess: true) }
    }

    /// Puts back the saved time, repeat days, date, on/off, sound, name, and group. Newer alarms stay.
    func restoreAlarmHistory(id: UUID) {
        guard let version = alarmHistory.versions.first(where: { $0.id == id }) else { return }
        update { snapshot in
            snapshot.library.alarms = AlarmHistoryRestore.plan(
                version: version,
                alarms: snapshot.library.alarms,
                groups: snapshot.library.groups,
                calendar: .current
            ).alarms
        }
        Task { await reschedule(requestAccess: true) }
    }

    /// Saves the current own alarms as the one manual copy, or replaces that copy on a later tap.
    func saveManualAlarmHistory() {
        guard store.canPersist else { return }
        let updated = AlarmHistoryLog.savingManual(
            alarms: snapshot.library.alarms,
            into: alarmHistory,
            at: .now,
            calendar: .current
        )
        guard updated != alarmHistory else { return }
        alarmHistory = updated
        alarmHistory.save(to: .standard)
        guard !applyingCloud else { return }
        schedulePersonalPush()
    }

    func setCollaborationPaused(_ paused: Bool, for contact: SharingContact) async {
        let now = Date()
        let actor = snapshot.profile.id
        let ids = [contact.hostedGrantID, contact.wakeGrantID].compactMap { $0 }
        var written: [ShareGrant] = []
        update { snapshot in
            for id in ids {
                guard let grant = snapshot.permissions.grant(id: id) else { continue }
                let updated = CollaborationPauseLedger.recording(paused: paused, at: now, by: actor, on: grant)
                snapshot.permissions.replace(updated)
                written.append(updated)
            }
        }
        if let cloudKit {
            for grant in written where grant.cloudKitRootRecordName != nil {
                let asOwner = grant.owner.id == actor
                try? await cloudKit.setCollaborationPause(paused, at: now, by: actor, on: grant, asOwner: asOwner)
            }
        }
        await reschedule(requestAccess: false)
    }

    func setSound(_ soundID: String, for alarmIDs: Set<UUID>) {
        guard !alarmIDs.isEmpty else { return }
        update { $0.library.setSound(soundID, alarmIDs: alarmIDs) }
        Task { await reschedule(requestAccess: true) }
    }

    func setSound(_ soundID: String, forGroup groupID: UUID) {
        let ids = Set(snapshot.library.alarms(in: groupID).map(\.id))
        setSound(soundID, for: ids)
    }

    func moveGroup(_ sourceID: UUID, before targetID: UUID) {
        update { $0.library.moveGroup(sourceID, before: targetID) }
    }

    func moveGroups(from source: IndexSet, to destination: Int) {
        update { $0.library.moveGroups(from: source, to: destination) }
    }

    func createGroup(name: String, symbol: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update { _ = $0.library.addGroup(name: trimmed, symbol: symbol) }
    }

    func updateGroup(id: UUID, name: String, symbol: String) {
        update { $0.library.updateGroup(id: id, name: name, symbol: symbol) }
    }

    func moveAlarm(_ alarmID: UUID, to groupID: UUID?) {
        let before = snapshot.library.alarm(alarmID)
        update { $0.library.moveAlarm(alarmID, to: groupID) }
        guard snapshot.library.alarm(alarmID) != before else { return }
        Task { await reschedule(requestAccess: true) }
    }

    func deleteGroup(id: UUID) {
        update { $0.library.deleteGroup(id: id) }
        Task { await reschedule(requestAccess: false) }
    }

    func rename(_ name: String) {
        ownNames.save(name)
        let stored = ownNames.load()
        guard let saved = PersonName.nonempty(stored) else { return }
        guard saved != snapshot.profile.displayName else {
            needsOwnName = false
            return
        }
        update { snapshot in
            snapshot.profile.displayName = saved
            for index in snapshot.permissions.grants.indices {
                snapshot.permissions.grants[index] = GrantRefreshMerge.applyingOwnName(
                    saved,
                    to: snapshot.permissions.grants[index],
                    profileID: snapshot.profile.id
                )
            }
        }
        needsOwnName = false
    }

    func commitOwnName() async {
        await pushOwnName()
        await continueHeldAcceptIfNeeded()
        await acceptReturnInvitesIfNeeded()
    }

    func importSound(source: URL, window: TrimWindow, name: String) async -> String? {
        do {
            let directory = try SoundFiles.librarySoundsDirectory()
            let id = UUID().uuidString
            let destination = directory.appendingPathComponent("\(id).caf")
            try await AudioTrimmer.trim(source: source, window: window, destination: destination)
            let record = RingtoneNames.imported(sourceFilename: source.lastPathComponent, chosenDisplayName: name)
            RingtoneNames.save(record, soundID: id, in: directory)
            let sound = CustomSound(
                id: id,
                displayName: record.displayName,
                filename: "\(id).caf",
                sourceFileName: record.sourceName
            )
            update { $0.customSounds = SoundLibraryEdit.appended(sound, to: $0.customSounds) }
            return id
        } catch {
            report(summary: String(localized: "sound.unreadable"))
            return nil
        }
    }

    func addSimulatedFriend() {
        let name = friendDraftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let friend = Participant(id: UUID(), displayName: name)
        update { snapshot in
            snapshot.simulatedFriend = friend
            let invite = snapshot.permissions.createInvite(
                owner: snapshot.profile,
                now: .now,
                code: InviteCode.make(),
                secret: UUID().uuidString
            )
            _ = try? snapshot.permissions.accept(code: invite.inviteCode, grantee: friend, now: .now)
        }
    }

    func ringFromSimulatedFriend(immediately: Bool) {
        guard let friend = snapshot.simulatedFriend else { return }
        do {
            let grant = try snapshot.permissions.authorize(sender: friend.id, recipient: snapshot.profile.id)
            let alarm = Alarm(
                id: UUID(),
                schedule: immediately
                    ? .oneShot(fireAt: Date().addingTimeInterval(3))
                    : .wallClock(hour: remoteHour, minute: remoteMinute, repeatDays: []),
                label: remoteLabel.trimmingCharacters(in: .whitespacesAndNewlines),
                soundID: soundForNewAlarm(),
                snoozeEnabled: true,
                snoozeMinutes: defaultSnoozeMinutes,
                isEnabled: true,
                groupID: nil,
                songLink: nil,
                origin: .local,
                resumeWhenGroupEnables: nil
            )
            var command = RemoteAlarmCommand(
                id: UUID(),
                grantID: grant.id,
                senderID: friend.id,
                recipientID: snapshot.profile.id,
                action: immediately ? .triggerNow : .upsert,
                createdAt: .now,
                alarm: alarm,
                alarmID: alarm.id,
                enabled: true
            )
            command.senderName = PersonName.nonempty(friend.displayName)
            var library = snapshot.library
            try RemoteCommandApplier.apply(command: command, grant: grant, library: &library)
            update { $0.library = library }
            Task { await reschedule(requestAccess: true) }
        } catch {
            report(summary: String(localized: "error.generic"))
        }
    }

    @discardableResult
    func createCloudInvite(inviteeName: String) async -> Bool {
        guard let cloudKit else {
            report(summary: RemoteBackendError.notConfigured.errorDescription ?? String(localized: "error.generic"))
            return false
        }
        guard let label = PersonName.nonempty(inviteeName) else { return false }
        guard let me = await identityForSharing() else {
            needsOwnName = true
            selectedTab = .sharing
            return false
        }
        needsOwnName = false
        var draft = ShareGrant(
            id: UUID(),
            inviteCode: "",
            secret: UUID().uuidString,
            owner: Participant(id: me.id, displayName: me.displayName),
            grantee: nil,
            state: .pending,
            createdAt: .now,
            cloudKitRootRecordName: nil,
            cloudKitZoneName: nil,
            cloudKitOwnerName: nil
        )
        draft.inviteeName = label
        do {
            let (shared, _) = try await cloudKit.createShare(for: draft)
            update {
                $0.permissions.removeUnsharedInvites()
                $0.permissions.replace(shared)
            }
            presentInvite(shared.inviteCode)
            return true
        } catch {
            update { $0.permissions.removeUnsharedInvites() }
            reportCloud(error)
            return false
        }
    }

    func copyInviteLink(grantID: UUID) {
        guard let grant = snapshot.permissions.grant(id: grantID),
              let url = InviteLinkPolicy.url(from: grant.inviteCode) else { return }
        UIPasteboard.general.string = url.absoluteString
    }

    func presentInvite(_ inviteCode: String) {
        guard let url = InviteLinkPolicy.url(from: inviteCode) else { return }
        shareMessage = String(localized: "sharing.inviteMessage")
        shareURL = url
    }

    func acceptPendingShare() async {
        guard let metadata = AppRuntime.takePendingShare() else { return }
        await acceptCloudShare(metadata)
    }

    func acceptCloudShare(_ metadata: CKShare.Metadata) async {
        guard let me = await identityForSharing() else {
            heldShare = metadata
            needsOwnName = true
            selectedTab = .sharing
            return
        }
        needsOwnName = false
        await acceptInvite {
            guard let cloudKit else { throw RemoteBackendError.notConfigured }
            return try await AsyncDeadline.run(seconds: 30) {
                try await cloudKit.accept(metadata: metadata, grantee: me)
            }
        }
    }

    func acceptShareLink(_ url: URL) async {
        guard InviteLinkPolicy.isCloudShare(url) else {
            report(summary: String(localized: "sharing.badLink"))
            return
        }
        guard let me = await identityForSharing() else {
            heldURL = url
            needsOwnName = true
            selectedTab = .sharing
            return
        }
        needsOwnName = false
        await acceptInvite {
            guard let cloudKit else { throw RemoteBackendError.notConfigured }
            return try await AsyncDeadline.run(seconds: 30) {
                try await cloudKit.accept(url: url, grantee: me)
            }
        }
    }

    private func acceptInvite(_ work: () async throws -> ShareGrant) async {
        shareStatus = String(localized: "sharing.accepting")
        selectedTab = .sharing
        defer { shareStatus = nil }
        do {
            let grant = try await work()
            update { $0.permissions.replace(grant) }
            grantsToSeal.insert(grant.id)
            await refreshRemote()
        } catch is AsyncDeadlineError {
            report(summary: String(localized: "sharing.timedOut"))
        } catch is CancellationError {
            return
        } catch {
            reportCloud(error)
        }
    }

    func refreshRemote() async {
        if !store.canPersist {
            guard reloadSavedLibrary() else { return }
        }
        guard let cloudKit else { return }
        if refreshing {
            refreshAgain = true
            remoteLog.error("refresh already running; another pass is queued")
            return
        }
        refreshing = true
        defer {
            refreshing = false
            if refreshAgain {
                refreshAgain = false
                Task { await self.refreshRemote() }
            }
        }
        dropSelfAuthoredAlarms()
        retireOneTimeAlarms()
        retireCalendarAlarms()
        await cloudKit.prepareForRefresh()
        let grants = snapshot.permissions.grants.filter { $0.cloudKitRootRecordName != nil && $0.state != .revoked }
        for grant in grants {
            let asOwner = grant.owner.id == snapshot.profile.id
            let updatedGrant: ShareGrant
            let commands: [RemoteAlarmCommand]
            do {
                (updatedGrant, commands) = try await cloudKit.refresh(grant, asOwner: asOwner)
            } catch {
                if ShareFailureKind.isShareNotFound(error) {
                    update { $0.permissions.grants.removeAll { $0.id == grant.id } }
                } else {
                    unreachableGrantIDs.insert(grant.id)
                }
                continue
            }
            unreachableGrantIDs.remove(grant.id)
            var updated = GrantRefreshMerge.merging(updatedGrant, with: grant)
            updated = GrantRefreshMerge.applyingOwnName(ownNames.load(), to: updated, profileID: snapshot.profile.id)
            var library = snapshot.library
            var applied = snapshot.appliedCommandIDs
            var notices: [String] = []
            if asOwner, let joined = ShareChangeNotice.joinedName(previous: grant, updated: updated) {
                notices.append(String(format: String(localized: "sharing.push.joined"), joined))
            }
            let sealExisting = grantsToSeal.contains(grant.id) || (grant.state != .active && updated.state == .active)
            grantsToSeal.remove(grant.id)
            let decision = RemoteCommandGate.partition(
                commands: commands,
                applied: Set(applied),
                sealExisting: sealExisting
            )
            remoteLog.error("refresh grant \(grant.id.uuidString, privacy: .public) asOwner \(asOwner ? "yes" : "no", privacy: .public) commands \(commands.count, privacy: .public) fresh \(decision.apply.count, privacy: .public) seal \(decision.seal.count, privacy: .public)")
            if !commands.isEmpty || !decision.seal.isEmpty {
                AlarmScheduleLog.append("commands on \(grant.id.uuidString) owner \(asOwner ? "yes" : "no") count \(commands.count) apply \(decision.apply.count) seal \(decision.seal.count)")
            }
            applied.append(contentsOf: decision.seal)
            let alreadyOnPhone = Set(library.alarms.map(\.id))
            var acknowledged: [UUID] = []
            var newSounds: [CustomSound] = []
            var ringtoneOffers: [SharedRingtoneOffer] = []
            for command in decision.apply {
                var command = command
                let mine = snapshot.profile.id
                guard IncomingCommandPolicy.shouldApply(command: command, profileID: mine) else {
                    remoteLog.error("skip command \(command.id.uuidString, privacy: .public) reason=own-outgoing")
                    AlarmScheduleLog.append("command \(command.id.uuidString) skipped own-outgoing")
                    applied.append(command.id)
                    continue
                }
                if command.action == .offerSound {
                    guard updated.state == .active else { continue }
                    let existing = Set(snapshot.soundOffers.map(\.id)).union(ringtoneOffers.map(\.id))
                    let offers = SharedRingtone.incoming(
                        commands: [command],
                        profileID: mine,
                        grant: updated,
                        existingIDs: existing,
                        applied: Set(applied)
                    )
                    if let offer = offers.first {
                        ringtoneOffers.append(offer)
                        notices.append(SharedRingtone.notice(sender: offer.senderName, soundName: offer.displayName))
                    }
                    acknowledged.append(command.id)
                    applied.append(command.id)
                    continue
                }
                var grantsNow = snapshot.permissions.grants
                if let index = grantsNow.firstIndex(where: { $0.id == updated.id }) {
                    grantsNow[index] = updated
                }
                let paused = CollaborationPause.isPaused(profileID: mine, otherID: command.senderID, grants: grantsNow)
                if !CollaborationPause.shouldApply(
                    action: command.action,
                    alarmID: command.alarm?.id ?? command.alarmID,
                    paused: paused,
                    alreadyOnPhone: alreadyOnPhone
                ) {
                    remoteLog.error("skip command \(command.id.uuidString, privacy: .public) reason=paused alarm \(command.alarm?.id.uuidString ?? command.alarmID?.uuidString ?? "-", privacy: .public)")
                    AlarmScheduleLog.append("command \(command.id.uuidString) skipped paused")
                    // A "wake now" must not fire after the pause ends. A scheduled alarm waits.
                    if command.action == .triggerNow {
                        applied.append(command.id)
                    }
                    continue
                }
                if updated.state == .active {
                    if var alarm = command.alarm, let videoID = command.videoRecordName {
                        if let file = try? await cloudKit.videoFile(named: videoID, grant: grant, asOwner: asOwner),
                           let installed = try? await VideoFiles.install(from: file, id: videoID) {
                            alarm.videoFileID = installed
                            let url = VideoFiles.url(id: installed)
                            AlarmScheduleLog.append("video download \(videoID) saved \(url?.path ?? "-") size \(url.map { VideoFileCheck.byteCount(at: $0) } ?? 0)")
                        } else {
                            alarm.videoFileID = videoID
                            AlarmScheduleLog.append("video download \(videoID) failed; id kept for \(alarm.id.uuidString)")
                        }
                        command.alarm = alarm
                    }
                    if var alarm = command.alarm, let record = command.soundRecordName {
                        let senderName = PersonName.senderName(command: command, grant: updated)
                        if let file = try? await cloudKit.voiceFile(named: record, grant: grant, asOwner: asOwner),
                           let sound = try? SharedToneFiles.install(from: file, soundID: alarm.soundID, displayName: senderName) {
                            newSounds.append(sound)
                            let bytes = SoundFiles.previewURL(for: sound.id, customSounds: [sound]).map { VoiceFileCheck.byteCount(at: $0) } ?? 0
                            AlarmScheduleLog.append("custom tone download \(record) saved \(sound.filename) size \(bytes)")
                        } else {
                            alarm.soundID = SoundCatalog.defaultID
                            AlarmScheduleLog.append("custom tone download \(record) for \(alarm.id.uuidString) failed")
                        }
                        command.alarm = alarm
                    }
                    if var alarm = command.alarm, command.voiceRecordName != nil {
                        let voiceID = command.voiceRecordName ?? ""
                        var installed = false
                        if let file = try? await cloudKit.voiceFile(named: voiceID, grant: grant, asOwner: asOwner),
                           let sound = try? VoiceFiles.install(from: file, soundID: voiceID) {
                            newSounds.append(sound)
                            installed = true
                        }
                        alarm.soundID = VoiceClipPolicy.soundID(installed: installed, voiceID: voiceID)
                        command.alarm = alarm
                    }
                    if command.action == .triggerNow, var alarm = command.alarm {
                        alarm = WakeNowSchedule.applying(to: alarm, processedAt: .now)
                        command.alarm = alarm
                    }
                    if var alarm = command.alarm {
                        alarm = OneTimeAlarmExpiry.stamped(alarm, now: .now, calendar: .current)
                        command.alarm = alarm
                    }
                    if (command.action == .upsert || command.action == .triggerNow), let alarm = command.alarm {
                        notices.append(RemoteAlarmNotice.text(sender: PersonName.senderName(command: command, grant: updated), schedule: alarm.schedule))
                    }
                    let alarmID = command.alarm?.id ?? command.alarmID
                    let onPhone = alarmID.map { alreadyOnPhone.contains($0) } ?? false
                    let fire = command.alarm.flatMap { AlarmSystemSchedule.fixedDate(for: $0) }?.formatted(date: .abbreviated, time: .shortened) ?? "none"
                    do {
                        try RemoteCommandApplier.apply(command: command, grant: updated, library: &library)
                        acknowledged.append(command.id)
                        remoteLog.error("apply command \(command.id.uuidString, privacy: .public) alarm \(alarmID?.uuidString ?? "-", privacy: .public) onPhone \(onPhone ? "yes" : "no", privacy: .public) fire \(fire, privacy: .public)")
                        AlarmScheduleLog.append("command \(command.id.uuidString) applied alarm \(alarmID?.uuidString ?? "-")")
                    } catch {
                        remoteLog.error("reject command \(command.id.uuidString, privacy: .public) \(String(describing: error), privacy: .public)")
                        AlarmScheduleLog.append("command \(command.id.uuidString) rejected \(String(describing: error))")
                        // A rejected command is still remembered so it is not applied again.
                    }
                }
                applied.append(command.id)
            }
            if !acknowledged.isEmpty {
                do {
                    try await cloudKit.acknowledge(acknowledged, on: updated, asOwner: asOwner)
                    let ackedIDs = acknowledged.map(\.uuidString).joined(separator: ",")
                    remoteLog.error("ack \(ackedIDs, privacy: .public) grant \(updated.id.uuidString, privacy: .public)")
                    AlarmScheduleLog.append("commands acknowledged \(ackedIDs) on \(updated.id.uuidString)")
                } catch {
                    remoteLog.error("ack failed grant \(updated.id.uuidString, privacy: .public) \(error.localizedDescription, privacy: .public)")
                    AlarmScheduleLog.append("commands acknowledge failed on \(updated.id.uuidString): \(error.localizedDescription)")
                    let retry = Set(acknowledged)
                    applied.removeAll { id in
                        guard retry.contains(id) else { return false }
                        return commands.first { $0.id == id }?.action != .triggerNow
                    }
                }
            }
            let acked = Set(updated.deliveredCommandIDs ?? [])
            let wakeChanges = asOwner
                ? WakeStatusApply.changes(reports: updated.wakeReports ?? [], sent: snapshot.sentAlarms) { report in
                    if updated.grantee?.id == report.reporterID, let label = PersonName.nonempty(updated.inviteeName) {
                        return label
                    }
                    return report.reporterName
                }
                : []
            notices.append(contentsOf: wakeChanges.map(\.notice))
            if !notices.isEmpty {
                Task { await postRemoteNotices(notices) }
            }
            update {
                $0.permissions.replace(updated)
                $0.library = library
                $0.appliedCommandIDs = applied
                for change in wakeChanges {
                    guard let index = $0.sentAlarms.firstIndex(where: { $0.commandID == change.commandID }) else { continue }
                    $0.sentAlarms[index].wakeStatus = change.status
                    $0.sentAlarms[index].wakeStatusAt = change.at
                }
                for sound in newSounds where !$0.customSounds.contains(where: { $0.id == sound.id }) {
                    $0.customSounds.append(sound)
                }
                for offer in ringtoneOffers where !$0.soundOffers.contains(where: { $0.id == offer.id }) {
                    $0.soundOffers.append(offer)
                }
                for index in $0.sentAlarms.indices {
                    guard let latest = $0.sentAlarms[index].latestCommandID, acked.contains(latest) else { continue }
                    $0.sentAlarms[index].acknowledgedCommandID = latest
                }
                let appliedNow = Set(acknowledged)
                for command in decision.apply where appliedNow.contains(command.id) {
                    guard let alarmID = command.alarm?.id ?? command.alarmID else { continue }
                    $0.wakeTracking = WakeTrackingReset.removingSuperseded(
                        alarmID: alarmID,
                        commandID: command.id,
                        from: $0.wakeTracking
                    )
                }
            }
            await fetchMissingVideos(grant: updated, asOwner: asOwner)
        }
        await syncPersonalCloud()
        await reschedule(requestAccess: false)
        await flushPendingCommands()
        await createMissingReturnShares()
        await publishMissingReturnLinks()
        await cloudKit.ensureDatabaseSubscriptions()
        await acceptReturnInvitesIfNeeded()
        RemoteRefresh.schedule()
    }

    /// A received clip that did not land the first time is fetched again. The alarm keeps the video id.
    private func fetchMissingVideos(grant: ShareGrant, asOwner: Bool) async {
        guard let cloudKit else { return }
        let sender = asOwner ? grant.grantee?.id : grant.owner.id
        guard let sender else { return }
        for alarm in snapshot.library.alarms {
            guard case let .remote(senderID, _, _) = alarm.origin, senderID == sender else { continue }
            guard let videoID = alarm.videoFileID, VideoMessageNotice.shouldPost(videoFileID: videoID) else { continue }
            if VideoFiles.url(id: videoID) != nil { continue }
            do {
                guard let file = try await cloudKit.videoFile(named: videoID, grant: grant, asOwner: asOwner) else {
                    AlarmScheduleLog.append("video fetch \(videoID) for \(alarm.id.uuidString) no asset")
                    continue
                }
                let installed = try await VideoFiles.install(from: file, id: videoID)
                let url = VideoFiles.url(id: installed)
                AlarmScheduleLog.append("video fetch \(videoID) saved \(url?.path ?? "-") size \(url.map { VideoFileCheck.byteCount(at: $0) } ?? 0)")
            } catch {
                AlarmScheduleLog.append("video fetch \(videoID) for \(alarm.id.uuidString) failed: \(error.localizedDescription)")
            }
        }
    }

    private func flushPendingCommands() async {
        guard let cloudKit else { return }
        var remaining: [RemoteAlarmCommand] = []
        for command in snapshot.pendingOutbox {
            guard let grant = snapshot.permissions.grant(id: command.grantID) else { continue }
            let writingAsOwner = grant.owner.id == snapshot.profile.id
            do {
                try await cloudKit.append(command: command, grant: grant, asOwner: writingAsOwner)
            } catch {
                let kind = ShareFailureKind.classify(error)
                if kind == .network || kind == .timedOut {
                    remaining.append(command)
                }
            }
        }
        let kept = remaining
        update { $0.pendingOutbox = kept }
    }

    private func createMissingReturnShares() async {
        for grant in snapshot.permissions.grants where grant.state != .revoked {
            do {
                try await createReturnShareIfNeeded(for: grant)
            } catch {
                AlarmScheduleLog.append("return share failed for \(grant.id.uuidString): \(error.localizedDescription)")
            }
        }
    }

    func presentContactBlock(_ block: ContactWakeBlock, name: String) {
        statusNoticeTitle = String(localized: "sharing.tile.blockedTitle")
        statusNotice = ContactActionPolicy.message(block, name: name)
    }

    func report(summary: String, detail: String = "") {
        presentedError = UserFacingError(summary: summary, detail: detail)
    }

    func reportCloud(_ error: Error) {
        guard ExistingRecordSave.shouldSurface(error) else { return }
        let summary: String
        switch ShareFailureKind.classify(error) {
        case .shareLinkGone:
            summary = String(localized: "sharing.connection.linkGone")
        case .zoneMissing:
            summary = String(localized: "sharing.connection.missing")
        case .notSignedIn:
            summary = String(localized: "sharing.signIn")
        case .network:
            summary = String(localized: "sharing.connection.network")
        case .timedOut:
            summary = String(localized: "sharing.timedOut")
        case .other:
            summary = String(localized: "sharing.connection.failed")
        }
        presentedError = UserFacingError(summary: summary, detail: CloudKitErrorText.detail(for: error))
    }

    func renamePerson(grantID: UUID, to name: String) async {
        guard let label = PersonName.nonempty(name) else { return }
        guard let grant = snapshot.permissions.grant(id: grantID) else { return }
        let targetID: UUID
        if grant.owner.id == snapshot.profile.id {
            targetID = grant.id
        } else if let mine = snapshot.permissions.grants.first(where: {
            $0.owner.id == snapshot.profile.id && ($0.grantee?.id == grant.owner.id || $0.returnInviteURL == grant.inviteCode)
        }) {
            targetID = mine.id
        } else {
            return
        }
        guard var target = snapshot.permissions.grant(id: targetID) else { return }
        target.inviteeName = label
        update { $0.permissions.replace(target) }
        if let cloudKit, target.cloudKitRootRecordName != nil, target.owner.id == snapshot.profile.id {
            try? await cloudKit.updateInviteeName(label, on: target)
        }
    }

    func revoke(grantID: UUID) async {
        guard let existing = snapshot.permissions.grant(id: grantID) else { return }
        var revoked: ShareGrant?
        update { snapshot in
            revoked = try? snapshot.permissions.revoke(grantID: grantID, by: snapshot.profile.id)
        }
        guard let revoked, let cloudKit, existing.cloudKitRootRecordName != nil, existing.owner.id == snapshot.profile.id else {
            return
        }
        try? await cloudKit.revoke(revoked)
    }

    func createFriendGroup(name: String, memberIDs: [UUID]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !memberIDs.isEmpty else { return }
        update {
            $0.friendGroups.append(FriendGroup(id: UUID(), name: trimmed, memberIDs: memberIDs))
        }
    }

    func deleteFriendGroup(id: UUID) {
        update { $0.friendGroups.removeAll { $0.id == id } }
    }

    /// Drops the chosen people from the group. Contacts and their alarms stay.
    /// When nobody remains, the group is deleted and a notice says so.
    func removeMembers(_ memberIDs: Set<UUID>, fromGroup groupID: UUID) {
        guard !memberIDs.isEmpty else { return }
        guard let removal = FriendGroupMembership.removed(memberIDs, from: snapshot.friendGroups, groupID: groupID) else {
            report(summary: String(localized: "sharing.friendGroups.removeFailed"))
            return
        }
        guard removal.groups != snapshot.friendGroups else { return }
        update { $0.friendGroups = removal.groups }
        if removal.deletedGroup {
            statusNoticeTitle = String(localized: "sharing.friendGroups.delete")
            statusNotice = String(localized: "sharing.friendGroups.removedEmpty")
        }
    }

    /// Wake now for every member who can be reached. Blocked people are named in one notice.
    func wakeFriendGroup(id: UUID) async {
        guard let group = snapshot.friendGroups.first(where: { $0.id == id }) else {
            report(summary: String(localized: "sharing.friendGroups.wakeFailed"))
            return
        }
        let people = ContactRoster.contacts(profileID: snapshot.profile.id, grants: snapshot.permissions.grants)
        let plan = FriendGroupWake.plan(
            memberIDs: group.memberIDs,
            contacts: people,
            grants: snapshot.permissions.grants,
            profileID: snapshot.profile.id,
            unreachableGrantIDs: unreachableGrantIDs
        )
        var skipped = plan.skipped
        var woken = 0
        for target in plan.targets {
            let sent = await sendToPhone(grantID: target.grantID, immediately: true, announce: false)
            if sent {
                woken += 1
                continue
            }
            let peopleNow = ContactRoster.contacts(profileID: snapshot.profile.id, grants: snapshot.permissions.grants)
            if let contact = peopleNow.first(where: { $0.memberID == target.memberID }),
               let blocked = FriendGroupWake.skip(
                   contact: contact,
                   grants: snapshot.permissions.grants,
                   profileID: snapshot.profile.id,
                   unreachableGrantIDs: unreachableGrantIDs
               ) {
                skipped.append(blocked)
            } else {
                skipped.append(FriendGroupWake.failed(name: target.name))
            }
        }
        let notice = FriendGroupWake.notice(woken: woken, skipped: skipped)
        statusNoticeTitle = notice.title
        statusNotice = notice.message
    }

    func sendPreparedToFriendGroup(id: UUID, alarm: Alarm, voiceFile: URL?) async {
        guard let group = snapshot.friendGroups.first(where: { $0.id == id }) else {
            report(summary: String(localized: "sharing.friendGroups.addFailed"))
            return
        }
        let people = ContactRoster.contacts(profileID: snapshot.profile.id, grants: snapshot.permissions.grants)
        var sent = 0
        for member in group.memberIDs {
            guard let contact = people.first(where: { $0.memberID == member }),
                  let grantID = ContactActionPolicy.route(for: contact, grants: snapshot.permissions.grants)?.grantID else {
                continue
            }
            var copy = alarm
            copy.id = UUID()
            await sendToPhone(
                grantID: grantID,
                immediately: false,
                voiceFile: voiceFile,
                friendGroup: group,
                prepared: copy
            )
            sent += 1
        }
        if sent == 0 {
            report(summary: String(localized: "sharing.friendGroups.sendFailed"))
        }
    }

    func sendToFriendGroup(id: UUID) async {
        guard let group = snapshot.friendGroups.first(where: { $0.id == id }) else {
            report(summary: String(localized: "sharing.friendGroups.addFailed"))
            return
        }
        let people = ContactRoster.contacts(profileID: snapshot.profile.id, grants: snapshot.permissions.grants)
        var sent = 0
        for member in group.memberIDs {
            guard let contact = people.first(where: { $0.memberID == member }),
                  let grantID = ContactActionPolicy.route(for: contact, grants: snapshot.permissions.grants)?.grantID else {
                continue
            }
            await sendToPhone(grantID: grantID, immediately: false, friendGroup: group)
            sent += 1
        }
        if sent == 0 {
            report(summary: String(localized: "sharing.friendGroups.sendFailed"))
        }
    }

    @discardableResult
    func addMember(_ memberID: UUID, toGroup groupID: UUID) -> Bool {
        guard let updated = FriendGroupMembership.inserted(memberID, into: snapshot.friendGroups, groupID: groupID) else {
            report(summary: String(localized: "sharing.friendGroups.addFailed"))
            return false
        }
        update { $0.friendGroups = updated }
        return true
    }

    @discardableResult
    func sendRingtone(soundID: String, grantID: UUID, announce: Bool = true) async -> Bool {
        guard store.canPersist else { return false }
        guard SharedRingtone.isShareable(soundID, customSounds: snapshot.customSounds) else { return false }
        guard let grant = snapshot.permissions.grant(id: grantID), let cloudKit else { return false }
        let writingAsOwner = grant.owner.id == snapshot.profile.id
        guard let recipientID = writingAsOwner ? grant.grantee?.id : grant.owner.id else { return false }
        if CollaborationPause.isPaused(profileID: snapshot.profile.id, otherID: recipientID, grants: snapshot.permissions.grants) {
            return false
        }
        let displayName = SharedRingtone.displayName(soundID: soundID, customSounds: snapshot.customSounds) { key in
            Bundle.main.localizedString(forKey: key, value: key, table: nil)
        }
        var recordName: String?
        if let uploadName = SharedRingtone.uploadRecordName(soundID: soundID, customSounds: snapshot.customSounds) {
            let filename = SharedAlarmTone.ringingFilename(soundID: uploadName, customSounds: snapshot.customSounds) ?? "\(uploadName).caf"
            guard let directory = try? SoundFiles.librarySoundsDirectory() else {
                if announce { report(summary: String(localized: "sharing.ringtone.sendFailed")) }
                return false
            }
            let url = directory.appendingPathComponent(filename)
            guard FileManager.default.fileExists(atPath: url.path) else {
                AlarmScheduleLog.append("ringtone share upload \(uploadName) \(filename) missing")
                if announce { report(summary: String(localized: "sharing.ringtone.sendFailed")) }
                return false
            }
            do {
                try await cloudKit.saveVoice(file: url, recordName: uploadName, grant: grant, asOwner: writingAsOwner)
                recordName = uploadName
                AlarmScheduleLog.append("ringtone share upload \(uploadName) \(filename) ok")
            } catch {
                AlarmScheduleLog.append("ringtone share upload \(uploadName) failed: \(error.localizedDescription)")
                if announce {
                    report(
                        summary: String(localized: "sharing.ringtone.sendFailed"),
                        detail: CloudKitErrorText.userFacingDetail(for: error) ?? ""
                    )
                }
                return false
            }
        }
        let senderName = PersonName.nonempty(snapshot.profile.displayName) ?? ""
        var command = SharedRingtone.makeCommand(
            grantID: grant.id,
            senderID: snapshot.profile.id,
            recipientID: recipientID,
            senderName: senderName,
            soundID: soundID,
            displayName: displayName,
            recordName: recordName,
            now: .now
        )
        command.senderUserRecordName = await cloudKit.currentUserRecordName()
        do {
            if writingAsOwner {
                guard grant.state == .active, grant.grantee?.id == recipientID else {
                    throw PermissionError.notAllowed
                }
            } else {
                _ = try snapshot.permissions.authorize(sender: snapshot.profile.id, recipient: recipientID)
            }
            try await cloudKit.append(command: command, grant: grant, asOwner: writingAsOwner)
            if announce {
                statusNoticeTitle = String(localized: "sharing.sendRingtone")
                statusNotice = String(localized: "sharing.ringtone.sent")
            }
            AlarmScheduleLog.append("ringtone share sent \(soundID) to \(recipientID.uuidString)")
            return true
        } catch {
            unreachableGrantIDs.insert(grantID)
            if announce { reportCloud(error) }
            return false
        }
    }

    /// Sends one ringtone to each grant. A group is several grants. One notice covers the whole send.
    func sendRingtone(soundID: String, to grantIDs: [UUID]) async {
        var seen = Set<UUID>()
        let ids = grantIDs.filter { seen.insert($0).inserted }
        var sent = 0
        for id in ids {
            if await sendRingtone(soundID: soundID, grantID: id, announce: false) {
                sent += 1
            }
        }
        if sent == 0 {
            report(summary: String(localized: "sharing.ringtone.sendFailed"))
        } else {
            statusNoticeTitle = String(localized: "sharing.sendRingtone")
            statusNotice = String(localized: "sharing.ringtone.sent")
        }
    }

    func acceptRingtone(_ id: UUID) async {
        guard acceptingOffers.insert(id).inserted else { return }
        defer { acceptingOffers.remove(id) }
        guard let offer = snapshot.soundOffers.first(where: { $0.id == id }) else { return }
        if SoundCatalog.isBundled(offer.soundID) || offer.recordName == nil {
            update { $0.soundOffers.removeAll { $0.id == id } }
            statusNoticeTitle = String(localized: "sharing.sendRingtone")
            statusNotice = String(localized: "sharing.ringtone.bundledReady")
            return
        }
        guard let recordName = offer.recordName, let cloudKit, let grant = snapshot.permissions.grant(id: offer.grantID) else {
            report(summary: String(localized: "sharing.ringtone.failed"))
            return
        }
        let asOwner = grant.owner.id == snapshot.profile.id
        do {
            guard let file = try await cloudKit.voiceFile(named: recordName, grant: grant, asOwner: asOwner) else {
                throw VoiceFileError.empty
            }
            let sound = try SharedToneFiles.install(from: file, soundID: offer.soundID, displayName: offer.displayName)
            update {
                $0.customSounds = SharedRingtone.afterAccept(sounds: $0.customSounds, installed: sound)
                $0.deletedSoundIDs.removeAll { $0.caseInsensitiveCompare(sound.id) == .orderedSame }
                $0.soundOffers.removeAll { $0.id == id }
            }
            let bytes = SoundFiles.previewURL(for: sound.id, customSounds: [sound]).map { VoiceFileCheck.byteCount(at: $0) } ?? 0
            AlarmScheduleLog.append("ringtone share saved \(sound.filename) size \(bytes)")
            statusNoticeTitle = String(localized: "sharing.sendRingtone")
            statusNotice = String(localized: "sharing.ringtone.added")
        } catch {
            AlarmScheduleLog.append("ringtone share download \(recordName) failed: \(error.localizedDescription)")
            report(summary: String(localized: "sharing.ringtone.failed"), detail: error.localizedDescription)
        }
    }

    func declineRingtone(_ id: UUID) {
        guard snapshot.soundOffers.contains(where: { $0.id == id }) else { return }
        update { $0.soundOffers.removeAll { $0.id == id } }
    }

    @discardableResult
    func sendToPhone(
        grantID: UUID,
        immediately: Bool,
        voiceFile: URL? = nil,
        friendGroup: FriendGroup? = nil,
        prepared: Alarm? = nil,
        replacingCommandID: UUID? = nil,
        announce: Bool = true
    ) async -> Bool {
        guard let grant = snapshot.permissions.grant(id: grantID), let cloudKit else { return false }
        let writingAsOwner = grant.owner.id == snapshot.profile.id
        guard let recipientID = writingAsOwner ? grant.grantee?.id : grant.owner.id else { return false }
        if replacingCommandID == nil {
            if grant.collaborationPaused == true { return false }
            if CollaborationPause.isPaused(profileID: snapshot.profile.id, otherID: recipientID, grants: snapshot.permissions.grants) {
                return false
            }
        }
        var alarm = prepared ?? Alarm(
            id: UUID(),
            schedule: immediately
                ? .oneShot(fireAt: Date().addingTimeInterval(3))
                : .wallClock(hour: remoteHour, minute: remoteMinute, repeatDays: []),
            label: remoteLabel,
            soundID: soundForNewAlarm(),
            snoozeEnabled: true,
            snoozeMinutes: defaultSnoozeMinutes,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        // A group on this phone is not a group on theirs. The rest of the alarm, including the date, is sent as saved.
        alarm.groupID = nil
        alarm.resumeWhenGroupEnables = nil
        var voiceName: String?
        var installed: CustomSound?
        var voiceWarning: String?
        var voiceDetail = ""
        var toneRecordName: String?
        var toneWarning: String?
        var toneDetail = ""
        if SharedAlarmTone.isImported(alarm.soundID, customSounds: snapshot.customSounds) {
            let recordName = alarm.soundID
            let filename = SharedAlarmTone.ringingFilename(soundID: recordName, customSounds: snapshot.customSounds) ?? "\(recordName).caf"
            var uploaded = false
            if let directory = try? SoundFiles.librarySoundsDirectory() {
                let url = directory.appendingPathComponent(filename)
                if FileManager.default.fileExists(atPath: url.path) {
                    do {
                        try await cloudKit.saveVoice(file: url, recordName: recordName, grant: grant, asOwner: writingAsOwner)
                        uploaded = true
                        AlarmScheduleLog.append("custom tone upload \(recordName) \(filename) ok")
                    } catch {
                        toneDetail = CloudKitErrorText.userFacingDetail(for: error) ?? ""
                        AlarmScheduleLog.append("custom tone upload \(recordName) \(filename) failed: \(error.localizedDescription)")
                    }
                } else {
                    AlarmScheduleLog.append("custom tone upload \(recordName) \(filename) missing")
                }
            }
            let payload = SharedAlarmTone.payload(soundID: alarm.soundID, uploaded: uploaded)
            alarm.soundID = payload.soundID
            toneRecordName = payload.recordName
            if payload.warn {
                toneWarning = String(localized: "sharing.sound.skipped")
            }
        }
        if let voiceFile {
            if alarm.soundID.hasPrefix("voice-") {
                voiceName = alarm.soundID
            } else {
                let name = "voice-\(UUID().uuidString)"
                if let sound = try? VoiceFiles.install(from: voiceFile, soundID: name) {
                    alarm.soundID = sound.id
                    voiceName = name
                    installed = sound
                }
            }
            let attemptedVoice = voiceName
            var uploaded = false
            if let attemptedVoice {
                do {
                    try await cloudKit.saveVoice(file: voiceFile, recordName: attemptedVoice, grant: grant, asOwner: writingAsOwner)
                    uploaded = true
                } catch {
                    voiceDetail = CloudKitErrorText.userFacingDetail(for: error) ?? ""
                }
            }
            let payload = OutgoingVoice.payload(soundID: alarm.soundID, voiceName: attemptedVoice, uploaded: uploaded)
            alarm.soundID = payload.soundID
            voiceName = payload.voiceRecordName
            if payload.warn {
                installed = nil
                voiceWarning = String(localized: "sharing.voice.skipped")
            }
        }
        var videoName: String?
        var videoWarning: String?
        var videoDetail = ""
        if let videoID = alarm.videoFileID, let videoFile = VideoFiles.url(id: videoID) {
            var uploaded = false
            do {
                try await cloudKit.saveVideo(file: videoFile, recordName: videoID, grant: grant, asOwner: writingAsOwner)
                uploaded = true
            } catch {
                videoDetail = CloudKitErrorText.userFacingDetail(for: error) ?? ""
            }
            let payload = OutgoingVideo.payload(recordName: videoID, uploaded: uploaded)
            videoName = payload.recordName
            if payload.warn {
                alarm.videoFileID = nil
                videoWarning = String(localized: "video.skipped")
            }
        }
        var command = RemoteAlarmCommand(
            id: UUID(),
            grantID: grant.id,
            senderID: snapshot.profile.id,
            recipientID: recipientID,
            action: immediately ? .triggerNow : .upsert,
            createdAt: .now,
            alarm: alarm,
            alarmID: alarm.id,
            enabled: true
        )
        command.voiceRecordName = voiceName
        command.soundRecordName = toneRecordName
        command.videoRecordName = videoName
        command.senderName = PersonName.nonempty(snapshot.profile.displayName)
        command.senderUserRecordName = await cloudKit.currentUserRecordName()
        do {
            if writingAsOwner {
                guard grant.state == .active, grant.grantee?.id == recipientID else {
                    throw PermissionError.notAllowed
                }
            } else {
                _ = try snapshot.permissions.authorize(sender: snapshot.profile.id, recipient: recipientID)
            }
            try await cloudKit.append(command: command, grant: grant, asOwner: writingAsOwner)
            if announce {
                if let voiceWarning {
                    report(summary: voiceWarning, detail: voiceDetail)
                } else if let toneWarning {
                    report(summary: toneWarning, detail: toneDetail)
                } else if let videoWarning {
                    report(summary: videoWarning, detail: videoDetail)
                } else if immediately {
                    statusNoticeTitle = String(localized: "sharing.wakeNow")
                    statusNotice = String(localized: "sharing.wakeNow.soon")
                }
            }
            rememberOutgoing(
                command: command,
                alarm: alarm,
                grant: grant,
                recipientID: recipientID,
                friendGroup: friendGroup,
                replacingCommandID: replacingCommandID,
                immediately: immediately,
                installed: installed,
                queued: false
            )
            return true
        } catch {
            let kind = ShareFailureKind.classify(error)
            if kind == .network || kind == .timedOut {
                rememberOutgoing(
                    command: command,
                    alarm: alarm,
                    grant: grant,
                    recipientID: recipientID,
                    friendGroup: friendGroup,
                    replacingCommandID: replacingCommandID,
                    immediately: immediately,
                    installed: installed,
                    queued: true
                )
                return true
            }
            unreachableGrantIDs.insert(grantID)
            if kind == .shareLinkGone {
                update { $0.permissions.grants.removeAll { $0.id == grantID } }
                if announce {
                    report(summary: String(localized: "sharing.connection.gone"), detail: CloudKitErrorText.detail(for: error))
                }
            } else if announce {
                reportCloud(error)
            }
            return false
        }
    }

    /// Pushes the same sent alarm again. Does not open the editor.
    func resendSentAlarm(commandID: UUID) async {
        guard !resendingSentCommandIDs.contains(commandID) else { return }
        guard let sent = snapshot.sentAlarms.first(where: { $0.commandID == commandID }) else { return }
        if SentAlarmResend.isBlocked(
            profileID: snapshot.profile.id,
            otherID: sent.recipientID,
            grants: snapshot.permissions.grants
        ) {
            let side = CollaborationPause.side(
                profileID: snapshot.profile.id,
                otherID: sent.recipientID,
                grants: snapshot.permissions.grants
            )
            statusNoticeTitle = String(localized: "sharing.tile.blockedTitle")
            statusNotice = CollaborationPause.footer(side: side, theirName: sent.recipientName)
                ?? String(localized: "sharing.paused")
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        guard let grant = grantForRecipient(sent.recipientID) else {
            statusNoticeTitle = String(localized: "sharing.sent.unchangedTitle")
            statusNotice = String(format: String(localized: "sharing.sent.missing"), sent.recipientName)
            return
        }
        resendingSentCommandIDs = resendingSentCommandIDs.union([commandID])
        defer { resendingSentCommandIDs = resendingSentCommandIDs.subtracting([commandID]) }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let group = sent.friendGroupID.flatMap { id in snapshot.friendGroups.first { $0.id == id } }
        await sendToPhone(
            grantID: grant.id,
            immediately: false,
            voiceFile: voiceFile(for: sent.alarm.soundID),
            friendGroup: group,
            prepared: sent.alarm,
            replacingCommandID: sent.commandID
        )
    }

    func setSentAlarmEnabled(commandID: UUID, enabled: Bool) async {
        let targets = SentAlarmEdit.targets(in: snapshot.sentAlarms, commandID: commandID)
        var missing: [String] = []
        for sent in targets {
            guard let cloudKit, let grant = grantForRecipient(sent.recipientID) else {
                missing.append(sent.recipientName)
                continue
            }
            let writingAsOwner = grant.owner.id == snapshot.profile.id
            var command = SentAlarmToggle.command(
                sent: sent,
                enabled: enabled,
                senderID: snapshot.profile.id,
                senderName: PersonName.nonempty(snapshot.profile.displayName),
                grantID: grant.id,
                now: .now,
                calendar: .current
            )
            command.senderUserRecordName = await cloudKit.currentUserRecordName()
            let alarm = command.alarm ?? sent.alarm
            do {
                if writingAsOwner {
                    guard grant.grantee?.id == sent.recipientID else { throw PermissionError.notAllowed }
                } else {
                    _ = try snapshot.permissions.authorize(sender: snapshot.profile.id, recipient: sent.recipientID)
                }
                try await cloudKit.append(command: command, grant: grant, asOwner: writingAsOwner)
                rememberOutgoing(
                    command: command,
                    alarm: alarm,
                    grant: grant,
                    recipientID: sent.recipientID,
                    friendGroup: nil,
                    replacingCommandID: sent.commandID,
                    immediately: false,
                    installed: nil,
                    queued: false
                )
            } catch {
                let kind = ShareFailureKind.classify(error)
                if kind == .network || kind == .timedOut {
                    rememberOutgoing(
                        command: command,
                        alarm: alarm,
                        grant: grant,
                        recipientID: sent.recipientID,
                        friendGroup: nil,
                        replacingCommandID: sent.commandID,
                        immediately: false,
                        installed: nil,
                        queued: true
                    )
                    continue
                }
                unreachableGrantIDs.insert(grant.id)
                reportCloud(error)
            }
        }
        if !missing.isEmpty {
            statusNoticeTitle = String(localized: "sharing.sent.unchangedTitle")
            statusNotice = String(format: String(localized: "sharing.sent.missing"), missing.joined(separator: ", "))
        }
    }

    /// Keeps an edit on this phone. Friends still have the previous alarm until send again.
    /// Nothing is written to the share or the outbox, so a later refresh cannot deliver it.
    func updateSentAlarm(commandID: UUID, to alarm: Alarm) {
        let targets = SentAlarmEdit.targets(in: snapshot.sentAlarms, commandID: commandID)
        var missing: [String] = []
        var heldByID: [UUID: SentAlarm] = [:]
        for sent in targets {
            guard grantForRecipient(sent.recipientID) != nil else {
                missing.append(sent.recipientName)
                continue
            }
            let held = SentAlarmEdit.holding(sent, edited: alarm)
            if held != sent {
                heldByID[sent.commandID] = held
            }
        }
        if !heldByID.isEmpty {
            update { snapshot in
                for index in snapshot.sentAlarms.indices {
                    guard let held = heldByID[snapshot.sentAlarms[index].commandID] else { continue }
                    snapshot.sentAlarms[index] = held
                }
            }
        }
        if !missing.isEmpty {
            statusNoticeTitle = String(localized: "sharing.sent.unchangedTitle")
            statusNotice = String(format: String(localized: "sharing.sent.missing"), missing.joined(separator: ", "))
        }
    }

    private func grantForRecipient(_ recipientID: UUID) -> ShareGrant? {
        let senderID = snapshot.profile.id
        return snapshot.permissions.grants.first { grant in
            guard grant.state == .active else { return false }
            let theirs = grant.owner.id == recipientID && grant.grantee?.id == senderID
            let mine = grant.owner.id == senderID && grant.grantee?.id == recipientID
            return theirs || mine
        }
    }

    private func rememberOutgoing(
        command: RemoteAlarmCommand,
        alarm: Alarm,
        grant: ShareGrant,
        recipientID: UUID,
        friendGroup: FriendGroup?,
        replacingCommandID: UUID?,
        immediately: Bool,
        installed: CustomSound?,
        queued: Bool
    ) {
        if let replacingCommandID {
            update { snapshot in
                guard let index = snapshot.sentAlarms.firstIndex(where: { $0.commandID == replacingCommandID }) else { return }
                let row = SentRevision.applying(command, alarm: alarm, to: snapshot.sentAlarms[index])
                snapshot.sentAlarms[index] = row
                snapshot.pendingOutbox = queued
                    ? PendingDelivery.enqueue(command, into: snapshot.pendingOutbox)
                    : PendingDelivery.removing(command.id, from: snapshot.pendingOutbox)
            }
            return
        }
        guard !immediately else {
            if queued {
                update { $0.pendingOutbox = PendingDelivery.enqueue(command, into: $0.pendingOutbox) }
            }
            return
        }
        let sent = SentAlarm(
            alarm: alarm,
            recipientID: recipientID,
            recipientName: PersonName.listLabel(
                for: grant,
                profileID: snapshot.profile.id,
                grants: snapshot.permissions.grants,
                generic: grant.owner.displayName
            ),
            sentAt: command.createdAt,
            commandID: command.id,
            friendGroupID: friendGroup?.id,
            friendGroupName: friendGroup?.name,
            latestCommandID: command.id
        )
        update { snapshot in
            if let installed { snapshot.customSounds.append(installed) }
            if !snapshot.sentAlarms.contains(where: { $0.commandID == sent.commandID }) {
                snapshot.sentAlarms.append(sent)
            }
            snapshot.pendingOutbox = queued
                ? PendingDelivery.enqueue(command, into: snapshot.pendingOutbox)
                : PendingDelivery.removing(command.id, from: snapshot.pendingOutbox)
        }
    }

    /// Drops a sent alarm from this phone and asks the other phone to cancel it.
    func deleteSentAlarm(commandID: UUID) async {
        guard let sent = snapshot.sentAlarms.first(where: { $0.commandID == commandID }) else { return }
        let senderID = snapshot.profile.id
        update { $0.sentAlarms.removeAll { $0.commandID == commandID } }
        guard let cloudKit,
              let grant = snapshot.permissions.grants.first(where: {
                  guard $0.state == .active else { return false }
                  let theirs = $0.owner.id == sent.recipientID && $0.grantee?.id == senderID
                  let mine = $0.owner.id == senderID && $0.grantee?.id == sent.recipientID
                  return theirs || mine
              }) else {
            return
        }
        let writingAsOwner = grant.owner.id == senderID
        var command = RemoteAlarmCommand(
            id: UUID(),
            grantID: grant.id,
            senderID: senderID,
            recipientID: sent.recipientID,
            action: .cancel,
            createdAt: .now,
            alarm: nil,
            alarmID: sent.alarm.id,
            enabled: nil
        )
        command.senderName = PersonName.nonempty(snapshot.profile.displayName)
        command.senderUserRecordName = await cloudKit.currentUserRecordName()
        do {
            if writingAsOwner {
                guard grant.grantee?.id == sent.recipientID else { throw PermissionError.notAllowed }
            } else {
                _ = try snapshot.permissions.authorize(sender: senderID, recipient: sent.recipientID)
            }
            try await cloudKit.append(command: command, grant: grant, asOwner: writingAsOwner)
        } catch {
            let kind = ShareFailureKind.classify(error)
            if kind == .network || kind == .timedOut {
                update { $0.pendingOutbox = PendingDelivery.enqueue(command, into: $0.pendingOutbox) }
                return
            }
            unreachableGrantIDs.insert(grant.id)
            reportCloud(error)
        }
    }

    func stopRinging() async {
        guard let id = ringingAlarmID else { return }
        await dismissAlarm(id)
    }

    /// The system stop button already cancelled the follow-up.
    func dismissAlarmFromSystem(_ id: UUID) async {
        await dismissAlarm(id)
    }

    private func dismissAlarm(_ id: UUID) async {
        let parent = SpokenTimeFamily.parent(of: id) ?? id
        AlarmStopLedger.record(parent)
        noteRemoteAlarmDismissed(parent)
        await coordinator.stop(id: id)
        await notifyStoppedAlarm(parent)
        retireOneTimeAlarms(rungIDs: [parent])
        let stoppedAlarm = snapshot.library.alarm(parent)
            ?? snapshot.calendarAlarms.first { $0.id == parent }?.alarmForScheduling(now: .now, calendar: .current)
        if let stoppedAlarm, stoppedAlarm.isEnabled {
            await coordinator.correctAfterStop(stoppedAlarm)
        } else if AlarmStopLedger.armedImmediately(parent) || snapshot.library.alarm(parent)?.isEnabled == false {
            // A finished one-time alarm. Cancel a registration this launch created for the minute that just rang.
            coordinator.cancelPrimary(parent)
            AlarmStopLedger.clearImmediateArm(parent)
        }
        if ringingAlarmID == id || ringingAlarmID == parent {
            ringingAlarmID = nil
        }
    }

    func snoozeRinging() async {
        guard let alarm = ringingAlarm else { return }
        if VideoMessageNotice.shouldPost(videoFileID: alarm.videoFileID) {
            snoozedVideoAlarmIDs.insert(alarm.id)
        }
        noteRemoteAlarmSnoozed(alarm.id)
        await coordinator.snooze(alarm, customSounds: snapshot.customSounds)
        ringingAlarmID = nil
    }

    func playSong(of alarm: Alarm) async {
        guard let link = alarm.songLink else { return }
        noteRemoteAlarmDismissed(alarm.id)
        await coordinator.stop(id: alarm.id)
        await notifyStoppedAlarm(alarm.id)
        retireOneTimeAlarms(rungIDs: [alarm.id])
        ringingAlarmID = nil
        await UIApplication.shared.open(link.url)
    }

    func handle(url: URL) {
        if InviteLinkPolicy.isCloudShare(url) {
            Task { await acceptShareLink(url) }
            return
        }
        guard url.scheme?.lowercased() == "wakemeup" else {
            if SongLink.parse(url.absoluteString) != nil {
                UIApplication.shared.open(url)
            }
            return
        }
        if let id = UUID(uuidString: url.lastPathComponent) {
            presentResolved(id)
        }
        if let song = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "song" })?
            .value,
           let songURL = URL(string: song) {
            UIApplication.shared.open(songURL)
        }
    }

    func handleNotification(_ response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let alarmID = (info["alarmID"] as? String).flatMap(UUID.init(uuidString:))
        if info[VideoMessageNotice.userInfoKey] != nil {
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
               let file = info[VideoMessageNotice.fileInfoKey] as? String {
                openVideoMessage(fileID: file)
            }
            return
        }
        switch response.actionIdentifier {
        case NotificationAction.playSong:
            if let alarmID { presentResolved(alarmID) }
            if let song = info["song"] as? String, let url = URL(string: song) {
                await coordinator.stop(id: alarmID ?? UUID())
                await UIApplication.shared.open(url)
            }
        case NotificationAction.snooze:
            if let alarmID, let alarm = snapshot.library.alarm(alarmID) {
                if VideoMessageNotice.shouldPost(videoFileID: alarm.videoFileID) {
                    snoozedVideoAlarmIDs.insert(alarmID)
                }
                noteRemoteAlarmSnoozed(alarmID)
                await coordinator.snooze(alarm, customSounds: snapshot.customSounds)
            }
        case NotificationAction.stop, UNNotificationDismissActionIdentifier:
            if let alarmID {
                noteRemoteAlarmDismissed(alarmID)
                await coordinator.stop(id: alarmID)
                await notifyStoppedAlarm(alarmID)
                retireOneTimeAlarms(rungIDs: [alarmID])
            }
        default:
            if let alarmID { presentResolved(alarmID) }
        }
    }

    func dismissRinging() {
        guard ringingAlarmID != nil || heldRingingAlarm != nil else { return }
        if let id = ringingAlarmID {
            AlarmStopLedger.record(SpokenTimeFamily.parent(of: id) ?? id)
            noteRemoteAlarmDismissed(id)
            retireOneTimeAlarms(rungIDs: [id])
            retireCalendarAlarms(rungIDs: [id])
        }
        ringingAlarmID = nil
        heldRingingAlarm = nil
        Task { await reschedule(requestAccess: false) }
    }

    private func refreshVideoNoticeArms(now: Date = .now) {
        let listed = CollaborationPause.alarmsForSync(
            snapshot.library.alarms,
            profileID: snapshot.profile.id,
            grants: snapshot.permissions.grants
        )
        let scheduled = VideoMessageNotice.arms(for: listed, now: now, calendar: .current)
        let existing = VideoMessageNotice.load(defaults: .standard)
        VideoMessageNotice.save(
            VideoMessageNotice.merge(existing: existing, scheduled: scheduled, now: now),
            defaults: .standard
        )
    }

    /// Posts a notice for a video alarm whose fire time has passed and that is not still ringing or snoozed.
    /// `countingDown == nil` means AlarmKit could not be read, so nothing is posted.
    private func deliverDueVideoNotices(alerting ids: Set<UUID>, countingDown: Set<UUID>?) {
        guard !suppressPermissionBanner else { return }
        var arms = VideoMessageNotice.load(defaults: .standard)
        for id in ids {
            snoozedVideoAlarmIDs.remove(id)
            deliveredVideoNoticeAlarms.remove(id)
            if let info = videoNotice(for: id) {
                arms = VideoMessageNotice.noteRinging(
                    arms: arms,
                    alarmID: id,
                    videoFileID: info.videoFileID,
                    label: info.label,
                    now: .now
                )
            }
        }
        let split: (post: [VideoNoticeArm], keep: [VideoNoticeArm])
        if let countingDown {
            split = VideoMessageNotice.noticesDue(
                arms: arms,
                alerting: ids,
                countingDown: countingDown.union(snoozedVideoAlarmIDs),
                now: .now
            )
        } else {
            split = (post: [], keep: arms)
        }
        VideoMessageNotice.save(split.keep, defaults: .standard)
        refreshVideoNoticeArms()
        for arm in split.post {
            if VideoFiles.url(id: arm.videoFileID) == nil {
                AlarmScheduleLog.append("video due \(arm.alarmID.uuidString) asset missing \(arm.videoFileID)")
                continue
            }
            deliverVideoNotice(arm)
        }
    }

    private func notifyStoppedAlarm(_ id: UUID) async {
        guard !suppressPermissionBanner else { return }
        await VideoNoticeDelivery.announce(alarmID: id, alarms: snapshot.library.alarms)
    }

    private func videoNotice(for id: UUID) -> (videoFileID: String, label: String)? {
        let alarm = snapshot.library.alarm(id) ?? (heldRingingAlarm?.id == id ? heldRingingAlarm : nil)
        guard let alarm, let file = alarm.videoFileID, VideoMessageNotice.shouldPost(videoFileID: file) else { return nil }
        return (file, alarm.label)
    }

    private func deliverVideoNotice(_ arm: VideoNoticeArm) {
        guard deliveredVideoNoticeAlarms.insert(arm.alarmID).inserted else { return }
        Task { await postVideoNotice(arm) }
    }

    private func postVideoNotice(_ arm: VideoNoticeArm) async {
        let outcome = await VideoNoticeDelivery.post(arm)
        AlarmScheduleLog.append("video due \(arm.alarmID.uuidString) notification \(outcome)")
    }

    private func openVideoMessage(fileID: String) {
        guard let url = VideoFiles.url(id: fileID) else {
            AlarmScheduleLog.append("video open \(fileID) missing")
            playingVideoFileID = nil
            statusNotice = String(localized: "video.missing")
            return
        }
        AlarmScheduleLog.append("video open \(fileID) path \(url.path) size \(VideoFileCheck.byteCount(at: url))")
        playingVideoFileID = fileID
    }

    private func postRemoteNotices(_ notices: [String]) async {
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        for text in notices {
            let content = UNMutableNotificationContent()
            content.title = "Wakito"
            content.body = text
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "remote-\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            try? await center.add(request)
        }
    }

    private func dropSelfAuthoredAlarms() {
        let profileID = snapshot.profile.id
        let cleaned = SelfAlarmCleanup.removingSelfAuthored(from: snapshot.library.alarms, profileID: profileID)
        guard cleaned.count != snapshot.library.alarms.count else { return }
        update { $0.library.alarms = cleaned }
    }

    private func retireOneTimeAlarms(rungIDs: Set<UUID> = []) {
        let rung = rungIDs.union(AlarmStopLedger.ids())
        let alerting = coordinator.alertingIDs()
        let counting = coordinator.countingDownIDs()
        if alerting == nil, rung.isEmpty { return }
        let keepAwake = (alerting ?? []).union(counting ?? [])
        let result = OneTimeAlarmExpiry.partition(
            alarms: snapshot.library.alarms,
            sent: snapshot.sentAlarms,
            now: .now,
            calendar: .current,
            rungIDs: rung,
            keepAwake: keepAwake,
            stillScheduled: coordinator.scheduledIDs() ?? []
        )
        let changed = result.alarms != snapshot.library.alarms || result.sent != snapshot.sentAlarms
        guard changed else { return }
        update {
            $0.library.alarms = result.alarms
            $0.sentAlarms = result.sent
        }
    }

    private func presentResolved(_ id: UUID) {
        var ids = coordinator.alertingIDs() ?? []
        ids.insert(id)
        applyAlerting(ids, countingDown: coordinator.countingDownIDs())
    }

    private func applyAlerting(_ ids: Set<UUID>, countingDown: Set<UUID>?) {
        let previousID = ringingAlarmID
        let hadNap = napSession != nil
        let next = RingingOverlay.apply(
            alerting: ids,
            state: RingingOverlayState(ringingID: ringingAlarmID, held: heldRingingAlarm, nap: napSession),
            now: .now,
            libraryAlarm: { self.snapshot.library.alarm($0) },
            calendarAlarm: { id in
                self.snapshot.calendarAlarms.first { $0.id == id }?
                    .alarmForScheduling(now: .now, calendar: .current)
            }
        )
        let started = next.ringingID != nil && next.ringingID != previousID
        ringingAlarmID = next.presentedAlarm(
            libraryAlarm: { self.snapshot.library.alarm($0) },
            calendarAlarm: { id in
                self.snapshot.calendarAlarms.first { $0.id == id }?
                    .alarmForScheduling(now: .now, calendar: .current)
            }
        ) == nil ? nil : next.ringingID
        heldRingingAlarm = ringingAlarmID == nil ? nil : next.held
        if hadNap, next.nap == nil {
            clearNapSession()
        }
        deliverDueVideoNotices(alerting: ids, countingDown: countingDown)
        guard started, let id = ringingAlarmID else { return }
        noteRemoteAlarmFired(id)
        retireCalendarAlarms(rungIDs: [id])
    }

    private func retireCalendarAlarms(rungIDs: Set<UUID> = []) {
        let kept = CalendarFire.keeping(snapshot.calendarAlarms, now: .now, calendar: .current, rungIDs: rungIDs)
        guard kept != snapshot.calendarAlarms else { return }
        update { $0.calendarAlarms = kept }
    }

    private func reschedule(requestAccess: Bool) async {
        guard !suppressPermissionBanner else { return }
        retireOneTimeAlarms()
        if requestAccess {
            authorization = await coordinator.requestAccess()
        } else {
            authorization = coordinator.accessState()
        }
        let migrated = snapshot.library.alarms.map { OptionalAlarmDate.withoutPastDate($0, now: .now) }
        let sentMigrated = snapshot.sentAlarms.map { item -> SentAlarm in
            var copy = item
            copy.alarm = OptionalAlarmDate.withoutPastDate(copy.alarm, now: .now, preserveRingingMinute: false)
            return copy
        }
        if migrated != snapshot.library.alarms || sentMigrated != snapshot.sentAlarms {
            update {
                $0.library.alarms = migrated
                $0.sentAlarms = sentMigrated
            }
        }
        let listed = CollaborationPause.alarmsForSync(
            snapshot.library.alarms,
            profileID: snapshot.profile.id,
            grants: snapshot.permissions.grants
        )
        let calendar = CalendarFire.scheduled(snapshot.calendarAlarms, now: .now, calendar: .current)
        if let failure = await coordinator.sync(
            alarms: listed + calendar,
            customSounds: snapshot.customSounds,
            speakTime: speakTime
        ) {
            scheduleFailure = String(format: String(localized: "settings.systemAlarm.failed"), failure)
        } else {
            scheduleFailure = nil
        }
        refreshVideoNoticeArms()
    }

    func noteRemoteAlarmFired(_ id: UUID, at date: Date = .now) {
        guard let alarm = snapshot.library.alarm(id),
              case let .remote(senderID, _, commandID) = alarm.origin else { return }
        guard !snapshot.wakeTracking.contains(where: { $0.alarmID == id }) else { return }
        update {
            $0.wakeTracking.append(WakeTracking(
                alarmID: id,
                commandID: commandID,
                senderID: senderID,
                firedAt: date,
                snoozeCount: 0,
                dismissedAt: nil,
                reported: nil
            ))
        }
        Task { await publishDueWakeReports() }
    }

    func noteRemoteAlarmSnoozed(_ id: UUID) {
        guard snapshot.library.alarm(id)?.origin.isFromSomeoneElse == true else { return }
        update {
            guard let index = $0.wakeTracking.firstIndex(where: { $0.alarmID == id }) else { return }
            $0.wakeTracking[index].snoozeCount += 1
        }
        Task { await publishDueWakeReports() }
    }

    func noteRemoteAlarmDismissed(_ id: UUID, at date: Date = .now) {
        guard let alarm = snapshot.library.alarm(id),
              case let .remote(senderID, _, commandID) = alarm.origin else { return }
        update {
            if let index = $0.wakeTracking.firstIndex(where: { $0.alarmID == id }) {
                $0.wakeTracking[index].dismissedAt = date
            } else {
                $0.wakeTracking.append(WakeTracking(
                    alarmID: id,
                    commandID: commandID,
                    senderID: senderID,
                    firedAt: date,
                    snoozeCount: 0,
                    dismissedAt: date,
                    reported: nil
                ))
            }
        }
        Task { await publishDueWakeReports() }
    }

    private func publishDueWakeReports(now: Date = .now) async {
        if publishingWake {
            wakePublishAgain = true
            return
        }
        publishingWake = true
        defer {
            publishingWake = false
            if wakePublishAgain {
                wakePublishAgain = false
                Task { await publishDueWakeReports() }
            }
        }
        for tracking in snapshot.wakeTracking {
            let outcome = WakeReportPolicy.outcome(
                firedAt: tracking.firedAt,
                now: now,
                snoozeCount: tracking.snoozeCount,
                dismissedAt: tracking.dismissedAt
            )
            switch outcome {
            case .pending:
                continue
            case let .up(at):
                guard tracking.reported != .up else { continue }
                await sendWakeReport(tracking, status: .up, at: at)
            case .asleep:
                guard tracking.reported == nil else { continue }
                await sendWakeReport(tracking, status: .asleep, at: now)
            }
        }
        scheduleWakeCheck(now: now)
    }

    private func sendWakeReport(_ tracking: WakeTracking, status: WakeStatusKind, at date: Date) async {
        let name = await identityForSharing()?.displayName ?? snapshot.profile.displayName
        let report = WakeReport(
            id: UUID(),
            commandID: tracking.commandID,
            alarmID: tracking.alarmID,
            reporterID: snapshot.profile.id,
            reporterName: name,
            status: status,
            at: date
        )
        if let cloudKit {
            guard let grant = snapshot.permissions.grants.first(where: {
                $0.state == .active && $0.owner.id == tracking.senderID && $0.grantee?.id == snapshot.profile.id && $0.cloudKitRootRecordName != nil
            }) else { return }
            do {
                try await cloudKit.appendWakeReport(report, on: grant)
            } catch {
                unreachableGrantIDs.insert(grant.id)
                return
            }
        }
        update {
            guard let index = $0.wakeTracking.firstIndex(where: { $0.alarmID == tracking.alarmID }) else { return }
            $0.wakeTracking[index].reported = status
        }
    }

    private func scheduleWakeCheck(now: Date = .now) {
        wakeCheck?.cancel()
        let deadlines = snapshot.wakeTracking.compactMap { tracking -> Date? in
            guard tracking.reported == nil, tracking.dismissedAt == nil else { return nil }
            return tracking.firedAt.addingTimeInterval(WakeReportPolicy.asleepDelay)
        }
        guard let next = deadlines.min() else { return }
        let remaining = next.timeIntervalSince(now)
        let delay = remaining > 0 ? remaining : 60
        wakeCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.publishDueWakeReports()
        }
    }

    private func reloadSavedLibrary() -> Bool {
        switch store.load() {
        case .loaded(let loaded):
            snapshot = loaded
            restoringFromICloud = PersonalCloudAvailability.shouldBlockForRestore(snapshot: loaded, demo: false)
            recoverOrphanRingtones()
            restoreOwnName()
            return true
        case .missing:
            if snapshot.profile.displayName.isEmpty && snapshot.library.alarms.isEmpty {
                snapshot = LibrarySnapshot.empty(profile: Participant(id: UUID(), displayName: ""))
            }
            restoringFromICloud = PersonalCloudAvailability.shouldBlockForRestore(snapshot: snapshot, demo: false)
            recoverOrphanRingtones()
            restoreOwnName()
            return true
        case .unreadable:
            return false
        }
    }

    /// Writes the current list name next to each ringtone file. A placeholder left by an earlier recovery is not treated as a real name.
    private func rememberRingtoneNames(in directory: URL) {
        var sounds = snapshot.customSounds
        var changed = false
        for index in sounds.indices {
            guard !SoundLibraryEdit.isVoiceRecording(sounds[index].id) else { continue }
            let existing = RingtoneNames.load(soundID: sounds[index].id, in: directory)
            guard let record = RingtoneNames.recording(
                existing: existing,
                displayName: sounds[index].displayName,
                sourceFileName: sounds[index].sourceFileName
            ) else { continue }
            if existing != record {
                RingtoneNames.save(record, soundID: sounds[index].id, in: directory)
            }
            if sounds[index].sourceFileName != record.sourceName {
                sounds[index].sourceFileName = record.sourceName
                changed = true
            }
        }
        guard changed else { return }
        update { $0.customSounds = sounds }
    }

    private func recoverOrphanRingtones() {
        guard store.canPersist, let directory = try? SoundFiles.librarySoundsDirectory() else {
            recoveryActions = ["recovery skipped: saved library cannot be read"]
            return
        }
        rememberRingtoneNames(in: directory)
        let names = PersonalSoundFiles.filenames(in: directory)
        let stored = RingtoneNames.loadAll(in: directory)
        let plan = OrphanRingtoneRecovery.plan(
            filenames: names,
            existing: snapshot.customSounds,
            deletedIDs: snapshot.deletedSoundIDs,
            recoveredName: String(localized: "sound.recovered"),
            storedNames: stored
        )
        var added: [CustomSound] = []
        var lines: [String] = []
        if plan.actions.isEmpty {
            lines.append("recovery added nothing")
        }
        for action in plan.actions {
            switch action {
            case .add(let sound):
                added.append(sound)
                lines.append("added \(sound.filename) as \(sound.displayName)")
            case .rebuild(let sound, let boundedFilename):
                let source = directory.appendingPathComponent(boundedFilename)
                let destination = directory.appendingPathComponent(sound.filename)
                let rebuilt = (try? BoundedToneExtract.extractAudibleHead(from: source, to: destination)) == true
                    || VoiceFileCheck.byteCount(at: destination) > 0
                if rebuilt {
                    added.append(sound)
                    lines.append("rebuilt \(sound.filename) from \(boundedFilename) as \(sound.displayName)")
                } else {
                    lines.append("could not rebuild \(sound.filename) from \(boundedFilename)")
                }
            }
        }
        let mutations = lines.filter { $0 != "recovery added nothing" }
        if !mutations.isEmpty {
            recoveryActions = mutations
        } else if recoveryActions.isEmpty {
            recoveryActions = lines
        }
        let fresh = added.filter { sound in
            !snapshot.customSounds.contains { $0.id.caseInsensitiveCompare(sound.id) == .orderedSame }
        }
        guard !fresh.isEmpty else { return }
        update { snapshot in
            for sound in fresh where !snapshot.customSounds.contains(where: { $0.id.caseInsensitiveCompare(sound.id) == .orderedSame }) {
                snapshot.customSounds.append(sound)
            }
        }
        rememberRingtoneNames(in: directory)
        AlarmScheduleLog.append("recovered \(fresh.count) ringtone files")
    }

    private func watchProtectedData() {
        guard protectedDataObserver == nil else { return }
        protectedDataObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.start()
            }
        }
    }

    /// Keeps a custom default that is not on the phone yet until a backup has been read.
    /// After that, a missing ringtone falls back to the built-in sound and that choice is what gets backed up.
    private func settleDefaultSound(backupKnown: Bool) {
        guard store.canPersist else { return }
        let resolved = DefaultSoundRestore.resolved(
            stored: defaultAlarmSoundID,
            customIDs: Set(snapshot.customSounds.map(\.id)),
            backupKnown: backupKnown
        )
        guard resolved != defaultAlarmSoundID else { return }
        defaultAlarmSoundID = resolved
        DefaultAlarmSound.setSoundID(resolved, in: .standard)
        if backupKnown {
            notePersonalSettingsChanged()
        }
    }

    private func syncPersonalSoundFiles() async {
        guard let cloudKit, store.canPersist else { return }
        guard let directory = try? SoundFiles.librarySoundsDirectory() else { return }
        var remembered = PersonalSoundUploadMemory.load(from: .standard)
        for sound in snapshot.customSounds {
            for asset in PersonalSoundBackup.assets(for: sound) {
                let destination = directory.appendingPathComponent(asset.filename)
                let bytes = VoiceFileCheck.byteCount(at: destination)
                if bytes > 0 {
                    guard PersonalSoundBackup.needsUpload(recordName: asset.recordName, bytes: bytes, remembered: remembered) else { continue }
                    do {
                        try await cloudKit.savePersonalSound(file: destination, recordName: asset.recordName)
                        remembered[asset.recordName] = bytes
                        PersonalSoundUploadMemory.save(remembered, to: .standard)
                        AlarmScheduleLog.append("personal tone upload \(asset.recordName) \(bytes)")
                    } catch {
                        AlarmScheduleLog.append("personal tone upload \(asset.recordName) failed: \(error.localizedDescription)")
                    }
                } else {
                    do {
                        guard let file = try await cloudKit.fetchPersonalSound(recordName: asset.recordName) else { continue }
                        try PersonalSoundFiles.install(filename: asset.filename, from: file, in: directory)
                        AlarmScheduleLog.append("personal tone download \(asset.recordName) \(asset.filename)")
                    } catch {
                        AlarmScheduleLog.append("personal tone download \(asset.recordName) failed: \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    private func restoreOwnName() {
        if ownNames.load().isEmpty, let legacy = PersonName.nonempty(snapshot.profile.displayName) {
            ownNames.save(legacy)
        }
        guard let stored = PersonName.nonempty(ownNames.load()), stored != snapshot.profile.displayName else { return }
        snapshot.profile.displayName = stored
        if !suppressPermissionBanner {
            store.save(snapshot)
        }
    }

    /// Twoje imię when it is saved, otherwise the iCloud name. Nil when both are empty.
    private func identityForSharing() async -> Participant? {
        if let entered = PersonName.nonempty(ownNames.load()) {
            return Participant(id: snapshot.profile.id, displayName: entered)
        }
        let cloud = await cloudKit?.currentUserName()
        guard let name = PersonName.ownName(entered: nil, cloud: cloud) else { return nil }
        return Participant(id: snapshot.profile.id, displayName: name)
    }

    private func continueHeldAcceptIfNeeded() async {
        guard await identityForSharing() != nil else { return }
        if let metadata = heldShare {
            heldShare = nil
            await acceptCloudShare(metadata)
        } else if let url = heldURL {
            heldURL = nil
            await acceptShareLink(url)
        }
    }

    private func createReturnShareIfNeeded(for grant: ShareGrant) async throws {
        guard let cloudKit else { return }
        let existing = snapshot.permissions.grants
        guard MutualInvite.shouldCreateReturnShare(accepted: grant, profileID: snapshot.profile.id, existing: existing) else {
            return
        }
        guard let me = await identityForSharing() else {
            AlarmScheduleLog.append("return share skipped for \(grant.id.uuidString): no name")
            return
        }
        let previousStatus = shareStatus
        shareStatus = String(localized: "sharing.linking")
        defer { shareStatus = ShareLinkingStatus.afterStep(previous: previousStatus) }
        var draft = ShareGrant(
            id: UUID(),
            inviteCode: "",
            secret: UUID().uuidString,
            owner: Participant(id: me.id, displayName: me.displayName),
            grantee: nil,
            state: .pending,
            createdAt: .now,
            cloudKitRootRecordName: nil,
            cloudKitZoneName: nil,
            cloudKitOwnerName: nil
        )
        draft.inviteeName = PersonName.nonempty(grant.owner.displayName)
        draft.reciprocal = true
        draft.reciprocalForGrantID = grant.id
        let (shared, _) = try await cloudKit.createShare(for: draft)
        update { $0.permissions.replace(shared) }
        AlarmScheduleLog.append("return share created \(shared.id.uuidString) for \(grant.id.uuidString)")
        guard let url = InviteLinkPolicy.url(from: shared.inviteCode) else {
            AlarmScheduleLog.append("return share \(shared.id.uuidString) has no url")
            return
        }
        try await cloudKit.publishReturnInvite(url, on: grant)
        var published = grant
        published.returnInviteURL = url.absoluteString
        update { $0.permissions.replace(published) }
        AlarmScheduleLog.append("return url published on \(grant.id.uuidString)")
    }

    private func publishMissingReturnLinks() async {
        guard let cloudKit else { return }
        let me = snapshot.profile.id
        for back in snapshot.permissions.grants where back.reciprocal == true && back.owner.id == me && back.state != .revoked {
            guard let url = InviteLinkPolicy.url(from: back.inviteCode),
                  let originalID = back.reciprocalForGrantID,
                  var original = snapshot.permissions.grant(id: originalID),
                  InviteLinkPolicy.url(from: original.returnInviteURL ?? "") == nil else { continue }
            do {
                try await cloudKit.publishReturnInvite(url, on: original)
                original.returnInviteURL = url.absoluteString
                unreachableGrantIDs.remove(original.id)
                update { $0.permissions.replace(original) }
                AlarmScheduleLog.append("return url published on \(original.id.uuidString)")
            } catch {
                unreachableGrantIDs.insert(original.id)
                AlarmScheduleLog.append("return url publish failed on \(original.id.uuidString): \(error.localizedDescription)")
            }
        }
    }

    private func acceptReturnInvitesIfNeeded() async {
        guard !acceptingReturn, let cloudKit else { return }
        guard let url = MutualInvite.returnURLToAccept(in: snapshot.permissions.grants, profileID: snapshot.profile.id) else {
            return
        }
        guard let me = await identityForSharing() else { return }
        acceptingReturn = true
        defer { acceptingReturn = false }
        let previousStatus = shareStatus
        shareStatus = String(localized: "sharing.linking")
        defer { shareStatus = previousStatus }
        do {
            let grant = try await AsyncDeadline.run(seconds: 30) {
                try await cloudKit.accept(url: url, grantee: me)
            }
            update { $0.permissions.replace(grant) }
            grantsToSeal.insert(grant.id)
            AlarmScheduleLog.append("return url accepted \(grant.id.uuidString)")
        } catch {
            AlarmScheduleLog.append("return url accept failed: \(error.localizedDescription)")
        }
    }

    private func pushOwnName() async {
        guard let cloudKit, let name = PersonName.nonempty(ownNames.load()) else { return }
        for grant in snapshot.permissions.grants where grant.cloudKitRootRecordName != nil && grant.state != .revoked {
            let asOwner = grant.owner.id == snapshot.profile.id
            guard asOwner || grant.grantee?.id == snapshot.profile.id else { continue }
            try? await cloudKit.updateOwnName(name, on: grant, asOwner: asOwner)
        }
    }

    private func update(_ body: (inout LibrarySnapshot) -> Void) {
        guard store.canPersist else { return }
        let previous = snapshot
        var copy = snapshot
        body(&copy)
        let now = Date()
        if !suppressPermissionBanner {
            recordAlarmHistory(previous: previous.library.alarms, next: copy.library.alarms, at: now)
        }
        snapshot = copy
        if !suppressPermissionBanner {
            store.save(copy)
        }
        guard !applyingCloud, !suppressPermissionBanner else { return }
        personalRevisions.note(previous: previous, next: copy, now: now)
        personalRevisions.save(to: .standard)
        schedulePersonalPush()
    }

    /// Saves the own alarms from before this change, including when iCloud merge is about to replace them.
    /// The copy is written before the new library, so a crash cannot leave only the new times.
    private func recordAlarmHistory(previous: [Alarm], next: [Alarm], at now: Date) {
        let updated = AlarmHistoryLog.recording(
            previous: previous,
            next: next,
            into: alarmHistory,
            at: now,
            calendar: .current
        )
        guard updated != alarmHistory else { return }
        alarmHistory = updated
        alarmHistory.save(to: .standard)
    }

    func notePersonalSettingsChanged() {
        guard !applyingCloud, !suppressPermissionBanner else { return }
        personalRevisions.touchSettings(at: .now)
        personalRevisions.save(to: .standard)
        schedulePersonalPush()
    }

    private func schedulePersonalPush() {
        personalPush?.cancel()
        personalPush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await self?.syncPersonalCloud()
        }
    }

    private func syncPersonalCloud() async {
        guard store.canPersist else { return }
        guard AppConfig.activatesCloudKit, let cloudKit else {
            settleDefaultSound(backupKnown: true)
            return
        }
        do {
            let remote = try await cloudKit.fetchPersonalJSON()
            try await mergePersonalCloud(remoteJSON: remote, cloudKit: cloudKit, allowRetry: true)
            await syncPersonalSoundFiles()
            recoverOrphanRingtones()
            settleDefaultSound(backupKnown: true)
            iCloudNotice = nil
            await syncAlarmHistory(cloudKit: cloudKit)
        } catch {
            recoverOrphanRingtones()
            settleDefaultSound(backupKnown: false)
            iCloudNotice = String(localized: "icloud.unavailable")
        }
    }

    private func mergePersonalCloud(remoteJSON: String?, cloudKit: CloudKitSharingClient, allowRetry: Bool) async throws {
        let local = personalRevisions.document(
            from: snapshot,
            settings: PersonalSettingsStore.capture(
                profile: snapshot.profile,
                defaults: .standard,
                modifiedAt: personalRevisions.settingsModifiedAt
            )
        )
        let remote = remoteJSON.flatMap(PersonalCloudDocument.decode)
        let merged = remote.map { PersonalCloudDocument.merge(local: local, remote: $0) } ?? local
        let localJSON = PersonalCloudDocument.json(local)
        let mergedJSON = PersonalCloudDocument.json(merged)
        if mergedJSON != localJSON {
            applyPersonalCloud(merged)
        }
        guard let mergedJSON, mergedJSON != remoteJSON else { return }
        do {
            try await cloudKit.savePersonalJSON(mergedJSON)
        } catch let conflict as PersonalCloudConflict where allowRetry {
            try await mergePersonalCloud(remoteJSON: conflict.serverJSON, cloudKit: cloudKit, allowRetry: false)
        }
    }

    private func applyPersonalCloud(_ document: PersonalCloudDocument) {
        applyingCloud = true
        defer { applyingCloud = false }
        let fresh = document.applying(to: snapshot)
        let adoptProfile = snapshot.library.alarms.isEmpty && snapshot.permissions.grants.isEmpty
        update { snapshot in
            snapshot.library = fresh.library
            snapshot.friendGroups = fresh.friendGroups
            snapshot.permissions.grants = fresh.permissions.grants
            snapshot.sentAlarms = fresh.sentAlarms
            snapshot.calendarAlarms = fresh.calendarAlarms
            snapshot.customSounds = fresh.customSounds
            snapshot.deletedSoundIDs = fresh.deletedSoundIDs
            snapshot.profile.displayName = fresh.profile.displayName
            if adoptProfile {
                snapshot.profile.id = document.settings.profileID
            }
        }
        PersonalSettingsStore.apply(document.settings, defaults: .standard)
        speakTime = document.settings.speakTime
        defaultAlarmSoundID = document.settings.defaultSoundID
        DefaultAlarmSound.setSoundID(document.settings.defaultSoundID, in: .standard)
        defaultSnoozeMinutes = document.settings.snoozeMinutes
        napMinutes = document.settings.napMinutes
        napSoundID = document.settings.napSoundID
        if let name = PersonName.nonempty(document.settings.displayName) {
            ownNames.save(name)
        }
        appearanceRevision += 1
        personalRevisions = PersonalRevisions(document: document)
        personalRevisions.save(to: .standard)
        Task { await reschedule(requestAccess: false) }
    }

    /// Uploads earlier alarm copies on their own record. A failure here does not change the personal-library sync.
    private func syncAlarmHistory(cloudKit: CloudKitSharingClient) async {
        do {
            let remoteJSON = try await cloudKit.fetchAlarmHistoryJSON()
            try await mergeAlarmHistory(remoteJSON: remoteJSON, cloudKit: cloudKit, allowRetry: true)
        } catch {
            AlarmScheduleLog.append("alarm history sync failed: \(error.localizedDescription)")
        }
    }

    private func mergeAlarmHistory(remoteJSON: String?, cloudKit: CloudKitSharingClient, allowRetry: Bool) async throws {
        guard let merged = AlarmHistoryLog.merging(
            local: alarmHistory,
            remoteJSON: remoteJSON,
            now: .now,
            calendar: .current
        ) else {
            return
        }
        alarmHistory = merged
        alarmHistory.save(to: .standard)
        guard !merged.versions.isEmpty || remoteJSON != nil else { return }
        guard let mergedJSON = AlarmHistoryLog.json(merged), mergedJSON != remoteJSON else { return }
        do {
            try await cloudKit.saveAlarmHistoryJSON(mergedJSON)
        } catch let conflict as AlarmHistoryConflict where allowRetry {
            try await mergeAlarmHistory(remoteJSON: conflict.serverJSON, cloudKit: cloudKit, allowRetry: false)
        }
    }

    private func updateInvite() -> ShareGrant {
        var created: ShareGrant?
        update { snapshot in
            created = snapshot.permissions.createInvite(
                owner: snapshot.profile,
                now: .now,
                code: InviteCode.make(),
                secret: UUID().uuidString
            )
        }
        return created ?? snapshot.permissions.grants.last!
    }
}

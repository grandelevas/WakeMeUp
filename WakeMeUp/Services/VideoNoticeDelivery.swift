import Foundation
import UserNotifications

/// Posts the recorded-video notification and waits until the system has accepted it.
/// The AlarmKit Stop button runs without opening the app, so this must finish before that intent returns.
enum VideoNoticeDelivery {
    static func announce(
        alarmID: UUID,
        alarms: [Alarm]?,
        defaults: UserDefaults = .standard
    ) async {
        let parent = SpokenTimeFamily.parent(of: alarmID) ?? alarmID
        let library = alarms ?? LibraryStore(url: LibraryStore.applicationSupportURL()).load()?.library.alarms ?? []
        let arms = VideoMessageNotice.load(defaults: defaults)
        let report = VideoMessageNotice.stopReport(
            alarmID: parent,
            alarms: library,
            arms: arms,
            fileURL: { VideoFiles.url(id: $0) },
            byteCount: { VideoFileCheck.byteCount(at: $0) }
        )
        AlarmScheduleLog.append(report.logLine, defaults: defaults)
        guard report.shouldPost, let fileID = report.videoFileID else { return }
        let arm = VideoNoticeArm(alarmID: parent, videoFileID: fileID, label: report.label, fireAt: Date())
        let outcome = await post(arm)
        AlarmScheduleLog.append("video stop \(parent.uuidString) notification \(outcome)", defaults: defaults)
        guard outcome == "posted" else { return }
        var remaining = VideoMessageNotice.load(defaults: defaults)
        remaining.removeAll { $0.alarmID == parent }
        VideoMessageNotice.save(remaining, defaults: defaults)
    }

    static func post(_ arm: VideoNoticeArm) async -> String {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var allowed = settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
            || settings.authorizationStatus == .ephemeral
        if settings.authorizationStatus == .notDetermined {
            allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }
        guard allowed else {
            return "not authorized (\(settings.authorizationStatus.rawValue))"
        }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "video.notice.title")
        let name = arm.label.isEmpty ? String(localized: "alarm.defaultLabel") : arm.label
        content.body = String(format: String(localized: "video.notice.body"), name)
        content.sound = .default
        content.userInfo = [
            VideoMessageNotice.userInfoKey: arm.alarmID.uuidString,
            "alarmID": arm.alarmID.uuidString,
            VideoMessageNotice.fileInfoKey: arm.videoFileID
        ]
        let request = UNNotificationRequest(
            identifier: VideoMessageNotice.identifier(alarmID: arm.alarmID),
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
            return "posted"
        } catch {
            return "add failed: \(error.localizedDescription)"
        }
    }
}

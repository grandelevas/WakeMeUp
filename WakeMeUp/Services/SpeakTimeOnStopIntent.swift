import AlarmKit
import AppIntents
import Foundation

/// The system's Stop button. It ends the alarm. The time is spoken by the alarm sound itself.
struct SpeakTimeOnStopIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop alarm"
    static var description = IntentDescription("Stops the alarm and cancels the next ring.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Alarm ID")
    var alarmID: String

    init() { alarmID = "" }

    init(alarmID: String) { self.alarmID = alarmID }

    func perform() async throws -> some IntentResult {
        if let identifier = UUID(uuidString: alarmID) {
            await MainActor.run { AlarmManagerBridge.cancelRepeats(of: identifier) }
            if let model = await MainActor.run(body: { AppRuntime.model }) {
                await model.dismissAlarmFromSystem(identifier)
            } else {
                await VideoNoticeDelivery.announce(alarmID: identifier, alarms: nil)
            }
        }
        return .result()
    }
}

enum AlarmManagerBridge {
    @MainActor
    static func cancelRepeats(of identifier: UUID) {
        let parent = SpokenTimeFamily.parent(of: identifier) ?? identifier
        try? AlarmManager.shared.stop(id: identifier)
        if parent != identifier { try? AlarmManager.shared.stop(id: parent) }
        RepeatSuppression.record(parent)
        var extras = AlarmKitRoster.chainIDs(parent: parent)
        extras.insert(RepeatFollowUp.id(parent: parent))
        extras.formUnion(SpokenTimeFamily.companions(of: parent))
        for id in extras {
            try? AlarmManager.shared.stop(id: id)
            try? AlarmManager.shared.cancel(id: id)
        }
        var map = SpokenTimeFamily.load()
        map[parent] = nil
        SpokenTimeFamily.save(map)
        RepeatFollowUpPlan.clear(parent: parent)
    }
}

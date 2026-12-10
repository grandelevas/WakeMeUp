import SwiftUI

struct AlarmHistorySection: View {
    @Environment(AppModel.self) private var model
    @State private var pendingVersionID: UUID?

    var body: some View {
        Section {
            if model.alarmHistory.versions.isEmpty {
                Text("alarmHistory.empty")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.alarmHistory.versions) { version in
                    Button {
                        pendingVersionID = version.id
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(version.capturedAt.formatted(date: .abbreviated, time: .shortened))
                                    .foregroundStyle(.primary)
                                Text(times(of: version))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Text(String(format: String(localized: "alarmHistory.count"), version.alarms.count))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                if version.beforeMassChange {
                                    Text("alarmHistory.beforeMany")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            Text("alarmHistory.restore")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .accessibilityIdentifier("alarm-history-\(version.id.uuidString)")
                }
            }
        } header: {
            Text("alarmHistory.title")
        } footer: {
            if model.usesCloudKit {
                Text("alarmHistory.footer")
            } else {
                Text("alarmHistory.footer.local")
            }
        }
        .accessibilityIdentifier("alarm-history-section")
        .alert("alarmHistory.confirm.title", isPresented: confirmPresented, presenting: pendingVersion) { version in
            Button("alarmHistory.restore") {
                model.restoreAlarmHistory(id: version.id)
            }
            Button("alarm.cancel", role: .cancel) {}
        } message: { version in
            Text(confirmation(for: version))
        }
    }

    private var confirmPresented: Binding<Bool> {
        Binding(
            get: { pendingVersionID != nil },
            set: { if !$0 { pendingVersionID = nil } }
        )
    }

    private var pendingVersion: AlarmHistoryVersion? {
        guard let pendingVersionID else { return nil }
        return model.alarmHistory.versions.first { $0.id == pendingVersionID }
    }

    private func confirmation(for version: AlarmHistoryVersion) -> String {
        let plan = AlarmHistoryRestore.plan(
            version: version,
            alarms: model.library.alarms,
            groups: model.library.groups,
            calendar: .current
        )
        return String(
            format: String(localized: "alarmHistory.confirm.body"),
            plan.updatedCount,
            plan.newerOwnCount,
            plan.removedCount
        )
    }

    private func times(of version: AlarmHistoryVersion) -> String {
        let sorted = version.alarms.sorted { lhs, rhs in
            if lhs.hour != rhs.hour { return lhs.hour < rhs.hour }
            if lhs.minute != rhs.minute { return lhs.minute < rhs.minute }
            return lhs.label < rhs.label
        }
        let shown = sorted.prefix(3).map { alarm in
            let parts = ClockFormat.parts(
                hour: alarm.hour,
                minute: alarm.minute,
                locale: .current,
                timeZone: .current
            )
            return parts.period.isEmpty ? parts.time : "\(parts.time) \(parts.period)"
        }
        let extra = sorted.count - shown.count
        if extra > 0 {
            return shown.joined(separator: ", ") + " +\(extra)"
        }
        return shown.joined(separator: ", ")
    }
}

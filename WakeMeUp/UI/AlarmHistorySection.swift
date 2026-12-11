import SwiftUI

/// Earlier alarm copies. The title row starts collapsed and opens the whole section.
struct AlarmHistorySection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingVersionID: UUID?
    @State private var expanded: Bool

    init(startsExpanded: Bool = false) {
        _pendingVersionID = State(initialValue: nil)
        _expanded = State(initialValue: startsExpanded)
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    toggle()
                } label: {
                    HStack(alignment: .center, spacing: 8) {
                        Text("alarmHistory.title")
                            .font(.body)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .contentTransition(.symbolEffect(.replace))
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .tint(.primary)
                .accessibilityIdentifier("alarm-history-disclosure")
                .accessibilityLabel(Text("alarmHistory.title"))
                .accessibilityValue(expanded ? Text("settings.help.expanded") : Text("settings.help.collapsed"))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)

            if expanded {
                manualSaveButton
            }
            if expanded, model.alarmHistory.versions.isEmpty {
                Text("alarmHistory.empty")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if expanded, !model.alarmHistory.versions.isEmpty {
                ForEach(listedVersions) { version in
                    copyRow(version)
                }
            }
            if expanded {
                SettingsHelpDisclosure(
                    text: LocalizedStringKey(model.usesCloudKit ? "alarmHistory.footer" : "alarmHistory.footer.local"),
                    identifier: "alarm-history-help",
                    topic: "alarmHistory.title"
                )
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

    private var manualSaveButton: some View {
        Button {
            model.saveManualAlarmHistory()
        } label: {
            Group {
                if model.alarmHistory.manualCopy == nil {
                    Text("alarmHistory.manual.save")
                } else {
                    Text("alarmHistory.manual.update")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("alarm-history-manual-save")
    }

    private func copyRow(_ version: AlarmHistoryVersion) -> some View {
        Button {
            pendingVersionID = version.id
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if version.manual {
                        Text("alarmHistory.manual.mark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(manualWhen(version))
                            .foregroundStyle(.primary)
                    } else {
                        Text(version.capturedAt.formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.primary)
                    }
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

    private func toggle() {
        if reduceMotion {
            expanded.toggle()
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                expanded.toggle()
            }
        }
    }

    private var confirmPresented: Binding<Bool> {
        Binding(
            get: { pendingVersionID != nil },
            set: { if !$0 { pendingVersionID = nil } }
        )
    }

    /// The manual copy stays at the top. The other copies stay newest first.
    private var listedVersions: [AlarmHistoryVersion] {
        model.alarmHistory.versions.sorted { lhs, rhs in
            if lhs.manual != rhs.manual { return lhs.manual }
            if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt > rhs.capturedAt }
            return lhs.id.uuidString > rhs.id.uuidString
        }
    }

    private var pendingVersion: AlarmHistoryVersion? {
        guard let pendingVersionID else { return nil }
        return model.alarmHistory.versions.first { $0.id == pendingVersionID }
    }

    private func manualWhen(_ version: AlarmHistoryVersion) -> String {
        String(
            format: String(localized: "alarmHistory.manual.when"),
            version.capturedAt.formatted(date: .abbreviated, time: .shortened)
        )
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

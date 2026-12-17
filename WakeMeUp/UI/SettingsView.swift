import SwiftUI
import UIKit

struct SettingsView: View {
    var focus: SettingsFocus? = nil
    @Environment(AppModel.self) private var model
    @Environment(SubscriptionStore.self) private var subscriptions
    @Environment(AppearanceSettings.self) private var appearance
    @Environment(\.appAccent) private var appAccent
    @State private var alarmSoundPreview = SoundPreviewPlayer()
    @State private var napPreview = SoundPreviewPlayer()
    @State private var page: SettingsPage?
    @State private var appliedFocus = false
    @State private var importingDefaultSound = false

    var body: some View {
        ScrollViewReader { proxy in
        Form {
            if let notice = model.iCloudNotice {
                Section {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Text("settings.tagline")
                    .font(.title3.weight(.semibold))
                Text(version)
                    .foregroundStyle(.secondary)
                NavigationLink("settings.history") {
                    ReleaseNotesView()
                }
                NavigationLink("diagnostics.title") {
                    DiagnosticsView()
                }
                NavigationLink("onboarding.how.title") {
                    HowItWorksView()
                }
            }
            .id(SettingsSection.appInfo)
            subscriptionSection
                .id(SettingsSection.subscription)
            appearanceSection
                .id(SettingsSection.appearance)
            Section {
                Toggle(isOn: Binding(
                    get: { model.speakTime },
                    set: { model.setSpeakTime($0) }
                )) {
                    Text("settings.speakTime")
                }
                SettingsHelpDisclosure(
                    text: "settings.speakTime.help",
                    identifier: "settings-speak-time-help",
                    topic: "settings.speakTime"
                )
            }
            .id(SettingsSection.speakTime)
            Section("settings.defaultSnooze") {
                Stepper(
                    value: Binding(
                        get: { model.defaultSnoozeMinutes },
                        set: { model.setDefaultSnoozeMinutes($0) }
                    ),
                    in: DefaultSnooze.minimumMinutes...DefaultSnooze.maximumMinutes
                ) {
                    Text(String(format: String(localized: "alarm.snooze.minutes"), model.defaultSnoozeMinutes))
                }
                SettingsHelpDisclosure(
                    text: "settings.defaultSnooze.help",
                    identifier: "settings-default-snooze-help",
                    topic: "settings.defaultSnooze"
                )
            }
            .id(SettingsSection.defaultSnooze)
            SoundChoiceList(
                soundID: Binding(
                    get: { model.defaultAlarmSoundID },
                    set: { model.setDefaultAlarmSoundID($0) }
                ),
                preview: alarmSoundPreview,
                showsImport: SettingsSoundImport.showsOnDefaultSound,
                title: "settings.defaultSound",
                footer: "settings.defaultSound.help",
                footerIdentifier: "settings-default-sound-help",
                footerTopic: "settings.defaultSound",
                importAccessibilityIdentifier: "settings-import-sound",
                onImport: { importingDefaultSound = true }
            )
            .id(SettingsSection.defaultSound)
            SoundChoiceList(
                soundID: Binding(
                    get: { model.napSoundID },
                    set: { model.setNapSoundID($0) }
                ),
                preview: napPreview,
                showsImport: SettingsSoundImport.showsOnNapSound,
                title: "nap.sound"
            )
            .id(SettingsSection.napSound)
            Section("settings.alarmAccess") {
                LabeledContent("settings.alarmAccess", value: accessText)
                if model.authorization == .denied {
                    Text("settings.systemAlarm.fallback")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("settings.open") {
                        openSystemSettings()
                    }
                } else if model.authorization != .authorized {
                    Button("settings.allow") {
                        Task { await model.allowAlarms() }
                    }
                }
                if let failure = model.scheduleFailure {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .id(SettingsSection.alarmAccess)
            Section {
                LabeledContent(
                    "settings.notifications",
                    value: model.notificationAllowed ? String(localized: "settings.alarmAccess.authorized") : String(localized: "settings.alarmAccess.denied")
                )
                SettingsHelpDisclosure(
                    text: "settings.notifications.help",
                    identifier: "settings-notifications-help",
                    topic: "settings.notifications"
                )
            }
            .id(SettingsSection.notifications)
            Section("settings.backend") {
                Text(model.usesCloudKit ? "settings.backend.cloudkit" : "settings.backend.preview")
            }
            .id(SettingsSection.backend)
            Section("settings.about") {
                SettingsHelpDisclosure(
                    text: "settings.about.body",
                    identifier: "settings-about-help",
                    topic: "settings.about"
                )
            }
            .id(SettingsSection.about)
            Section("settings.privacy") {
                SettingsHelpDisclosure(
                    text: "settings.privacy.body",
                    identifier: "settings-privacy-help",
                    topic: "settings.privacy"
                )
            }
            .id(SettingsSection.privacy)
            AlarmHistorySection(startsExpanded: focus == .section(.alarmHistory))
                .id(SettingsSection.alarmHistory)
        }
        .navigationTitle("settings.title")
        .accessibilityIdentifier("settings-screen")
        .navigationDestination(item: $page) { page in
            settingsPage(page)
        }
        .onAppear { reveal(proxy) }
        .soundFileImporter(isPresented: $importingDefaultSound) { importedID in
            let next = SettingsSoundImport.defaultSoundID(
                afterImporting: importedID,
                currentDefault: model.defaultAlarmSoundID
            )
            guard next != model.defaultAlarmSoundID else { return }
            model.setDefaultAlarmSoundID(next)
        }
        .onDisappear {
            alarmSoundPreview.stop()
            napPreview.stop()
        }
        }
    }

    @ViewBuilder
    private func settingsPage(_ page: SettingsPage) -> some View {
        switch page {
        case .releaseNotes:
            ReleaseNotesView()
        case .diagnostics:
            DiagnosticsView()
        case .howItWorks:
            HowItWorksView()
        case .subscription:
            SubscriptionView()
        }
    }

    private var subscriptionSection: some View {
        Section {
            NavigationLink("settings.subscription") {
                SubscriptionView()
            }
            .accessibilityIdentifier("settings-subscription")
            Button("settings.subscription.manage") {
                Task { await subscriptions.manage() }
            }
            .accessibilityIdentifier("settings-subscription-manage")
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        guard !appliedFocus, let focus else { return }
        appliedFocus = true
        switch focus {
        case .page(let page):
            DispatchQueue.main.async { self.page = page }
        case .section(let section):
            DispatchQueue.main.async {
                proxy.scrollTo(section, anchor: .top)
            }
        }
    }

    @ViewBuilder
    private var appearanceSection: some View {
        Section("settings.appearance") {
            Picker("settings.appearance.theme", selection: Binding(
                get: { appearance.theme },
                set: { theme in
                    appearance.theme = theme
                    appearance.persist()
                    model.notePersonalSettingsChanged()
                }
            )) {
                ForEach(AppTheme.allCases) { theme in
                    Text(theme.title).tag(theme)
                }
            }
            .pickerStyle(.segmented)
            VStack(alignment: .leading, spacing: 8) {
                Text("settings.appearance.accent")
                    .font(.subheadline)
                ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(AppAccent.allCases) { accent in
                        Button {
                            appearance.accent = accent
                            appearance.persist()
                            model.notePersonalSettingsChanged()
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(accent.color)
                                    .frame(width: 28, height: 28)
                                if appearance.accent == accent {
                                    Image(systemName: "checkmark")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(accent.title))
                        .accessibilityAddTraits(appearance.accent == accent ? .isSelected : AccessibilityTraits())
                    }
                }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("settings.appearance.icon")
                    .font(.subheadline)
                HStack(spacing: 12) {
                    ForEach(AppIconChoice.allCases) { icon in
                        Button {
                            appearance.chooseIcon(icon)
                        } label: {
                            VStack(spacing: 4) {
                                Image(icon.preview)
                                    .resizable()
                                    .frame(width: 52, height: 52)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .overlay {
                                        if appearance.icon == icon {
                                            RoundedRectangle(cornerRadius: 12)
                                                .stroke(appAccent, lineWidth: 3)
                                        }
                                    }
                                Text(icon.title)
                                    .font(.caption2)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(icon.title))
                    }
                }
                if let iconMessage = appearance.iconMessage {
                    Text(iconMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var accessText: String {
        switch model.authorization {
        case .authorized: String(localized: "settings.systemAlarm.on")
        case .denied: String(localized: "settings.systemAlarm.denied")
        case .notDetermined: String(localized: "settings.systemAlarm.ask")
        case .unknown: String(localized: "settings.alarmAccess.unknown")
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(String(localized: "settings.version")) \(short) (\(build))"
    }
}

struct OpenSettingsLink: View {
    var body: some View {
        NavigationLink {
            SettingsView()
        } label: {
            Image(systemName: "gearshape")
        }
        .accessibilityLabel("settings.title")
        .accessibilityIdentifier("open-settings")
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

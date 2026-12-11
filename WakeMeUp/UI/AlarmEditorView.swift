import SwiftUI

struct AlarmEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSearchRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AlarmDraft
    @State private var time: Date
    @State private var importing = false
    @State private var preview = SoundPreviewPlayer()
    @State private var recorder = VoiceClipRecorder()
    @State private var installedVoiceID: String?
    @State private var showVoiceTip = false

    init(draft: AlarmDraft) {
        _draft = State(initialValue: draft)
        _time = State(initialValue: Self.date(hour: draft.hour, minute: draft.minute))
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            Form {
                DatePicker("alarm.label", selection: $time, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    .onChange(of: time) { _, newValue in
                        let calendar = Calendar.current
                        draft.hour = calendar.component(.hour, from: newValue)
                        draft.minute = calendar.component(.minute, from: newValue)
                    }
                    .id(AlarmEditorAnchor.time.rawValue)

                Section("alarm.repeat") {
                    DayPicker(selection: $draft.repeatDays)
                    Text(repeatSummary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .id(AlarmEditorAnchor.repeatDays.rawValue)

                if draft.repeatDays.isEmpty {
                    Section {
                        Toggle("alarm.date.toggle", isOn: $draft.dateEnabled)
                        if draft.dateEnabled {
                            DatePicker("alarm.date", selection: $draft.scheduledDay, displayedComponents: .date)
                                .datePickerStyle(.graphical)
                                .labelsHidden()
                        }
                    } footer: {
                        Text("alarm.date.help")
                    }
                    .id(AlarmEditorAnchor.date.rawValue)
                }

                Section("alarm.label") {
                    TextField("alarm.defaultLabel", text: $draft.label)
                }
                .id("demo-label")

                Section("alarm.note") {
                    TextField("alarm.note.placeholder", text: $draft.note, axis: .vertical)
                        .lineLimit(3...8)
                        .onChange(of: draft.note) { _, newValue in
                            if newValue.count > AlarmNote.maxCharacters {
                                draft.note = String(newValue.prefix(AlarmNote.maxCharacters))
                            }
                        }
                    Text("\(draft.note.count)/\(AlarmNote.maxCharacters)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .id(AlarmEditorAnchor.note.rawValue)

                voiceSection
                    .id("demo-voice")

                VideoMessageSection(videoID: draft.videoFileID) { id in
                    draft.videoFileID = id
                }
                .id(AlarmEditorAnchor.video.rawValue)

                SoundChoiceList(soundID: $draft.soundID, preview: preview, showsImport: true) {
                    importing = true
                }
                .id(AlarmEditorAnchor.sound.rawValue)

                Section {
                    Toggle("alarm.snooze", isOn: $draft.snoozeEnabled)
                    if draft.snoozeEnabled {
                        Stepper(value: $draft.snoozeMinutes, in: 1...30) {
                            Text(String(format: String(localized: "alarm.snooze.minutes"), draft.snoozeMinutes))
                        }
                    }
                }
                .id(AlarmEditorAnchor.snooze.rawValue)

                Section("alarm.group") {
                    Picker("alarm.group", selection: $draft.groupID) {
                        Text("alarm.noneGroup").tag(UUID?.none)
                        ForEach(model.library.groups) { group in
                            Text(group.name).tag(Optional(group.id))
                        }
                    }
                    if let groupID = draft.groupID, model.library.group(groupID)?.isEnabled == false {
                        Text("alarm.groupOff")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .id(AlarmEditorAnchor.group.rawValue)

                Section {
                    TextField("alarm.song.placeholder", text: $draft.songText)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    if !draft.songIsValid {
                        Text("song.invalid")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("alarm.song")
                } footer: {
                    Text("alarm.song.help")
                }
                .id(AlarmEditorAnchor.song.rawValue)

                if !draft.isNew, model.editingSentCommandID == nil {
                    Section {
                        Button("alarm.delete", role: .destructive) {
                            preview.stop()
                            model.delete(alarmID: draft.id)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(draft.isNew ? "editor.title.new" : "editor.title.edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("alarm.cancel") {
                        preview.stop()
                        recorder.stop()
                        model.closeEditor()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("alarm.save") {
                        preview.stop()
                        model.save(draft: draft)
                    }
                    .disabled(!draft.songIsValid)
                }
            }
            .soundFileImporter(isPresented: $importing) { id in
                draft.soundID = id
                playPreview(of: id)
            }
            .onAppear {
                if let anchor = router.editorAnchor {
                    router.editorAnchor = nil
                    DispatchQueue.main.async {
                        proxy.scrollTo(anchor.rawValue, anchor: .top)
                    }
                }
                if LaunchConfiguration.seedDemo, LaunchConfiguration.screen == .editor {
                    DispatchQueue.main.async {
                        proxy.scrollTo("demo-voice", anchor: UnitPoint(x: 0.5, y: 0.28))
                    }
                }
                showVoiceTip = savedVoiceURL == nil && OnboardingStore.shouldShowVoiceTip(
                    demo: model.suppressPermissionBanner,
                    defaults: .standard
                )
            }
            .onDisappear {
                preview.stop()
                recorder.stop()
            }
            }
        }
        .accessibilityIdentifier("alarm-editor")
    }

    private var voiceSection: some View {
        Section("sharing.voice.title") {
            VoiceRecorderPanel(
                recorder: recorder,
                preview: preview,
                savedURL: savedVoiceURL,
                help: "alarm.voice.help",
                voiceTipPresented: $showVoiceTip,
                onUse: { url in
                    if let previous = installedVoiceID {
                        model.removeLocalVoice(previous)
                    }
                    if let id = model.installLocalVoice(url) {
                        installedVoiceID = id
                        draft.soundID = id
                    }
                },
                onClear: {
                    preview.stop()
                    if let previous = installedVoiceID {
                        model.removeLocalVoice(previous)
                        installedVoiceID = nil
                    }
                    recorder.discard()
                    draft.soundID = VoiceRemoval.sound(
                        afterClearing: draft.soundID,
                        fallback: model.soundForNewAlarm()
                    )
                }
            )
        }
    }

    private var savedVoiceURL: URL? {
        guard draft.soundID.hasPrefix("voice-") else { return nil }
        return SoundFiles.previewURL(for: draft.soundID, customSounds: model.customSounds)
    }

    private func playPreview(of id: String) {
        guard let url = SoundFiles.previewURL(for: id, customSounds: model.customSounds) else {
            preview.stop()
            return
        }
        preview.play(
            id: id,
            url: url,
            cap: id.hasPrefix("voice-") ? VoiceClipPolicy.maxSeconds : SoundPreviewPolicy.maximumDuration
        )
    }

    private var repeatSummary: String {
        switch RepeatPatternClassifier.classify(Array(draft.repeatDays)) {
        case .never:
            AlarmDateLabel.text(
                for: AlarmFireMoment.combining(
                    day: draft.scheduledDay,
                    hour: draft.hour,
                    minute: draft.minute,
                    calendar: .current
                ),
                locale: .current,
                calendar: .current
            )
        case .everyDay: String(localized: "repeat.everyDay")
        case .weekdays: String(localized: "repeat.weekdays")
        case .weekends: String(localized: "repeat.weekends")
        case .custom:
            Weekday.sorted(draft.repeatDays, calendar: .current)
                .map { $0.veryShortSymbol(calendar: .current) }
                .joined(separator: " ")
        }
    }

    private static func date(hour: Int, minute: Int) -> Date {
        var components = Calendar.current.dateComponents([.year, .month, .day], from: .now)
        components.hour = hour
        components.minute = minute
        return Calendar.current.date(from: components) ?? .now
    }
}

struct DayPicker: View {
    @Binding var selection: Set<Weekday>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ForEach(RepeatPreset.allCases, id: \.self) { preset in
                    RepeatPresetChip(preset: preset, selection: $selection)
                }
            }
            WeekdayCircles(selection: $selection)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RepeatPresetChip: View {
    @Environment(\.appAccent) private var appAccent
    let preset: RepeatPreset
    @Binding var selection: Set<Weekday>

    private var selected: Bool {
        RepeatPatternClassifier.selectedPreset(selection) == preset
    }

    var body: some View {
        Button {
            selection = RepeatPatternClassifier.toggle(preset, in: selection)
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(fill, in: Capsule())
                .foregroundStyle(foreground)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(traits)
    }

    private var title: LocalizedStringKey {
        switch preset {
        case .everyDay: "repeat.everyDay"
        case .weekdays: "repeat.weekdays"
        case .weekends: "repeat.weekends"
        }
    }

    private var identifier: String {
        switch preset {
        case .everyDay: "repeat-every-day"
        case .weekdays: "repeat-weekdays"
        case .weekends: "repeat-weekend"
        }
    }

    private var fill: Color {
        selected ? appAccent : Color.secondary.opacity(0.15)
    }

    private var foreground: Color {
        selected ? .white : .primary
    }

    private var traits: AccessibilityTraits {
        selected ? .isSelected : []
    }
}

private struct WeekdayCircles: View {
    @Binding var selection: Set<Weekday>

    var body: some View {
        let calendar = Calendar.current
        HStack {
            ForEach(Weekday.ordered(calendar: calendar)) { day in
                WeekdayCircle(day: day, calendar: calendar, selection: $selection)
            }
        }
    }
}

private struct WeekdayCircle: View {
    @Environment(\.appAccent) private var appAccent
    let day: Weekday
    let calendar: Calendar
    @Binding var selection: Set<Weekday>

    private var selected: Bool {
        selection.contains(day)
    }

    var body: some View {
        Button {
            if selected {
                selection.remove(day)
            } else {
                selection.insert(day)
            }
        } label: {
            Text(day.veryShortSymbol(calendar: calendar))
                .font(.subheadline.weight(.semibold))
                .frame(width: 36, height: 36)
                .background(fill, in: Circle())
                .foregroundStyle(foreground)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.rawValue)
    }

    private var fill: Color {
        selected ? appAccent : Color.secondary.opacity(0.15)
    }

    private var foreground: Color {
        selected ? .white : .primary
    }
}


import SwiftUI

struct SoundChoiceList: View {
    @Environment(AppModel.self) private var model
    @Binding var soundID: String
    var preview: SoundPreviewPlayer
    var showsImport: Bool = false
    var title: LocalizedStringKey = "alarm.sound"
    var footer: LocalizedStringKey? = nil
    var footerIdentifier: String = "sound-choice-help"
    var footerTopic: String = "alarm.sound"
    /// Set only where this list needs its own identifier. Other import buttons stay as they are.
    var importAccessibilityIdentifier: String? = nil
    var onImport: () -> Void = {}
    @State private var renaming: CustomSound?
    @State private var renameText = ""

    var body: some View {
        Section(title) {
            Picker("alarm.sound", selection: pickerSelection) {
                ForEach(optionIDs, id: \.self) { id in
                    Text(label(for: id)).tag(id as String)
                }
            }
            .pickerStyle(.menu)
            if showsImport {
                importButton
            }
            if let custom = selectedCustom {
                Button("sound.rename") {
                    renameText = custom.displayName
                    renaming = custom
                }
                Button("sound.delete", role: .destructive) {
                    delete(custom)
                }
            }
            if let footer {
                SettingsHelpDisclosure(
                    text: footer,
                    identifier: footerIdentifier,
                    topic: footerTopic
                )
            }
        }
        .alert("sound.rename", isPresented: renamePresented) {
            TextField("sound.rename.placeholder", text: $renameText)
            Button("alarm.save") {
                if let renaming {
                    model.renameCustomSound(renaming.id, to: renameText)
                }
                self.renaming = nil
            }
            .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("alarm.cancel", role: .cancel) { renaming = nil }
        }
    }

    @ViewBuilder
    private var importButton: some View {
        if let importAccessibilityIdentifier {
            Button("sound.import", action: onImport)
                .accessibilityIdentifier(importAccessibilityIdentifier)
        } else {
            Button("sound.import", action: onImport)
        }
    }

    private var voiceRecordings: [CustomSound] {
        SoundLibraryEdit.voiceRecordings(in: model.customSounds)
    }

    private var importedSounds: [CustomSound] {
        SoundLibraryEdit.importedRingtones(in: model.customSounds)
    }

    /// Bundled sounds and custom ringtones share one tag list. A later list used to leave a custom id unmatched, so the menu showed Classic and wrote that into the alarm.
    private var optionIDs: [String] {
        SoundMenu.optionIDs(
            bundled: SoundCatalog.bundled.map(\.id),
            voiceIDs: voiceRecordings.map(\.id),
            importedIDs: importedSounds.map(\.id)
        )
    }

    private func label(for id: String) -> LocalizedStringKey {
        if let sound = SoundCatalog.bundled.first(where: { $0.id == id }) {
            return LocalizedStringKey(sound.localizationKey)
        }
        if let custom = model.customSounds.first(where: { $0.id == id }) {
            let name = custom.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            return LocalizedStringKey(name.isEmpty ? id : name)
        }
        return LocalizedStringKey(id)
    }

    private var renamePresented: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var selectedCustom: CustomSound? {
        guard let match = DefaultAlarmSound.libraryID(soundID, availableCustomIDs: Set(model.customSounds.map(\.id))) else {
            return nil
        }
        return model.customSounds.first { $0.id == match }
    }

    /// Playback runs only from this setter. Assigning `soundID` elsewhere, such as deleting a voice, does not.
    private var pickerSelection: Binding<String> {
        Binding(
            get: { SoundMenu.tag(stored: soundID, options: optionIDs) },
            set: { newValue in
                let shown = SoundMenu.tag(stored: soundID, options: optionIDs)
                guard newValue != shown else { return }
                soundID = newValue
                guard let url = SoundFiles.previewURL(for: newValue, customSounds: model.customSounds) else {
                    preview.stop()
                    return
                }
                preview.play(id: newValue, url: url)
            }
        )
    }

    private func delete(_ sound: CustomSound) {
        preview.stop()
        if DefaultAlarmSound.libraryID(soundID, availableCustomIDs: [sound.id]) != nil {
            soundID = SoundCatalog.defaultID
        }
        model.deleteCustomSound(sound.id)
    }
}

struct SoundPickerSheet: View {
    var title: LocalizedStringKey = "alarms.changeSound"
    var onUse: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var soundID = SoundCatalog.defaultID
    @State private var preview = SoundPreviewPlayer()
    @State private var importing = false

    var body: some View {
        NavigationStack {
            Form {
                SoundChoiceList(soundID: $soundID, preview: preview, showsImport: true) {
                    importing = true
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("alarm.cancel") {
                        preview.stop()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("alarms.done") {
                        preview.stop()
                        onUse(soundID)
                        dismiss()
                    }
                }
            }
            .soundFileImporter(isPresented: $importing) { id in
                soundID = id
                if let url = SoundFiles.previewURL(for: id, customSounds: model.customSounds) {
                    preview.play(id: id, url: url)
                }
            }
            .onDisappear { preview.stop() }
        }
    }
}

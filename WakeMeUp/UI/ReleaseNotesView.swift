import SwiftUI

struct ReleaseNotesView: View {
    var notes: ReleaseNotesDocument = .bundled()
    var languageCode: String = Locale.current.language.languageCode?.identifier ?? "en"

    var body: some View {
        List {
            ForEach(notes.newestFirst) { note in
                ReleaseNoteSectionsBlock(note: note, languageCode: languageCode)
            }
        }
        .navigationTitle("settings.history")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct WhatsNewSheet: View {
    var note: ReleaseNote
    var languageCode: String = Locale.current.language.languageCode?.identifier ?? "en"
    var dismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                ReleaseNoteSectionsBlock(note: note, languageCode: languageCode, showsHeading: false)
            }
            .navigationTitle("settings.whatsNew")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("alarms.done", action: dismiss)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct ReleaseNoteSectionsBlock: View {
    var note: ReleaseNote
    var languageCode: String
    var showsHeading: Bool = true

    var body: some View {
        let blocks = note.sections(for: languageCode).populated
        Section {
            ForEach(blocks, id: \.self) { section in
                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedStringKey(section.titleKey))
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(note.sections(for: languageCode).lines(for: section), id: \.self) { line in
                        Text(line)
                            .font(.body)
                            .foregroundStyle(.primary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
            }
        } header: {
            if showsHeading {
                VStack(alignment: .leading, spacing: 2) {
                    Text(note.heading)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(note.date.formatted(date: .abbreviated, time: .omitted))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .textCase(nil)
                .padding(.bottom, 4)
            }
        }
    }
}

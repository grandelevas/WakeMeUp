import SwiftUI

/// One-line row for a grey Settings explanation. The text stays hidden until the row is tapped.
struct SettingsHelpDisclosure: View {
    var text: LocalizedStringKey
    var identifier: String
    /// Localization key for the setting this explanation belongs to.
    var topic: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                toggle()
            } label: {
                HStack(alignment: .center, spacing: 8) {
                    Text(expanded ? "settings.help.hide" : "settings.help.show")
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
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(Text(spokenLabel))
            .accessibilityValue(expanded ? Text("settings.help.expanded") : Text("settings.help.collapsed"))

            if expanded {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(identifier)-body")
            }
        }
        .accessibilityElement(children: .contain)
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

    /// VoiceOver hears which explanation this row opens. The visible label stays short.
    private var spokenLabel: String {
        let name = String(localized: String.LocalizationValue(stringLiteral: topic))
        let formatKey = expanded ? "settings.help.hide.topic" : "settings.help.show.topic"
        let format = String(localized: String.LocalizationValue(stringLiteral: formatKey))
        return String(format: format, name)
    }
}

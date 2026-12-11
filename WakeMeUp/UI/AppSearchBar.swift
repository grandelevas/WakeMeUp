import SwiftUI

/// Follow-up actions for a search result that opens on another tab.
@MainActor
@Observable
final class AppSearchRouter {
    var editorAnchor: AlarmEditorAnchor?
    var sharingAction: SharingSearchAction?
    var napAnchor: NapSearchAnchor?
    var achievementsAnchor: AchievementsSearchAnchor?
    var alarmListAction: AlarmListSearchMode?
    var calendarAction: CalendarSearchAction?
}

enum AppSearchLocalization {
    static func variants(for key: String) -> [String] {
        AppSearchStrings.variants(for: key, bundles: [Bundle.main, Bundle(for: AppDelegate.self)])
    }
}

extension AppTab {
    var searchFieldID: String {
        switch self {
        case .nap: "app-search-nap"
        case .alarms: "app-search-alarms"
        case .sharing: "app-search-sharing"
        case .calendar: "app-search-calendar"
        case .achievements: "app-search-achievements"
        }
    }
}

extension View {
    /// Search field pinned under the navigation title. The tab's own layout stays put
    /// until the person types.
    func appSearch(tab: AppTab) -> some View {
        modifier(AppSearchModifier(tab: tab))
    }
}

private struct AppSearchModifier: ViewModifier {
    var tab: AppTab
    @Environment(AppModel.self) private var model
    @Environment(AppSearchRouter.self) private var router
    @State private var query = ""
    @State private var settingsFocus: SettingsFocus?
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .top, spacing: 0) {
                searchChrome
            }
            .navigationDestination(item: $settingsFocus) { focus in
                SettingsView(focus: focus)
            }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hits: [AppSearchEntry] {
        AppSearch.results(query: query, localize: AppSearchLocalization.variants(for:))
    }

    private var searchChrome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("search.prompt", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($focused)
                    .accessibilityIdentifier(tab.searchFieldID)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("search.clear")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if !trimmedQuery.isEmpty {
                Divider()
                results
            }
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var results: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if hits.isEmpty {
                    Text("search.empty")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .accessibilityIdentifier("app-search-empty")
                } else {
                    ForEach(hits) { hit in
                        Button {
                            choose(hit)
                        } label: {
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(LocalizedStringKey(hit.titleKey))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                    if hit.placeKey != hit.titleKey {
                                        Text(LocalizedStringKey(hit.placeKey))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .multilineTextAlignment(.leading)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("search-result-\(hit.id)")
                    }
                }
            }
        }
        .frame(maxHeight: 320)
        .accessibilityIdentifier("app-search-results")
    }

    private func choose(_ hit: AppSearchEntry) {
        focused = false
        query = ""
        switch hit.destination {
        case .tab(let target):
            model.selectedTab = target
        case .settings(let focus):
            settingsFocus = focus
        case .groups:
            model.selectedTab = .alarms
            model.showGroups = true
        case .newAlarm(let anchor):
            router.editorAnchor = anchor
            model.selectedTab = .alarms
            model.addAlarm()
        case .calendarAdd:
            model.selectedTab = .calendar
            router.calendarAction = .add
        case .sharing(let action):
            model.selectedTab = .sharing
            router.sharingAction = action
        case .nap(let anchor):
            model.selectedTab = .nap
            router.napAnchor = anchor
        case .achievements(let anchor):
            model.selectedTab = .achievements
            router.achievementsAnchor = anchor
        case .alarmList(let mode):
            model.selectedTab = .alarms
            router.alarmListAction = mode
        }
    }
}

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

    var tabButtonID: String {
        switch self {
        case .nap: "tab-button-nap"
        case .alarms: "tab-button-alarms"
        case .sharing: "tab-button-sharing"
        case .calendar: "tab-button-calendar"
        case .achievements: "tab-button-achievements"
        }
    }

    /// Same key the tab already uses for `.navigationTitle`, so the back button and this row match.
    var titleKey: String {
        switch self {
        case .nap: "nap.title"
        case .alarms: "alarms.title"
        case .sharing: "sharing.title"
        case .calendar: "calendar.title"
        case .achievements: "tab.achievements"
        }
    }

    var titleAccessibilityID: String {
        switch self {
        case .nap: "tab-title-nap"
        case .alarms: "tab-title-alarms"
        case .sharing: "tab-title-sharing"
        case .calendar: "tab-title-calendar"
        case .achievements: "tab-title-achievements"
        }
    }
}

extension View {
    /// Title and search field pinned under the toolbar buttons. The tab's own layout stays put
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
            // iOS 26 draws a large title inside the scroll view. A top safe-area inset
            // is laid out over that title, so at rest the title sits under the search chrome
            // and only rubber-banding pulls it into view. Keep the system title inline — and
            // out of the button row — and draw the full-width title in the inset, above the field.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("\u{200B}")
                        .accessibilityHidden(true)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                pinnedHeader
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

    private var pinnedHeader: some View {
        VStack(spacing: 0) {
            Text(LocalizedStringKey(tab.titleKey))
                .font(.largeTitle.bold())
                .foregroundStyle(.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(tab.titleAccessibilityID)
            searchField
            if !trimmedQuery.isEmpty {
                Divider()
                results
            }
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var searchField: some View {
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
                .accessibilityIdentifier("app-search-clear")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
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

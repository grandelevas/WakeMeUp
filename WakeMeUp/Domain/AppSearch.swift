import Foundation

/// Where a search result takes the person.
enum AppSearchDestination: Equatable {
    /// Switch to this tab and leave its root on screen.
    case tab(AppTab)
    /// Push Settings on the current tab, scrolled to a section or on to a page.
    case settings(SettingsFocus)
    /// Alarm groups, pushed from the Alarms tab.
    case groups
    /// A new alarm, scrolled to a field when one is named.
    case newAlarm(AlarmEditorAnchor?)
    /// The add-alarm sheet on the Calendar tab.
    case calendarAdd
    case sharing(SharingSearchAction)
    case nap(NapSearchAnchor)
    case achievements(AchievementsSearchAnchor)
    /// Reorder or select mode on the Alarms tab.
    case alarmList(AlarmListSearchMode)
}

enum SettingsFocus: Hashable {
    case section(SettingsSection)
    case page(SettingsPage)
}

enum SettingsSection: String, Hashable {
    case appInfo
    case appearance
    case speakTime
    case defaultSnooze
    case defaultSound
    case napSound
    case alarmAccess
    case notifications
    case backend
    case about
    case privacy
    case alarmHistory
    case subscription
}

enum SettingsPage: String, Hashable {
    case releaseNotes
    case diagnostics
    case howItWorks
    case subscription
}

enum AlarmEditorAnchor: String, Equatable {
    case time = "editor-time"
    case repeatDays = "editor-repeat"
    case date = "editor-date"
    case label = "demo-label"
    case note = "editor-note"
    case voice = "demo-voice"
    case video = "editor-video"
    case sound = "editor-sound"
    case snooze = "editor-snooze"
    case group = "editor-group"
    case song = "editor-song"
}

enum SharingSearchAction: Equatable {
    case ownName
    case invite
    case sendRingtone
    case addFriendGroup
    case contacts
    case friendGroups
    case incomingRingtones

    var scrollID: String {
        switch self {
        case .ownName: "sharing-own-name"
        case .invite: "sharing-invite"
        case .sendRingtone: "sharing-send-ringtone"
        case .addFriendGroup, .friendGroups: "sharing-friend-groups"
        case .contacts: "sharing-contacts"
        case .incomingRingtones: "sharing-incoming"
        }
    }
}

enum NapSearchAnchor: String, Equatable {
    case length = "nap-length"
    case start = "nap-start"
    case guide = "nap-guide"
    case facts = "nap-facts"
}

enum AchievementsSearchAnchor: String, Equatable {
    case together = "achievements-together"
    case campaign = "achievements-campaign"
    case history = "achievements-history"
    case badges = "achievements-badges"
}

enum AlarmListSearchMode: Equatable {
    case reorder
    case select
}

enum CalendarSearchAction: Equatable {
    case add
}

struct AppSearchEntry: Equatable, Identifiable {
    var id: String
    var titleKey: String
    var placeKey: String
    /// Other localization keys whose Polish and English text should match.
    var termKeys: [String]
    /// Extra words in either language that are not themselves localization keys.
    var extraTerms: [String]
    var destination: AppSearchDestination
}

enum AppSearch {
    /// Lowercase, with Polish diacritics removed, so "dzwiek" matches "dźwięk".
    static func fold(_ text: String) -> String {
        var mapped = String()
        mapped.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "ą", "Ą": mapped.append("a")
            case "ć", "Ć": mapped.append("c")
            case "ę", "Ę": mapped.append("e")
            case "ł", "Ł": mapped.append("l")
            case "ń", "Ń": mapped.append("n")
            case "ó", "Ó": mapped.append("o")
            case "ś", "Ś": mapped.append("s")
            case "ź", "Ź", "ż", "Ż": mapped.append("z")
            default: mapped.append(character)
            }
        }
        let folded = mapped.folding(
            options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        return folded.lowercased()
    }

    /// Every term in the query must appear in the title or the keywords.
    /// Titles that contain the whole query rank above keyword-only matches.
    static func results(
        query: String,
        entries: [AppSearchEntry] = AppSearchCatalog.entries,
        localize: (String) -> [String],
        limit: Int = 24
    ) -> [AppSearchEntry] {
        let foldedQuery = fold(query).trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = foldedQuery.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }

        var scored: [(score: Int, index: Int, entry: AppSearchEntry)] = []
        for (index, entry) in entries.enumerated() {
            let title = fold(localize(entry.titleKey).joined(separator: " "))
            let keywords = entry.termKeys.flatMap(localize) + entry.extraTerms
            let haystack = fold(([title] + keywords).joined(separator: " "))
            guard terms.allSatisfy({ matches(term: $0, in: haystack) }) else { continue }
            let score: Int
            if title == foldedQuery {
                score = 0
            } else if title.hasPrefix(foldedQuery) {
                score = 1
            } else if title.contains(foldedQuery) {
                score = 2
            } else if terms.allSatisfy({ matches(term: $0, in: title) }) {
                score = 3
            } else {
                score = 4
            }
            scored.append((score, index, entry))
        }
        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            return lhs.index < rhs.index
        }
        .prefix(limit)
        .map(\.entry)
    }

    /// "drzemka" still matches "drzemki". Short words stay exact so "ton" does not match "ringtone".
    private static func matches(term: String, in haystack: String) -> Bool {
        if haystack.contains(term) { return true }
        guard term.count >= 5 else { return false }
        let words = haystack.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return words.contains { word in
            guard word.count >= 5, abs(word.count - term.count) <= 2 else { return false }
            return commonPrefixCount(term, word) >= 5
        }
    }

    private static func commonPrefixCount(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        for (left, right) in zip(lhs, rhs) {
            guard left == right else { break }
            count += 1
        }
        return count
    }
}

enum AppSearchStrings {
    /// Polish and English text for one key. A missing key contributes nothing,
    /// so the raw key itself is not treated as a searchable phrase.
    static func variants(for key: String, bundles: [Bundle]) -> [String] {
        var values: [String] = []
        var seen = Set<String>()
        func add(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != key else { return }
            guard seen.insert(AppSearch.fold(trimmed)).inserted else { return }
            values.append(trimmed)
        }
        for bundle in bundles {
            for language in ["pl", "en"] {
                guard let path = bundle.path(forResource: language, ofType: "lproj"),
                      let localized = Bundle(path: path) else { continue }
                let value = localized.localizedString(forKey: key, value: "\u{0}", table: nil)
                if value == "\u{0}" { continue }
                add(value)
            }
        }
        return values
    }
}

enum AppSearchCatalog {
    private static let soundNames = SoundCatalog.bundled.map(\.localizationKey)

    static let entries: [AppSearchEntry] = [
        item("tab.nap", "tab.nap", "tab.nap", .tab(.nap), words: ["drzemka", "nap", "budzik"]),
        item("nap.length", "nap.length", "tab.nap", .nap(.length), words: ["minuty", "minutes", "dlugosc"]),
        item("nap.start", "nap.start", "tab.nap", .nap(.start), keys: ["siri.nap.short", "nap.cancel"], words: ["buźka", "face", "countdown", "odliczanie"]),
        item("nap.guide", "nap.guide.title", "tab.nap", .nap(.guide), keys: ["onboarding.faq.nap.q"]),
        item("nap.facts", "nap.facts.title", "tab.nap", .nap(.facts), words: ["coffee nap", "drzemka kawowa"]),
        item("settings.napSound", "nap.sound", "settings.title", .settings(.section(.napSound)), keys: soundNames, words: ["dzwonek", "ringtone", "sound", "dźwięk"]),

        item("tab.alarms", "tab.alarms", "tab.alarms", .tab(.alarms), words: ["budzik", "budziki", "alarm", "alarms"]),
        item("alarms.add", "alarms.add", "tab.alarms", .newAlarm(nil), keys: ["editor.title.new", "siri.setAlarm.short"], words: ["nowy alarm", "new alarm"]),
        item("alarms.reorder", "search.reorderGroups", "tab.alarms", .alarmList(.reorder), keys: ["alarms.edit"], words: ["kolejność", "reorder", "drag", "przeciągnij"]),
        item("alarms.select", "search.selectAlarms", "tab.alarms", .alarmList(.select), keys: ["alarms.select"], words: ["zaznacz", "select"]),
        item("alarms.bulk", "search.bulkEdit", "tab.alarms", .alarmList(.select), keys: ["alarms.bulk.title", "alarms.changeSelectionCount"], words: ["zaznaczone", "selected"]),
        item("groups", "groups.title", "tab.alarms", .groups, keys: ["onboarding.faq.group.q", "onboarding.tip.group.title"], words: ["grupa alarmów", "alarm groups"]),
        item("groups.add", "groups.add", "groups.title", .groups, keys: ["groups.create", "groups.empty.action"]),
        item("alarms.fromOthers", "alarms.fromOthers", "tab.alarms", .tab(.alarms), words: ["odebrane", "received"]),
        item("alarms.toOthers", "alarms.toOthers", "tab.alarms", .tab(.alarms), words: ["wysłane", "sent alarms"]),
        item("editor.time", "search.alarmTime", "editor.title.new", .newAlarm(.time), words: ["godzina", "time", "hour"]),
        item("editor.repeat", "alarm.repeat", "editor.title.new", .newAlarm(.repeatDays), keys: ["repeat.never", "repeat.everyDay", "repeat.weekdays", "repeat.weekends"], words: ["dni", "weekdays", "weekend"]),
        item("editor.date", "alarm.date.toggle", "editor.title.new", .newAlarm(.date), keys: ["alarm.date"], words: ["data", "date", "jednorazowy"]),
        item("editor.label", "alarm.label", "editor.title.new", .newAlarm(.label), keys: ["alarm.rename"], words: ["nazwa", "name", "etykieta"]),
        item("editor.note", "alarm.note", "editor.title.new", .newAlarm(.note), words: ["notatka", "note"]),
        item("editor.voice", "search.alarmVoice", "editor.title.new", .newAlarm(.voice), keys: ["sharing.voice.title", "sound.voice", "onboarding.tip.voice.title"], words: ["nagranie", "mikrofon", "microphone", "voice"]),
        item("editor.video", "video.title", "editor.title.new", .newAlarm(.video), keys: ["video.record"], words: ["wideo", "film", "camera", "kamera"]),
        item("editor.sound", "alarm.sound", "editor.title.new", .newAlarm(.sound), keys: soundNames, words: ["dzwonek", "ringtone", "tone"]),
        item("editor.import", "sound.import", "settings.title", .settings(.section(.defaultSound)), keys: ["sound.importTitle", "sound.mine", "sound.custom"], words: ["pliki", "files", "import", "mp3", "m4a", "własny dzwonek", "add own ringtone", "own ringtone"]),
        item("editor.trim", "sound.trim", "editor.title.new", .newAlarm(.sound), keys: ["sound.trim.help"], words: ["przytnij", "trim", "30"]),
        item("editor.snooze", "alarm.snooze", "editor.title.new", .newAlarm(.snooze), words: ["drzemka alarmu", "snooze"]),
        item("editor.group", "alarm.group", "editor.title.new", .newAlarm(.group)),
        item("editor.song", "alarm.song", "editor.title.new", .newAlarm(.song), keys: ["song.play"], words: ["spotify", "youtube", "apple music", "piosenka", "song"]),

        item("settings.home", "settings.title", "settings.title", .settings(.section(.appInfo)), words: ["ustawienia", "settings"]),
        item("settings.history", "settings.history", "settings.title", .settings(.page(.releaseNotes)), keys: ["settings.whatsNew"], words: ["aktualizacje", "release notes", "co nowego"]),
        item("settings.subscription", "settings.subscription", "settings.title", .settings(.page(.subscription)), keys: ["subscription.title", "subscription.plan.early", "subscription.plan.early.locked", "subscription.plan.yearly", "subscription.plan.monthly", "subscription.restore", "subscription.badge.early", "subscription.badge.recommended"], words: ["subskrypcja", "subscription", "trial", "okres probny", "plan", "polecany", "recommended"]),
        item("settings.subscription.manage", "settings.subscription.manage", "settings.title", .settings(.page(.subscription)), keys: ["subscription.manage"], words: ["zarzadzaj subskrypcja", "manage subscription", "anuluj subskrypcje"]),
        item("settings.diagnostics", "diagnostics.title", "settings.title", .settings(.page(.diagnostics)), keys: ["diagnostics.copy"], words: ["diagnostyka", "diagnostics", "raport", "report"]),
        item("settings.how", "onboarding.how.title", "settings.title", .settings(.page(.howItWorks)), words: ["pomoc", "help", "faq"]),
        item("settings.replay", "onboarding.replay", "onboarding.how.title", .settings(.page(.howItWorks)), words: ["powitanie", "welcome"]),
        item("faq.group", "onboarding.faq.group.q", "onboarding.how.title", .settings(.page(.howItWorks))),
        item("faq.invite", "onboarding.faq.invite.q", "onboarding.how.title", .settings(.page(.howItWorks))),
        item("faq.send", "onboarding.faq.send.q", "onboarding.how.title", .settings(.page(.howItWorks))),
        item("faq.nap", "onboarding.faq.nap.q", "onboarding.how.title", .settings(.page(.howItWorks))),
        item("faq.siri", "onboarding.faq.siri.q", "onboarding.how.title", .settings(.page(.howItWorks)), keys: ["siri.setAlarm.short", "siri.nap.short", "siri.wake.short"], words: ["siri", "skrót", "shortcut"]),
        item("settings.appearance", "settings.appearance", "settings.title", .settings(.section(.appearance)), words: ["wygląd", "appearance", "theme"]),
        item("settings.theme", "settings.appearance.theme", "settings.appearance", .settings(.section(.appearance)), keys: ["settings.appearance.system", "settings.appearance.light", "settings.appearance.dark"], words: ["motyw", "jasny", "ciemny", "light", "dark"]),
        item("settings.accent", "settings.appearance.accent", "settings.appearance", .settings(.section(.appearance)), keys: ["settings.appearance.orange", "settings.appearance.blue", "settings.appearance.green", "settings.appearance.purple", "settings.appearance.pink", "settings.appearance.red", "settings.appearance.teal", "settings.appearance.indigo"], words: ["kolor", "color", "akcent"]),
        item("settings.icon", "settings.appearance.icon", "settings.appearance", .settings(.section(.appearance)), keys: ["settings.appearance.icon.primary", "settings.appearance.icon.dark", "settings.appearance.icon.minimal", "settings.appearance.icon.color"], words: ["ikona", "icon"]),
        item("settings.speakTime", "settings.speakTime", "settings.title", .settings(.section(.speakTime)), keys: ["ringing.askTime"], words: ["godzina", "głos", "voice", "time"]),
        item("settings.defaultSnooze", "settings.defaultSnooze", "settings.title", .settings(.section(.defaultSnooze)), words: ["drzemka", "snooze", "minuty"]),
        item("settings.defaultSound", "settings.defaultSound", "settings.title", .settings(.section(.defaultSound)), keys: soundNames, words: ["dzwonek", "ringtone", "dźwięk", "sound"]),
        item("settings.alarmAccess", "settings.alarmAccess", "settings.title", .settings(.section(.alarmAccess)), keys: ["settings.allow", "settings.open", "settings.systemAlarm.on"], words: ["pozwolenie", "permission", "alarmkit"]),
        item("settings.notifications", "settings.notifications", "settings.title", .settings(.section(.notifications)), words: ["powiadomienia", "notifications", "baner", "banner"]),
        item("settings.backend", "settings.backend", "settings.title", .settings(.section(.backend)), keys: ["settings.backend.cloudkit", "settings.backend.preview"], words: ["icloud", "cloudkit", "zdalne"]),
        item("settings.about", "settings.about", "settings.title", .settings(.section(.about)), words: ["zdalne alarmy", "remote alarms", "icloud"]),
        item("settings.privacy", "settings.privacy", "settings.title", .settings(.section(.privacy)), words: ["prywatność", "privacy"]),
        item("settings.version", "settings.version", "settings.title", .settings(.section(.appInfo)), words: ["wersja", "version", "build"]),
        item("settings.alarmHistory", "alarmHistory.title", "settings.title", .settings(.section(.alarmHistory)), keys: ["alarmHistory.restore", "alarmHistory.manual.mark"], words: ["kopie", "kopia", "backup", "copies", "historia alarmów"]),
        item("settings.alarmHistory.manual", "alarmHistory.manual.save", "alarmHistory.title", .settings(.section(.alarmHistory)), keys: ["alarmHistory.manual.update"], words: ["zapisz kopie", "save copies"]),

        item("tab.sharing", "tab.sharing", "tab.sharing", .tab(.sharing), words: ["współpraca", "sharing", "znajomi", "friends"]),
        item("sharing.ownName", "sharing.yourName", "tab.sharing", .sharing(.ownName), keys: ["sharing.addOwnName"], words: ["imię", "name"]),
        item("sharing.invite", "sharing.invite", "tab.sharing", .sharing(.invite), keys: ["sharing.copyLink", "sharing.enterCode", "onboarding.faq.invite.q"], words: ["zaproszenie", "invite", "link"]),
        item("sharing.sendRingtone", "sharing.sendRingtone", "tab.sharing", .sharing(.sendRingtone), keys: ["sharing.ringtone.title"], words: ["wyślij dzwonek", "send ringtone", "dźwięk"]),
        item("sharing.incoming", "sharing.ringtone.incoming", "tab.sharing", .sharing(.incomingRingtones), keys: ["sharing.ringtone.download"], words: ["pobierz dzwonek", "download ringtone"]),
        item("sharing.contacts", "sharing.contacts", "tab.sharing", .sharing(.contacts), words: ["kontakty", "contacts", "osoby"]),
        item("sharing.wakeNow", "sharing.wakeNow", "tab.sharing", .sharing(.contacts), keys: ["siri.wake.short", "sharing.ringNow"], words: ["obudź", "wake"]),
        item("sharing.setAlarm", "sharing.setAlarm", "tab.sharing", .sharing(.contacts), keys: ["onboarding.faq.send.q"], words: ["ustaw alarm", "set alarm"]),
        item("sharing.pause", "sharing.pause", "tab.sharing", .sharing(.contacts), keys: ["sharing.resume", "sharing.paused"], words: ["wstrzymaj", "pause", "wznów"]),
        item("sharing.voice", "search.sharingVoice", "tab.sharing", .sharing(.contacts), keys: ["sharing.voice.title", "sharing.voice.record"], words: ["wiadomość głosowa", "voice message"]),
        item("sharing.friendGroups", "sharing.friendGroups", "tab.sharing", .sharing(.friendGroups), words: ["grupa znajomych", "friend group"]),
        item("sharing.friendGroups.add", "sharing.friendGroups.add", "tab.sharing", .sharing(.addFriendGroup)),

        item("tab.calendar", "tab.calendar", "tab.calendar", .tab(.calendar), words: ["kalendarz", "calendar", "data"]),
        item("calendar.add", "calendar.add", "tab.calendar", .calendarAdd, keys: ["calendar.empty.action", "calendar.edit"]),
        item("calendar.repeat", "calendar.repeat", "tab.calendar", .calendarAdd, keys: ["calendar.repeat.yearly", "calendar.repeat.monthly", "calendar.repeat.weekly", "calendar.repeat.once"]),
        item("calendar.sound", "alarm.sound", "tab.calendar", .calendarAdd, keys: soundNames, words: ["dzwonek kalendarza"]),

        item("tab.achievements", "tab.achievements", "tab.achievements", .tab(.achievements), words: ["osiągnięcia", "achievements", "odznaki"]),
        item("achievements.together", "achievements.together", "tab.achievements", .achievements(.together), keys: ["achievements.support"]),
        item("achievements.campaign", "achievements.campaign", "tab.achievements", .achievements(.campaign), keys: ["achievements.readMore", "achievements.photos", "achievements.updates", "achievements.thanks"], words: ["zbiórka", "campaign"]),
        item("achievements.history", "achievements.history", "tab.achievements", .achievements(.history), words: ["przekazane", "donations"]),
        item("achievements.badges", "achievements.yours", "tab.achievements", .achievements(.badges), keys: ["achievements.tenure.month", "achievements.tenure.year", "achievements.unlocked"], words: ["odznaki", "badges"])
    ]

    private static func item(
        _ id: String,
        _ title: String,
        _ place: String,
        _ destination: AppSearchDestination,
        keys: [String] = [],
        words: [String] = []
    ) -> AppSearchEntry {
        AppSearchEntry(
            id: id,
            titleKey: title,
            placeKey: place,
            termKeys: keys,
            extraTerms: words,
            destination: destination
        )
    }
}

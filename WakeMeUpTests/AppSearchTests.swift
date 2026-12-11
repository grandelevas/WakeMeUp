import XCTest
@testable import WakeMeUp

final class AppSearchTests: XCTestCase {
    func testFoldStripsPolishDiacriticsAndCase() {
        XCTAssertEqual(AppSearch.fold("Dźwięk"), "dzwiek")
        XCTAssertEqual(AppSearch.fold("Współpraca"), "wspolpraca")
        XCTAssertEqual(AppSearch.fold("Żółć"), "zolc")
        XCTAssertEqual(AppSearch.fold("Łąka"), "laka")
        XCTAssertEqual(AppSearch.fold("  Nap  "), "  nap  ")
    }

    func testEmptyQueryReturnsNothing() {
        let hits = AppSearch.results(query: "   ", localize: Self.sample)
        XCTAssertTrue(hits.isEmpty)
        XCTAssertTrue(AppSearch.results(query: "", localize: Self.sample).isEmpty)
    }

    func testMissingDiacriticsFindTheDefaultAlarmSound() {
        let hits = AppSearch.results(query: "dzwiek", localize: Self.sample)
        XCTAssertTrue(hits.contains { $0.id == "settings.defaultSound" })
        XCTAssertTrue(hits.contains { $0.id == "settings.napSound" })
    }

    func testEnglishSoundQueryUsesTheEnglishTitle() {
        let hits = AppSearch.results(query: "Default alarm sound", localize: Self.sample)
        XCTAssertEqual(hits.first?.id, "settings.defaultSound")
    }

    func testDiagnosticsMatchesPolishAndEnglish() {
        XCTAssertEqual(AppSearch.results(query: "diagnostyka", localize: Self.sample).first?.id, "settings.diagnostics")
        XCTAssertEqual(AppSearch.results(query: "Diagnostics", localize: Self.sample).first?.id, "settings.diagnostics")
        XCTAssertEqual(
            AppSearchCatalog.entries.first { $0.id == "settings.diagnostics" }?.destination,
            .settings(.page(.diagnostics))
        )
    }

    func testSendRingtoneMatchesWithoutDiacritics() {
        let hits = AppSearch.results(query: "wyslij dzwonek", localize: Self.sample)
        XCTAssertEqual(hits.first?.id, "sharing.sendRingtone")
        XCTAssertEqual(hits.first?.destination, .sharing(.sendRingtone))
    }

    func testCalendarMatchesBothLanguages() {
        XCTAssertEqual(AppSearch.results(query: "kalendarz", localize: Self.sample).first?.id, "tab.calendar")
        XCTAssertEqual(AppSearch.results(query: "calendar", localize: Self.sample).first?.id, "tab.calendar")
    }

    func testNapRanksAboveTheDefaultSnoozeThatMentionsANap() {
        let hits = AppSearch.results(query: "drzemka", localize: Self.sample)
        XCTAssertEqual(hits.first?.id, "tab.nap")
        XCTAssertTrue(hits.contains { $0.id == "nap.length" })
        XCTAssertTrue(hits.contains { $0.id == "settings.defaultSnooze" })
        let napIndex = hits.firstIndex { $0.id == "tab.nap" }
        let snoozeIndex = hits.firstIndex { $0.id == "settings.defaultSnooze" }
        XCTAssertLessThan(napIndex ?? 99, snoozeIndex ?? -1)
    }

    func testEveryQueryTermMustMatch() {
        let hits = AppSearch.results(query: "domyslny marimba", localize: Self.sample)
        XCTAssertTrue(hits.contains { $0.id == "settings.defaultSound" })
        XCTAssertFalse(hits.contains { $0.id == "tab.nap" })
        XCTAssertTrue(AppSearch.results(query: "xyzzy", localize: Self.sample).isEmpty)
    }

    func testImportOpensTheDefaultSoundImportInSettings() {
        let entry = AppSearchCatalog.entries.first { $0.id == "editor.import" }
        XCTAssertEqual(entry?.titleKey, "sound.import")
        XCTAssertEqual(entry?.placeKey, "settings.title")
        XCTAssertEqual(entry?.destination, .settings(.section(.defaultSound)))
        let ownRingtone = AppSearch.results(query: "add own ringtone", localize: { _ in [] })
        XCTAssertEqual(ownRingtone.first?.id, "editor.import")
        XCTAssertEqual(
            AppSearch.results(query: "wlasny dzwonek", localize: { _ in [] }).first?.destination,
            .settings(.section(.defaultSound))
        )
    }

    func testEarlierCopiesOpenTheHistorySection() {
        let entry = AppSearchCatalog.entries.first { $0.id == "settings.alarmHistory" }
        XCTAssertEqual(entry?.destination, .settings(.section(.alarmHistory)))
    }

    func testCatalogIdentifiersAreUnique() {
        let ids = AppSearchCatalog.entries.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testResultLimitKeepsTheBestMatches() {
        let hits = AppSearch.results(query: "alarm", entries: AppSearchCatalog.entries, localize: Self.sample, limit: 2)
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits.first?.id, "tab.alarms")
    }

    func testBundledPolishAndEnglishResolveASettingsTitle() {
        let values = AppSearchLocalization.variants(for: "settings.defaultSound").map(AppSearch.fold)
        XCTAssertTrue(values.contains("domyslny dzwiek alarmu"), "got \(values)")
        XCTAssertTrue(values.contains("default alarm sound"), "got \(values)")
    }

    func testRealCatalogFindsImportAndCollaborationInBothLanguages() {
        let localize = AppSearchLocalization.variants(for:)
        XCTAssertEqual(AppSearch.results(query: "importuj z plikow", localize: localize).first?.id, "editor.import")
        XCTAssertEqual(AppSearch.results(query: "Import from Files", localize: localize).first?.id, "editor.import")
        XCTAssertTrue(AppSearch.results(query: "wspolpraca", localize: localize).contains { $0.id == "tab.sharing" })
        XCTAssertTrue(AppSearch.results(query: "Wyślij dzwonek", localize: localize).contains { $0.id == "sharing.sendRingtone" })
    }

    private static func sample(_ key: String) -> [String] {
        copy[key] ?? []
    }

    private static let copy: [String: [String]] = [
        "tab.nap": ["Drzemka", "Nap"],
        "tab.alarms": ["Alarmy", "Alarms"],
        "tab.sharing": ["Współpraca", "Sharing"],
        "tab.calendar": ["Kalendarz", "Calendar"],
        "tab.achievements": ["Osiągnięcia", "Achievements"],
        "nap.length": ["Długość drzemki", "Nap length"],
        "nap.start": ["Włącz drzemkę", "Start a nap"],
        "nap.sound": ["Dzwonek drzemki", "Nap sound"],
        "nap.guide.title": ["Zasady dobrej drzemki", "Rules for a good nap"],
        "nap.facts.title": ["Ciekawostki", "Facts"],
        "settings.title": ["Ustawienia", "Settings"],
        "settings.defaultSound": ["Domyślny dźwięk alarmu", "Default alarm sound"],
        "settings.defaultSnooze": ["Domyślny czas drzemki alarmu", "Default alarm snooze"],
        "settings.appearance": ["Wygląd", "Appearance"],
        "diagnostics.title": ["Diagnostyka", "Diagnostics"],
        "diagnostics.copy": ["Kopiuj", "Copy"],
        "sharing.sendRingtone": ["Wyślij dzwonek", "Send ringtone"],
        "sharing.ringtone.title": ["Wyślij dzwonek", "Send ringtone"],
        "sound.import": ["Importuj z Plików", "Import from Files"],
        "sound.importTitle": ["Importuj dźwięk", "Import a sound"],
        "sound.marimba": ["Marimba", "Marimba"],
        "sound.classic": ["Klasyczny", "Classic"],
        "alarmHistory.title": ["Wcześniejsze kopie alarmów", "Earlier copies of your alarms"],
        "editor.title.new": ["Dodaj alarm", "Add Alarm"],
        "alarms.add": ["Dodaj alarm", "Add alarm"]
    ]
}

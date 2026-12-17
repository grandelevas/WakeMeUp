import AVFoundation
import CloudKit
import XCTest
@testable import WakeMeUp

final class SchedulingTests: XCTestCase {
    private var calendar: Calendar!

    override func setUp() {
        super.setUp()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        self.calendar = calendar
    }

    func testWednesdayMorningIsWednesday() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0)
        XCTAssertEqual(Weekday.from(date: now, calendar: calendar), .wednesday)
    }

    func testOneTimeLaterToday() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0)
        let next = NextFireDate.wallClock(hour: 11, minute: 15, repeatDays: [], from: now, calendar: calendar)
        XCTAssertEqual(next, date(year: 2026, month: 11, day: 18, hour: 11, minute: 15))
    }

    func testOneTimeRollsToTomorrowWhenTimeHasPassed() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0)
        let next = NextFireDate.wallClock(hour: 9, minute: 0, repeatDays: [], from: now, calendar: calendar)
        XCTAssertEqual(next, date(year: 2026, month: 11, day: 19, hour: 9, minute: 0))
    }

    func testExactCurrentMinuteWaitsUntilTomorrow() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0)
        let next = NextFireDate.wallClock(hour: 10, minute: 0, repeatDays: [], from: now, calendar: calendar)
        XCTAssertEqual(next, date(year: 2026, month: 11, day: 19, hour: 10, minute: 0))
    }

    func testWeekdaysSkipTheWeekend() {
        let fridayEvening = date(year: 2026, month: 11, day: 20, hour: 18, minute: 0)
        let next = NextFireDate.wallClock(
            hour: 9,
            minute: 0,
            repeatDays: RepeatPatternClassifier.weekdays,
            from: fridayEvening,
            calendar: calendar
        )
        XCTAssertEqual(next, date(year: 2026, month: 11, day: 23, hour: 9, minute: 0))
        XCTAssertEqual(Weekday.from(date: next!, calendar: calendar), .monday)
    }

    func testRepeatPatternNames() {
        XCTAssertEqual(RepeatPatternClassifier.classify([]), .never)
        XCTAssertEqual(RepeatPatternClassifier.classify(Weekday.allCases), .everyDay)
        XCTAssertEqual(RepeatPatternClassifier.classify(Array(RepeatPatternClassifier.weekdays)), .weekdays)
        XCTAssertEqual(RepeatPatternClassifier.classify([.sunday, .saturday]), .weekends)
        XCTAssertEqual(RepeatPatternClassifier.classify([.monday]), .custom)
    }

    func testEveryDayPresetTurnsAllDaysOnAndClearsThemAgain() {
        XCTAssertEqual(RepeatPatternClassifier.toggle(.everyDay, in: []), Set(Weekday.allCases))
        XCTAssertEqual(RepeatPatternClassifier.toggle(.everyDay, in: [.monday]), Set(Weekday.allCases))
        XCTAssertEqual(RepeatPatternClassifier.toggle(.everyDay, in: Set(Weekday.allCases)), [])
        XCTAssertEqual(RepeatPatternClassifier.selectedPreset(Set(Weekday.allCases)), .everyDay)
        XCTAssertNil(RepeatPatternClassifier.selectedPreset([.monday]))
    }

    func testWeekdayPresetReplacesTheSelectionAndClearsAnExactMatch() {
        XCTAssertEqual(RepeatPatternClassifier.toggle(.weekdays, in: []), RepeatPatternClassifier.weekdays)
        XCTAssertEqual(
            RepeatPatternClassifier.toggle(.weekdays, in: Set(Weekday.allCases)),
            RepeatPatternClassifier.weekdays
        )
        XCTAssertEqual(RepeatPatternClassifier.toggle(.weekdays, in: RepeatPatternClassifier.weekdays), [])
        XCTAssertEqual(RepeatPatternClassifier.selectedPreset(RepeatPatternClassifier.weekdays), .weekdays)
        XCTAssertNil(RepeatPatternClassifier.selectedPreset(RepeatPatternClassifier.weekdays.union([.saturday])))
    }

    func testWeekendPresetReplacesTheSelectionAndClearsAnExactMatch() {
        XCTAssertEqual(RepeatPatternClassifier.toggle(.weekends, in: []), RepeatPatternClassifier.weekends)
        XCTAssertEqual(
            RepeatPatternClassifier.toggle(.weekends, in: [.monday, .saturday]),
            RepeatPatternClassifier.weekends
        )
        XCTAssertEqual(RepeatPatternClassifier.toggle(.weekends, in: RepeatPatternClassifier.weekends), [])
        XCTAssertEqual(RepeatPatternClassifier.selectedPreset(RepeatPatternClassifier.weekends), .weekends)
    }

    func testWeekdayOrderFollowsTheLocaleFirstWeekday() {
        var unitedStates = Calendar(identifier: .gregorian)
        unitedStates.locale = Locale(identifier: "en_US")
        XCTAssertEqual(Weekday.ordered(calendar: unitedStates).first, .sunday)

        var poland = Calendar(identifier: .gregorian)
        poland.locale = Locale(identifier: "pl_PL")
        XCTAssertEqual(Weekday.ordered(calendar: poland).first, .monday)
        XCTAssertEqual(
            Weekday.sorted([.sunday, .monday, .wednesday], calendar: poland),
            [.monday, .wednesday, .sunday]
        )
    }

    private func date(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
}

final class ClockFormatTests: XCTestCase {
    func testUnitedStatesUsesTwelveHourClock() {
        let parts = ClockFormat.parts(hour: 15, minute: 5, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(parts.time, "3:05")
        XCTAssertTrue(parts.period.localizedCaseInsensitiveContains("pm"))
    }

    func testPolandUsesTwentyFourHourClock() {
        let parts = ClockFormat.parts(hour: 15, minute: 5, locale: Locale(identifier: "pl_PL"))
        XCTAssertEqual(parts.time, "15:05")
        XCTAssertEqual(parts.period, "")
    }
}

final class AlarmLibraryTests: XCTestCase {
    func testGroupSwitchRemembersWhichAlarmsWereOn() {
        var library = AlarmLibrary()
        let group = library.addGroup(name: "Work")
        library.upsert(alarm(hour: 7, group: group.id, enabled: true))
        library.upsert(alarm(hour: 8, group: group.id, enabled: false))
        library.setGroupEnabled(false, groupID: group.id)
        XCTAssertFalse(library.groups[0].isEnabled)
        XCTAssertTrue(library.alarms.allSatisfy { $0.isEnabled == false })
        XCTAssertEqual(library.alarms.first { $0.schedule.hour == 7 }?.resumeWhenGroupEnables, true)
        XCTAssertEqual(library.alarms.first { $0.schedule.hour == 8 }?.resumeWhenGroupEnables, false)

        library.setGroupEnabled(true, groupID: group.id)
        XCTAssertEqual(library.alarms.first { $0.schedule.hour == 7 }?.isEnabled, true)
        XCTAssertEqual(library.alarms.first { $0.schedule.hour == 8 }?.isEnabled, false)
        XCTAssertTrue(library.alarms.allSatisfy { $0.resumeWhenGroupEnables == nil })
    }

    func testAlarmAddedToDisabledGroupStaysOffUntilTheGroupReturns() {
        var library = AlarmLibrary()
        let group = library.addGroup(name: "Work")
        library.setGroupEnabled(false, groupID: group.id)
        library.upsert(alarm(hour: 6, group: group.id, enabled: true))
        let stored = library.alarms[0]
        XCTAssertFalse(stored.isEnabled)
        XCTAssertEqual(stored.resumeWhenGroupEnables, true)
        library.setGroupEnabled(true, groupID: group.id)
        XCTAssertTrue(library.alarms[0].isEnabled)
    }

    func testDeletingDisabledGroupRestoresRememberedAlarms() {
        var library = AlarmLibrary()
        let group = library.addGroup(name: "Work")
        let original = alarm(hour: 7, group: group.id, enabled: true)
        library.upsert(original)
        library.setGroupEnabled(false, groupID: group.id)
        library.deleteGroup(id: group.id)
        XCTAssertTrue(library.groups.isEmpty)
        XCTAssertNil(library.alarms[0].groupID)
        XCTAssertTrue(library.alarms[0].isEnabled)
    }

    func testOneSoundAppliesToChosenAlarmsOnly() {
        var library = AlarmLibrary()
        let first = alarm(hour: 6, group: nil, enabled: true)
        let second = alarm(hour: 7, group: nil, enabled: true)
        let third = alarm(hour: 8, group: nil, enabled: true)
        library.upsert(first)
        library.upsert(second)
        library.upsert(third)
        library.setSound("bell", alarmIDs: [first.id, second.id])
        XCTAssertEqual(library.alarm(first.id)?.soundID, "bell")
        XCTAssertEqual(library.alarm(second.id)?.soundID, "bell")
        XCTAssertEqual(library.alarm(third.id)?.soundID, "classic")
    }

    func testListMoveReordersGroupsByOffset() {
        var library = AlarmLibrary()
        let morning = library.addGroup(name: "Morning")
        let work = library.addGroup(name: "Work")
        let night = library.addGroup(name: "Night")
        library.moveGroups(from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(library.groups.map(\.id), [night.id, morning.id, work.id])
        XCTAssertEqual(library.groups.map(\.sortIndex), [0, 1, 2])
    }

    func testGroupSelectionCircleSelectsAndClearsEveryAlarm() {
        let first = UUID()
        let second = UUID()
        XCTAssertEqual(GroupSelection.mark(alarmIDs: [first, second], selected: []), .none)
        let all = GroupSelection.toggle(alarmIDs: [first, second], selected: [])
        XCTAssertEqual(GroupSelection.mark(alarmIDs: [first, second], selected: all), .all)
        let partial = GroupSelection.toggle(alarmIDs: [second], selected: all)
        XCTAssertEqual(GroupSelection.mark(alarmIDs: [first, second], selected: partial), .partial)
        XCTAssertEqual(GroupSelection.toggle(alarmIDs: [], selected: partial), partial)
    }

    func testGroupOrderSurvivesRelaunchAndAMove() throws {
        let first = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!
        let saved = """
        {"alarms":[],"groups":[
          {"id":"\(first.uuidString)","name":"Weekdays","isEnabled":true,"symbol":"folder"},
          {"id":"\(second.uuidString)","name":"Weekend","isEnabled":true,"symbol":"sun.max"}
        ]}
        """
        var library = try JSONDecoder().decode(AlarmLibrary.self, from: Data(saved.utf8))
        library.normalizeGroupOrder()
        XCTAssertEqual(library.groups.map(\.name), ["Weekdays", "Weekend"])
        XCTAssertEqual(library.groups.map(\.sortIndex), [0, 1])
        library.moveGroup(second, before: first)
        XCTAssertEqual(library.groups.map(\.name), ["Weekend", "Weekdays"])
        let data = try JSONEncoder().encode(library)
        var loaded = try JSONDecoder().decode(AlarmLibrary.self, from: data)
        loaded.normalizeGroupOrder()
        XCTAssertEqual(loaded.groups.map(\.name), ["Weekend", "Weekdays"])
    }

    func testCollapsedGroupsStayCollapsed() {
        let name = "wakito.tests.group-expansion"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let id = UUID()
        XCTAssertTrue(GroupExpansionStore.isExpanded(id, defaults: defaults))
        GroupExpansionStore.setExpanded(false, id: id, defaults: defaults)
        XCTAssertFalse(GroupExpansionStore.isExpanded(id, defaults: defaults))
        GroupExpansionStore.setExpanded(true, id: id, defaults: defaults)
        XCTAssertTrue(GroupExpansionStore.isExpanded(id, defaults: defaults))
    }

    func testRenamingAGroupKeepsItsAlarms() {
        var library = AlarmLibrary()
        let group = library.addGroup(name: "Work", symbol: "folder")
        library.upsert(alarm(hour: 7, group: group.id, enabled: true))
        library.updateGroup(id: group.id, name: "  Office ", symbol: "briefcase")
        XCTAssertEqual(library.group(group.id)?.name, "Office")
        XCTAssertEqual(library.group(group.id)?.symbol, "briefcase")
        XCTAssertEqual(library.alarms[0].groupID, group.id)
        XCTAssertTrue(library.alarms[0].isEnabled)
    }

    func testMovingAnAlarmIntoADisabledGroupTurnsItOffUntilTheGroupReturns() {
        var library = AlarmLibrary()
        let group = library.addGroup(name: "Work")
        let item = alarm(hour: 7, group: nil, enabled: true)
        library.upsert(item)
        library.setGroupEnabled(false, groupID: group.id)
        library.moveAlarm(item.id, to: group.id)
        XCTAssertEqual(library.alarms[0].groupID, group.id)
        XCTAssertFalse(library.alarms[0].isEnabled)
        XCTAssertEqual(library.alarms[0].resumeWhenGroupEnables, true)
        library.moveAlarm(item.id, to: nil)
        XCTAssertNil(library.alarms[0].groupID)
        XCTAssertTrue(library.alarms[0].isEnabled)
        XCTAssertNil(library.alarms[0].resumeWhenGroupEnables)
    }

    func testIndividualToggleWhileGroupIsOffOnlyUpdatesTheMemory() {
        var library = AlarmLibrary()
        let group = library.addGroup(name: "Work")
        let item = alarm(hour: 7, group: group.id, enabled: true)
        library.upsert(item)
        library.setGroupEnabled(false, groupID: group.id)
        library.setEnabled(false, alarmID: item.id)
        XCTAssertFalse(library.alarms[0].isEnabled)
        XCTAssertEqual(library.alarms[0].resumeWhenGroupEnables, false)
        library.setGroupEnabled(true, groupID: group.id)
        XCTAssertFalse(library.alarms[0].isEnabled)
    }

    func testRemoteAlarmsLeaveTheLocalSections() {
        var library = AlarmLibrary()
        let group = library.addGroup(name: "Work")
        let ownGrouped = alarm(hour: 7, group: group.id, enabled: true)
        let ownLoose = alarm(hour: 8, group: nil, enabled: true)
        let remoteGrouped = alarm(
            hour: 9,
            group: group.id,
            enabled: true,
            origin: .remote(senderID: UUID(), senderName: "Ola", commandID: UUID())
        )
        let remoteLoose = alarm(
            hour: 10,
            group: nil,
            enabled: true,
            origin: .remote(senderID: UUID(), senderName: "Jan", commandID: UUID())
        )
        library.upsert(ownGrouped)
        library.upsert(ownLoose)
        library.upsert(remoteGrouped)
        library.upsert(remoteLoose)

        XCTAssertEqual(library.ownAlarms(in: group.id).map(\.id), [ownGrouped.id])
        XCTAssertEqual(library.ownAlarms(in: nil).map(\.id), [ownLoose.id])
        XCTAssertEqual(library.receivedFromOthers.map(\.id), [remoteGrouped.id, remoteLoose.id])
    }

    func testSnapshotWithoutSentAlarmsDecodesAsEmpty() throws {
        let profile = Participant(id: UUID(), displayName: "Maja")
        let snapshot = LibrarySnapshot.empty(profile: profile)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var object = try JSONSerialization.jsonObject(with: encoder.encode(snapshot)) as! [String: Any]
        object.removeValue(forKey: "sentAlarms")
        let stripped = try JSONSerialization.data(withJSONObject: object)
        let decoded = try decoder.decode(LibrarySnapshot.self, from: stripped)
        XCTAssertEqual(decoded.sentAlarms, [])
        XCTAssertEqual(decoded.profile.displayName, "Maja")

        let stored = SentAlarm(
            alarm: alarm(hour: 6, group: nil, enabled: true),
            recipientID: UUID(),
            recipientName: "Ola",
            sentAt: Date(timeIntervalSince1970: 1_700_000_000),
            commandID: UUID()
        )
        var withSent = snapshot
        withSent.sentAlarms = [stored]
        let roundTrip = try decoder.decode(LibrarySnapshot.self, from: encoder.encode(withSent))
        XCTAssertEqual(roundTrip.sentAlarms, [stored])
        XCTAssertTrue(roundTrip.library.alarms.isEmpty)
    }

    private func alarm(hour: Int, group: UUID?, enabled: Bool, origin: AlarmOrigin = .local) -> Alarm {
        Alarm(
            id: UUID(),
            schedule: .wallClock(hour: hour, minute: 0, repeatDays: []),
            label: "\(hour)",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: enabled,
            groupID: group,
            songLink: nil,
            origin: origin,
            resumeWhenGroupEnables: nil
        )
    }
}

final class ShareInviteCleanupTests: XCTestCase {
    func testFailedInviteIsNotKept() {
        var center = PermissionCenter()
        let owner = Participant(id: UUID(), displayName: "Maja")
        _ = center.createInvite(owner: owner, now: .now, code: "ABC", secret: "secret")
        center.removeUnsharedInvites()
        XCTAssertTrue(center.grants.isEmpty)
    }

    func testSavedShareIsKept() {
        var center = PermissionCenter()
        var grant = center.createInvite(owner: Participant(id: UUID(), displayName: "Maja"), now: .now, code: "ABC", secret: "s")
        grant.cloudKitRootRecordName = "grant-1"
        center.replace(grant)
        center.removeUnsharedInvites()
        XCTAssertEqual(center.grants.count, 1)
    }

    func testCloudKitErrorIncludesTheCode() {
        let error = CKError(.serverRejectedRequest)
        let text = CloudKitErrorText.message(for: error)
        XCTAssertTrue(text.contains("CKError \(CKError.Code.serverRejectedRequest.rawValue)"))
    }
}

final class SupportTenureTests: XCTestCase {
    func testMilestonesFollowTheFirstUseDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2024, month: 1, day: 15))!
        let afterFiveMonths = calendar.date(from: DateComponents(year: 2024, month: 6, day: 15))!
        XCTAssertTrue(SupportMilestone.oneMonth.isUnlocked(firstUse: start, now: afterFiveMonths, calendar: calendar))
        XCTAssertFalse(SupportMilestone.sixMonths.isUnlocked(firstUse: start, now: afterFiveMonths, calendar: calendar))
        let afterTwoYears = calendar.date(from: DateComponents(year: 2026, month: 1, day: 15))!
        XCTAssertTrue(SupportMilestone.twoYears.isUnlocked(firstUse: start, now: afterTwoYears, calendar: calendar))
        XCTAssertFalse(SupportMilestone.threeYears.isUnlocked(firstUse: start, now: afterTwoYears, calendar: calendar))
    }

    func testFirstUseKeepsTheEarlierDate() {
        let local = UserDefaults(suiteName: "wakito.tenure.local.\(UUID().uuidString)")!
        let cloud = MemoryFirstUseStore()
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_800_000_000)
        local.set(newer.timeIntervalSince1970, forKey: SupportTenureStore.key)
        cloud.set(older.timeIntervalSince1970, forKey: SupportTenureStore.key)
        let first = SupportTenureStore.ensureFirstUse(now: Date(), local: local, cloud: cloud)
        XCTAssertEqual(first.timeIntervalSince1970, older.timeIntervalSince1970, accuracy: 0.5)
        let stored = (local.object(forKey: SupportTenureStore.key) as? NSNumber)?.doubleValue ?? 0
        XCTAssertEqual(stored, older.timeIntervalSince1970, accuracy: 0.5)
    }
}

private final class MemoryFirstUseStore: FirstUseStore {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

final class LocalAchievementTests: XCTestCase {

    func testPlaceholderContentDecodesWithZeroRaised() throws {
        let json = """
        {"schemaVersion":1,"currency":"EUR","disclosure":{"en":"e","pl":"p"},"campaign":{"id":"placeholder","title":{"en":"t","pl":"t"},"who":{"en":"w","pl":"w"},"why":{"en":"y","pl":"y"},"photoURL":"","goalAmount":0,"raisedAmount":0,"date":"2026-11-19","linkURL":""},"history":[]}
        """
        let document = try AchievementsDocument.decode(Data(json.utf8))
        XCTAssertEqual(document.campaign?.raisedAmount, 0)
        XCTAssertEqual(document.totalDonated, 0)
        XCTAssertEqual(document.peopleHelped, 0)
        XCTAssertEqual(document.campaign?.progress, 0)
        XCTAssertNil(document.visibleUserCount)
        XCTAssertNil(document.campaign?.description)
        XCTAssertNil(document.campaign?.goalNote)
        XCTAssertNil(document.campaign?.photos)
        XCTAssertNil(document.campaign?.updates)
        XCTAssertNil(document.campaign?.thanks)
        XCTAssertEqual(document.campaign?.hasStory, false)
    }

    func testLegacyCampaignFileOmitsTheOptionalStory() throws {
        let document = try AchievementsDocument.decode(try Self.fixture("achievements-legacy"))
        XCTAssertEqual(document.schemaVersion, 1)
        XCTAssertEqual(document.campaign?.id, "placeholder")
        XCTAssertEqual(document.campaign?.raisedAmount, 0)
        XCTAssertNil(document.campaign?.description)
        XCTAssertNil(document.campaign?.goalNote)
        XCTAssertNil(document.campaign?.photos)
        XCTAssertNil(document.campaign?.updates)
        XCTAssertNil(document.campaign?.thanks)
        XCTAssertEqual(document.campaign?.gallery.isEmpty, true)
        XCTAssertEqual(document.campaign?.hasStory, false)
    }

    func testRichCampaignFileDecodesStoryPhotosUpdatesAndThanks() throws {
        let campaign = try XCTUnwrap(AchievementsDocument.decode(try Self.fixture("achievements-rich")).campaign)
        XCTAssertEqual(campaign.story(languageCode: "pl"), [
            "Pierwsza część historii.",
            "Druga część, po pustej linii."
        ])
        XCTAssertEqual(campaign.story(languageCode: "en").count, 2)
        XCTAssertEqual(campaign.photos?.count, 3)
        XCTAssertEqual(campaign.gallery.map(\.url), [
            "https://example.com/before.jpg",
            "https://example.com/after.jpg"
        ])
        XCTAssertEqual(campaign.gallery[0].visibleCaption?.pl, "Przed")
        XCTAssertNil(campaign.gallery[1].caption)
        XCTAssertEqual(campaign.visibleUpdates.map(\.date), ["2026-11-20", "2026-11-02"])
        XCTAssertEqual(campaign.visibleUpdates[0].visibleTitle?.en, "Handed over")
        XCTAssertNil(campaign.visibleUpdates[1].title)
        XCTAssertEqual(campaign.visibleUpdates[0].gallery.count, 1)
        XCTAssertEqual(campaign.visibleUpdates[1].gallery.isEmpty, true)
        XCTAssertEqual(campaign.visibleThanks.count, 2)
        XCTAssertEqual(campaign.visibleThanks[0].author, "Anna")
        XCTAssertEqual(campaign.visibleThanks[0].video?.absoluteString, "https://example.com/anna.mp4")
        XCTAssertNil(campaign.visibleThanks[1].author)
        XCTAssertNil(campaign.visibleThanks[1].photo)
        XCTAssertEqual(campaign.progress, 0.4, accuracy: 0.001)
        XCTAssertTrue(campaign.hasStory)
    }

    func testGoalNoteDecodesWhenPresentAndStaysNilWhenAbsent() throws {
        let without = """
        {"schemaVersion":1,"currency":"EUR","disclosure":{"en":"e","pl":"p"},"campaign":{"id":"x","title":{"en":"t","pl":"t"},"who":{"en":"w","pl":"w"},"why":{"en":"y","pl":"y"},"photoURL":"","goalAmount":100000,"raisedAmount":0,"date":"2026-11-20","linkURL":""},"history":[]}
        """
        let absent = try XCTUnwrap(AchievementsDocument.decode(Data(without.utf8)).campaign)
        XCTAssertNil(absent.goalNote)
        XCTAssertNil(absent.visibleGoalNote)
        XCTAssertEqual(absent.goalAmount, 100_000)

        let withNote = """
        {"schemaVersion":1,"currency":"EUR","disclosure":{"en":"e","pl":"p"},"campaign":{"id":"x","title":{"en":"t","pl":"t"},"who":{"en":"w","pl":"w"},"why":{"en":"y","pl":"y"},"photoURL":"","goalAmount":100000,"raisedAmount":0,"date":"2026-11-20","linkURL":"","goalNote":{"pl":"Cel: 100 000 € – czyli 50 000 użytkowników Wakito.","en":"Goal: €100,000 – that's 50,000 Wakito users."}},"history":[]}
        """
        let note = try XCTUnwrap(AchievementsDocument.decode(Data(withNote.utf8)).campaign?.goalNote)
        XCTAssertEqual(note.pl, "Cel: 100 000 € – czyli 50 000 użytkowników Wakito.")
        XCTAssertEqual(note.en, "Goal: €100,000 – that's 50,000 Wakito users.")
    }

    func testEuroAmountsUseTheLocaleThousandsSeparator() {
        let polish = Locale(identifier: "pl_PL")
        let raised = AchievementMoney.format(0, currencyCode: "EUR", locale: polish)
        let goal = AchievementMoney.format(100_000, currencyCode: "EUR", locale: polish)
        let label = "\(raised) / \(goal)"
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{202F}", with: " ")
        XCTAssertEqual(label, "0 € / 100 000 €")
    }

    func testBlankStoryAndEmptyListsStayHidden() throws {
        let json = """
        {"schemaVersion":1,"currency":"EUR","disclosure":{"en":"e","pl":"p"},"campaign":{"id":"x","title":{"en":"t","pl":"t"},"who":{"en":"w","pl":"w"},"why":{"en":"y","pl":"y"},"photoURL":"","goalAmount":1,"raisedAmount":0,"date":"2026-11-20","linkURL":"","description":{"en":"  ","pl":""},"photos":[],"updates":[{"date":"2026-11-20","text":{"en":"","pl":"  "}}],"thanks":[{"text":{"en":"","pl":""},"photoURL":"notaurl"}]},"history":[]}
        """
        let campaign = try XCTUnwrap(AchievementsDocument.decode(Data(json.utf8)).campaign)
        XCTAssertFalse(campaign.hasStory)
        XCTAssertTrue(campaign.gallery.isEmpty)
        XCTAssertTrue(campaign.visibleUpdates.isEmpty)
        XCTAssertTrue(campaign.visibleThanks.isEmpty)
    }

    private static func fixture(_ name: String) throws -> Data {
        let bundle = Bundle(for: LocalAchievementTests.self)
        let url = bundle.url(forResource: name, withExtension: "json")
            ?? bundle.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")
        let file = try XCTUnwrap(url, "Missing \(name).json in the test bundle")
        return try Data(contentsOf: file)
    }

    func testMissingOrZeroUserCountStaysHidden() throws {
        let zero = """
        {"schemaVersion":1,"currency":"EUR","disclosure":{"en":"e","pl":"p"},"userCount":0,"userCountDate":"2026-11-20","history":[]}
        """
        let document = try AchievementsDocument.decode(Data(zero.utf8))
        XCTAssertEqual(document.userCount, 0)
        XCTAssertNil(document.visibleUserCount)
    }

    func testPositiveUserCountIsShown() throws {
        let json = """
        {"schemaVersion":1,"currency":"EUR","disclosure":{"en":"e","pl":"p"},"userCount":1234,"userCountDate":"2026-11-20","history":[]}
        """
        let document = try AchievementsDocument.decode(Data(json.utf8))
        XCTAssertEqual(document.visibleUserCount, 1234)
        XCTAssertEqual(document.userCountDate, "2026-11-20")
    }

    func testCommunityFileOverridesTheAchievementsCount() throws {
        let json = """
        {"schemaVersion":1,"currency":"EUR","disclosure":{"en":"e","pl":"p"},"userCount":9,"userCountDate":"2026-11-01","history":[]}
        """
        let document = try AchievementsDocument.decode(Data(json.utf8))
        let hidden = document.applying(community: CommunityCountSnapshot(userCount: 0, userCountDate: "2026-11-20"))
        XCTAssertNil(hidden.visibleUserCount)
        let shown = document.applying(community: CommunityCountSnapshot(userCount: 1234, userCountDate: "2026-11-20"))
        XCTAssertEqual(shown.visibleUserCount, 1234)
        XCTAssertEqual(shown.userCountDate, "2026-11-20")
        let unchanged = document.applying(community: CommunityCountSnapshot(userCount: nil, userCountDate: nil))
        XCTAssertEqual(unchanged.visibleUserCount, 9)
    }
}

final class RemoteAlarmNoticeTests: XCTestCase {
    func testASharedAlarmArrivesWithoutANotification() {
        for action in [RemoteAction.upsert, .triggerNow, .cancel, .setEnabled, .offerSound] {
            XCTAssertNil(RemoteAlarmNotice.banner(action: action))
        }
    }

    func testTheAlarmIsStillStoredWhenTheBannerIsSilent() throws {
        let sender = Participant(id: UUID(), displayName: "Mateusz")
        let recipient = Participant(id: UUID(), displayName: "Ola")
        let grant = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/out",
            secret: "s",
            owner: sender,
            grantee: recipient,
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "grant",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_sender"
        )
        let alarm = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 6, minute: 30, repeatDays: []),
            label: "Morning",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        for action in [RemoteAction.upsert, .triggerNow] {
            var library = AlarmLibrary()
            let command = RemoteAlarmCommand(
                id: UUID(),
                grantID: grant.id,
                senderID: sender.id,
                recipientID: recipient.id,
                action: action,
                createdAt: .now,
                alarm: alarm,
                alarmID: alarm.id,
                enabled: true
            )
            XCTAssertNil(RemoteAlarmNotice.banner(action: command.action))
            try RemoteCommandApplier.apply(command: command, grant: grant, library: &library)
            XCTAssertEqual(library.alarms.map(\.id), [alarm.id])
            XCTAssertTrue(library.alarms[0].origin.isOwned(by: sender.id))
            if action == .triggerNow {
                XCTAssertTrue(library.alarms[0].isEnabled)
            }
        }
    }

    func testJoiningARingtoneAndAWakeReportStillNotify() {
        let joined = String(format: String(localized: "sharing.push.joined"), "Ola")
        XCTAssertTrue(joined.contains("Ola"))
        let ringtone = SharedRingtone.notice(sender: "Ola", soundName: "Budzik")
        XCTAssertTrue(ringtone.contains("Ola"))
        XCTAssertTrue(ringtone.contains("Budzik"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let at = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 6, minute: 30))!
        let up = WakeStatusNotice.text(name: "Ola", status: .up, at: at, calendar: calendar)
        let asleep = WakeStatusNotice.text(name: "Ola", status: .asleep, at: at, calendar: calendar)
        XCTAssertTrue(up.contains("Ola"))
        XCTAssertTrue(asleep.contains("Ola"))
        XCTAssertNotEqual(up, asleep)
    }
}

final class AppearanceTests: XCTestCase {
    func testDefaultsAreSystemOrangeAndPrimaryIcon() {
        let defaults = UserDefaults(suiteName: "wakito.appearance.\(UUID().uuidString)")!
        XCTAssertEqual(AppearanceRecord.load(from: defaults), .default)
        XCTAssertEqual(AppearanceRecord.default.accent, .orange)
        XCTAssertNil(AppTheme.system.colorScheme)
        XCTAssertEqual(AppTheme.light.colorScheme, .light)
        XCTAssertEqual(AppTheme.dark.colorScheme, .dark)
    }

    func testAppearanceRoundTrip() {
        let defaults = UserDefaults(suiteName: "wakito.appearance.\(UUID().uuidString)")!
        let record = AppearanceRecord(theme: .dark, accent: .teal, icon: .minimal)
        record.save(to: defaults)
        XCTAssertEqual(AppearanceRecord.load(from: defaults), record)
    }

    func testUnknownStoredValuesFallBack() {
        let defaults = UserDefaults(suiteName: "wakito.appearance.\(UUID().uuidString)")!
        defaults.set("nope", forKey: AppearanceKeys.theme)
        defaults.set("nope", forKey: AppearanceKeys.accent)
        defaults.set("nope", forKey: AppearanceKeys.icon)
        XCTAssertEqual(AppearanceRecord.load(from: defaults), .default)
    }

    func testAlternateIconNamesMatchTheAssetCatalog() {
        XCTAssertNil(AppIconChoice.primary.alternateName)
        XCTAssertEqual(AppIconChoice.dark.alternateName, "Dark")
        XCTAssertEqual(AppIconChoice.minimal.alternateName, "Minimal")
        XCTAssertEqual(AppIconChoice.color.alternateName, "Color")
        XCTAssertEqual(AppIconChoice.matching(alternateName: "Color"), .color)
        XCTAssertEqual(AppIconChoice.matching(alternateName: nil), .primary)
        XCTAssertEqual(AppAccent.allCases.count, 8)
    }
}

final class AlarmDeliveryTests: XCTestCase {
    func testGrantedPermissionNeverFallsBackToANotification() {
        let scheduled = AlarmDeliveryPolicy.decide(
            permission: .authorized,
            alarmKitAvailable: true,
            namedSoundError: nil,
            defaultSoundError: nil
        )
        XCTAssertEqual(scheduled, .alarmKit)

        let missingFile = AlarmDeliveryPolicy.decide(
            permission: .authorized,
            alarmKitAvailable: true,
            namedSoundError: "sound not found",
            defaultSoundError: nil
        )
        XCTAssertEqual(missingFile, .alarmKitSystemSound)

        let bothFailed = AlarmDeliveryPolicy.decide(
            permission: .authorized,
            alarmKitAvailable: true,
            namedSoundError: "sound not found",
            defaultSoundError: "schedule rejected"
        )
        XCTAssertEqual(bothFailed, .blocked("schedule rejected"))
    }

    func testNotificationFallbackRequiresDeniedOrUnavailableAlarmKit() {
        XCTAssertEqual(
            AlarmDeliveryPolicy.decide(
                permission: .denied,
                alarmKitAvailable: true,
                namedSoundError: nil,
                defaultSoundError: nil
            ),
            .notificationFallback
        )
        XCTAssertEqual(
            AlarmDeliveryPolicy.decide(
                permission: .authorized,
                alarmKitAvailable: false,
                namedSoundError: nil,
                defaultSoundError: nil
            ),
            .notificationFallback
        )
        XCTAssertEqual(
            AlarmDeliveryPolicy.decide(
                permission: .notDetermined,
                alarmKitAvailable: true,
                namedSoundError: nil,
                defaultSoundError: nil
            ),
            .blocked("Alarm permission has not been granted.")
        )
    }

    func testNamedSoundIsUsedWhenTheFileIsPresent() {
        XCTAssertEqual(
            AlarmSoundResolver.choose(preferredFilename: "classic.wav", present: ["classic.wav"]),
            .named("classic.wav")
        )
        XCTAssertEqual(
            AlarmSoundResolver.choose(preferredFilename: "clip.caf", present: ["clip.caf"]),
            .named("clip.caf")
        )
    }

    func testMissingSoundUsesTheSystemAlarmSound() {
        XCTAssertEqual(
            AlarmSoundResolver.choose(preferredFilename: "classic.wav", present: []),
            .systemDefault
        )
        XCTAssertEqual(
            AlarmSoundResolver.choose(preferredFilename: "missing.caf", present: ["classic.wav"]),
            .systemDefault
        )
    }
}

final class AlarmSyncPlanTests: XCTestCase {
    func testFirstSyncSchedulesEnabledAlarmsOnly() {
        let on = sample(enabled: true)
        let off = sample(enabled: false)
        let plan = AlarmSyncPlan.make(previous: [], current: [on, off])
        XCTAssertEqual(plan.schedule, [on.id])
        XCTAssertTrue(plan.cancel.isEmpty)
    }

    func testDisablingCancelsAndEditingReschedules() {
        let original = sample(enabled: true)
        var edited = original
        edited = Alarm(
            id: original.id,
            schedule: .wallClock(hour: 8, minute: 30, repeatDays: []),
            label: original.label,
            soundID: original.soundID,
            snoozeEnabled: original.snoozeEnabled,
            snoozeMinutes: original.snoozeMinutes,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let changed = AlarmSyncPlan.make(previous: [original], current: [edited])
        XCTAssertEqual(changed.schedule, [original.id])
        var disabled = edited
        disabled.isEnabled = false
        let off = AlarmSyncPlan.make(previous: [edited], current: [disabled])
        XCTAssertEqual(off.cancel, [original.id])
        XCTAssertTrue(off.schedule.isEmpty)
    }

    func testDeletingAnEnabledAlarmCancelsIt() {
        let alarm = sample(enabled: true)
        let plan = AlarmSyncPlan.make(previous: [alarm], current: [])
        XCTAssertEqual(plan.cancel, [alarm.id])
    }

    private func sample(enabled: Bool) -> Alarm {
        Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 7, minute: 0, repeatDays: [.monday]),
            label: "Morning",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: enabled,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
    }
}

final class PermissionTests: XCTestCase {
    func testInviteAcceptAndRevoke() throws {
        var center = PermissionCenter()
        let owner = Participant(id: UUID(), displayName: "Maja")
        let friend = Participant(id: UUID(), displayName: "Ola")
        let invite = center.createInvite(owner: owner, now: .now, code: "ABCD2345", secret: "s")
        XCTAssertThrowsError(try center.authorize(sender: friend.id, recipient: owner.id))
        XCTAssertThrowsError(try center.accept(code: "ABCD2345", grantee: owner, now: .now)) { error in
            XCTAssertEqual(error as? PermissionError, .cannotAcceptOwnInvite)
        }
        let active = try center.accept(code: "ABCD2345", grantee: friend, now: .now)
        XCTAssertEqual(active.state, .active)
        XCTAssertEqual(try center.authorize(sender: friend.id, recipient: owner.id).id, invite.id)
        XCTAssertThrowsError(try center.authorize(sender: owner.id, recipient: friend.id))
        let revoked = try center.revoke(grantID: invite.id, by: owner.id)
        XCTAssertEqual(revoked.state, .revoked)
        XCTAssertThrowsError(try center.authorize(sender: friend.id, recipient: owner.id))
    }

    func testStrangerCannotRevoke() {
        var center = PermissionCenter()
        let owner = Participant(id: UUID(), displayName: "Maja")
        let invite = center.createInvite(owner: owner, now: .now, code: "ZZZZZZZZ", secret: "s")
        XCTAssertThrowsError(try center.revoke(grantID: invite.id, by: UUID())) { error in
            XCTAssertEqual(error as? PermissionError, .notAllowed)
        }
    }

    func testRemoteUpsertCannotOverwriteALocalAlarm() throws {
        let owner = Participant(id: UUID(), displayName: "Maja")
        let friend = Participant(id: UUID(), displayName: "Ola")
        var center = PermissionCenter()
        let invite = center.createInvite(owner: owner, now: .now, code: "CODECODE", secret: "s")
        let grant = try center.accept(code: "CODECODE", grantee: friend, now: .now)
        let local = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 6, minute: 0, repeatDays: []),
            label: "Mine",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        var library = AlarmLibrary(alarms: [local], groups: [])
        let attack = RemoteAlarmCommand(
            id: UUID(),
            grantID: grant.id,
            senderID: friend.id,
            recipientID: owner.id,
            action: .cancel,
            createdAt: .now,
            alarm: nil,
            alarmID: local.id,
            enabled: nil
        )
        XCTAssertThrowsError(try RemoteCommandApplier.apply(command: attack, grant: grant, library: &library)) { error in
            XCTAssertEqual(error as? ApplyError, .notOwnedBySender)
        }
        XCTAssertEqual(library.alarms.count, 1)
    }

    func testTriggerNowAndCancelRoundTrip() throws {
        let owner = Participant(id: UUID(), displayName: "Maja")
        let friend = Participant(id: UUID(), displayName: "Ola")
        var center = PermissionCenter()
        let created = center.createInvite(owner: owner, now: .now, code: "RING1234", secret: "s")
        let grant = try center.accept(code: created.inviteCode, grantee: friend, now: .now)
        let alarm = Alarm(
            id: UUID(),
            schedule: .oneShot(fireAt: Date().addingTimeInterval(3)),
            label: "Now",
            soundID: "classic",
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let command = RemoteAlarmCommand(
            id: UUID(),
            grantID: grant.id,
            senderID: friend.id,
            recipientID: owner.id,
            action: .triggerNow,
            createdAt: .now,
            alarm: alarm,
            alarmID: alarm.id,
            enabled: true
        )
        var library = AlarmLibrary()
        try RemoteCommandApplier.apply(command: command, grant: grant, library: &library)
        XCTAssertEqual(library.alarms.count, 1)
        let processed = Date(timeIntervalSince1970: 1_700_000_000)
        let soon = WakeNowSchedule.applying(to: alarm, processedAt: processed)
        if case let .oneShot(fireAt) = soon.schedule {
            XCTAssertEqual(fireAt.timeIntervalSince(processed), WakeNowSchedule.leadTime, accuracy: 0.001)
        } else {
            XCTFail("Wake now has to be a one-shot alarm")
        }
        XCTAssertEqual(
            OutgoingVoice.payload(soundID: "voice-1", voiceName: "voice-1", uploaded: false),
            OutgoingVoice.Payload(soundID: SoundCatalog.defaultID, voiceRecordName: nil, warn: true)
        )
        XCTAssertEqual(
            OutgoingVoice.payload(soundID: "classic", voiceName: "voice-1", uploaded: true),
            OutgoingVoice.Payload(soundID: "voice-1", voiceRecordName: "voice-1", warn: false)
        )
        let toneID = "15FF7945-F4AA-402A-AD52-7B6A60C7F1D8"
        let tone = CustomSound(id: toneID, displayName: "Mine", filename: "\(toneID).caf")
        XCTAssertFalse(SharedAlarmTone.isImported("classic", customSounds: [tone]))
        XCTAssertFalse(SharedAlarmTone.isImported("voice-1", customSounds: [tone]))
        XCTAssertTrue(SharedAlarmTone.isImported(toneID, customSounds: [tone]))
        XCTAssertEqual(SharedAlarmTone.ringingFilename(soundID: toneID, customSounds: [tone]), "\(toneID).caf")
        XCTAssertEqual(SoundFiles.alarmKitName(for: toneID, customSounds: []), "\(toneID).wav")
        XCTAssertEqual(SoundFiles.alarmKitName(for: toneID, customSounds: [tone]), "\(toneID).caf")
        XCTAssertEqual(
            SharedAlarmTone.payload(soundID: toneID, uploaded: true),
            SharedAlarmTone.Payload(soundID: toneID, recordName: toneID, warn: false)
        )
        XCTAssertEqual(
            SharedAlarmTone.payload(soundID: toneID, uploaded: false),
            SharedAlarmTone.Payload(soundID: SoundCatalog.defaultID, recordName: nil, warn: true)
        )
        XCTAssertEqual(
            SharedAlarmTone.received(soundID: toneID, displayName: "Akhi", filename: "\(toneID).caf").displayName,
            "Akhi"
        )
        func assetFile() throws -> CKAsset {
            let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(UUID().uuidString).m4a")
            try Data([0]).write(to: file)
            return CKAsset(fileURL: file)
        }
        let production = CKRecord(recordType: VoiceAssetField.recordType)
        VoiceAssetField.assign(try assetFile(), on: production)
        XCTAssertNotNil(production[VoiceAssetField.key])
        XCTAssertNil(production[VoiceAssetField.legacyKey])
        XCTAssertNotNil(VoiceAssetField.asset(from: production))
        let legacy = CKRecord(recordType: VoiceAssetField.recordType)
        legacy[VoiceAssetField.legacyKey] = try assetFile()
        XCTAssertNotNil(VoiceAssetField.asset(from: legacy))
        XCTAssertTrue(library.alarms[0].origin.isOwned(by: friend.id))
        XCTAssertEqual(library.alarms[0].origin.senderName, "Ola")
        let cancel = RemoteAlarmCommand(
            id: UUID(),
            grantID: grant.id,
            senderID: friend.id,
            recipientID: owner.id,
            action: .cancel,
            createdAt: .now,
            alarm: nil,
            alarmID: alarm.id,
            enabled: nil
        )
        try RemoteCommandApplier.apply(command: cancel, grant: grant, library: &library)
        XCTAssertTrue(library.alarms.isEmpty)
        try RemoteCommandApplier.apply(command: cancel, grant: grant, library: &library)
    }

    func testSenderCancelOnTheirOwnShareRemovesTheAlarmAndASecondCancelIsHarmless() throws {
        let sender = Participant(id: UUID(), displayName: "Mateusz")
        let akhi = Participant(id: UUID(), displayName: "Akhi")
        let grant = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/mine",
            secret: "s",
            owner: sender,
            grantee: akhi,
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "root",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_me"
        )
        let alarm = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 7, minute: 0, repeatDays: []),
            label: "Morning",
            soundID: "bell",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .remote(senderID: sender.id, senderName: "Mateusz", commandID: UUID()),
            resumeWhenGroupEnables: nil
        )
        var library = AlarmLibrary()
        library.upsert(alarm)
        let cancel = RemoteAlarmCommand(
            id: UUID(),
            grantID: grant.id,
            senderID: sender.id,
            recipientID: akhi.id,
            action: .cancel,
            createdAt: .now,
            alarm: nil,
            alarmID: alarm.id,
            enabled: nil
        )
        XCTAssertTrue(grant.delivers(cancel))
        XCTAssertFalse(grant.allows(sender: sender.id, recipient: akhi.id))
        try RemoteCommandApplier.apply(command: cancel, grant: grant, library: &library)
        XCTAssertTrue(library.alarms.isEmpty)
        try RemoteCommandApplier.apply(command: cancel, grant: grant, library: &library)
        let group = UUID()
        let first = SentAlarm(alarm: alarm, recipientID: akhi.id, recipientName: "Akhi", sentAt: .now, commandID: UUID(), friendGroupID: group, friendGroupName: "Rodzina")
        var secondAlarm = alarm
        secondAlarm.id = UUID()
        let second = SentAlarm(alarm: secondAlarm, recipientID: UUID(), recipientName: "Ola", sentAt: .now, commandID: UUID(), friendGroupID: group, friendGroupName: "Rodzina")
        let alone = SentAlarm(alarm: alarm, recipientID: akhi.id, recipientName: "Akhi", sentAt: .now, commandID: UUID())
        XCTAssertEqual(SentAlarmEdit.targets(in: [first, second, alone], commandID: first.commandID).map(\.recipientName), ["Akhi", "Ola"])
        XCTAssertEqual(SentAlarmEdit.targets(in: [first, alone], commandID: alone.commandID).map(\.commandID), [alone.commandID])
        let edited = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 8, minute: 15, repeatDays: [.monday]),
            label: "Later",
            soundID: "morning",
            snoozeEnabled: false,
            snoozeMinutes: 5,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let replaced = SentAlarmEdit.replacing(first, with: edited)
        XCTAssertEqual(replaced.alarm.id, first.alarm.id)
        XCTAssertEqual(replaced.alarm.label, "Later")
        XCTAssertEqual(replaced.alarm.schedule.hour, 8)
        XCTAssertEqual(replaced.friendGroupID, group)
    }

    func testRevokedGrantRejectsCommands() throws {
        let owner = Participant(id: UUID(), displayName: "Maja")
        let friend = Participant(id: UUID(), displayName: "Ola")
        var center = PermissionCenter()
        let created = center.createInvite(owner: owner, now: .now, code: "REVOKE01", secret: "s")
        var grant = try center.accept(code: created.inviteCode, grantee: friend, now: .now)
        grant = try center.revoke(grantID: grant.id, by: friend.id)
        let command = RemoteAlarmCommand(
            id: UUID(),
            grantID: grant.id,
            senderID: friend.id,
            recipientID: owner.id,
            action: .upsert,
            createdAt: .now,
            alarm: Alarm(
                id: UUID(),
                schedule: .wallClock(hour: 1, minute: 2, repeatDays: []),
                label: "Nope",
                soundID: "classic",
                snoozeEnabled: false,
                snoozeMinutes: 9,
                isEnabled: true,
                groupID: nil,
                songLink: nil,
                origin: .local,
                resumeWhenGroupEnables: nil
            ),
            alarmID: nil,
            enabled: nil
        )
        var library = AlarmLibrary()
        XCTAssertThrowsError(try RemoteCommandApplier.apply(command: command, grant: grant, library: &library))
        XCTAssertTrue(library.alarms.isEmpty)
    }

    func testInviteCodeUsesUnambiguousAlphabet() {
        let bytes: [UInt8] = [0, 1, 10, 255]
        var index = 0
        let code = InviteCode.make(length: 4) {
            let byte = bytes[index]
            index += 1
            return byte
        }
        XCTAssertEqual(code.count, 4)
        XCTAssertTrue(code.allSatisfy { InviteCode.alphabet.contains($0) })
        XCTAssertFalse(code.contains("0"))
        XCTAssertFalse(code.contains("O"))
        XCTAssertFalse(code.contains("1"))
        XCTAssertFalse(code.contains("I"))
    }
}

final class SongLinkTests: XCTestCase {
    func testSupportedLinks() {
        XCTAssertEqual(SongLink.parse("https://open.spotify.com/track/abc")?.service, .spotify)
        XCTAssertEqual(SongLink.parse("spotify:track:abc")?.service, .spotify)
        XCTAssertEqual(SongLink.parse("https://youtu.be/dQw4w9WgXcQ")?.service, .youTube)
        XCTAssertEqual(SongLink.parse("https://music.youtube.com/watch?v=abc")?.service, .youTube)
        XCTAssertEqual(SongLink.parse("https://music.apple.com/pl/album/x/123")?.service, .appleMusic)
        XCTAssertEqual(SongLink.parse("music.apple.com/us/song/x/1")?.service, .appleMusic)
    }

    func testRejectsOtherWebsitesAndBlankText() {
        XCTAssertNil(SongLink.parse("https://example.com/song"))
        XCTAssertNil(SongLink.parse("   "))
        XCTAssertNil(SongLink.parse("not a url %%"))
    }
}

final class TrimWindowTests: XCTestCase {
    func testClampsToThirtySeconds() {
        let window = TrimWindow(start: 0, end: 45).clamped(to: 120)
        XCTAssertEqual(window?.duration ?? -1, 30, accuracy: 0.001)
    }

    func testSwapsReversedHandles() {
        let window = TrimWindow(start: 12, end: 4).clamped(to: 20)
        XCTAssertEqual(window?.start ?? -1, 4, accuracy: 0.001)
        XCTAssertEqual(window?.end ?? -1, 12, accuracy: 0.001)
    }

    func testRejectsTinyAssets() {
        XCTAssertNil(TrimWindow(start: 0, end: 1).clamped(to: 0.1))
    }

    func testNegativeStartIsPulledToZero() {
        let window = TrimWindow(start: -5, end: 8).clamped(to: 40)
        XCTAssertEqual(window?.start ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(window?.end ?? -1, 8, accuracy: 0.001)
    }
}

final class AudioTrimmerTests: XCTestCase {
    func testTrimKeepsTheSelectedSecond() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("tone.wav")
        let destination = directory.appendingPathComponent("clip.caf")
        try WAVFixture.write(to: source, seconds: 2)
        let before = try await AudioTrimmer.duration(of: source)
        XCTAssertEqual(before, 2, accuracy: 0.05)
        try await AudioTrimmer.trim(source: source, window: TrimWindow(start: 0.5, end: 1.5), destination: destination)
        let after = try await AudioTrimmer.duration(of: destination)
        XCTAssertEqual(after, 1, accuracy: 0.08)
        let peak = try Self.peak(of: destination)
        XCTAssertGreaterThan(peak, 0.45)
        XCTAssertLessThan(peak, 0.95)
    }

    func testM4ATrimWritesAPlayableCAF() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("tone.m4a")
        let destination = directory.appendingPathComponent("clip.caf")
        try M4AFixture.write(to: source, seconds: 1.2)
        let before = try await AudioTrimmer.duration(of: source)
        XCTAssertEqual(before, 1.2, accuracy: 0.2)
        try await AudioTrimmer.trim(source: source, window: TrimWindow(start: 0.2, end: 0.9), destination: destination)
        XCTAssertEqual(destination.pathExtension, "caf")
        let after = try await AudioTrimmer.duration(of: destination)
        XCTAssertEqual(after, 0.7, accuracy: 0.2)
        let file = try AVAudioFile(forReading: destination)
        XCTAssertGreaterThan(file.length, 0)
        XCTAssertEqual(file.fileFormat.commonFormat, .pcmFormatInt16)
    }

    func testUnreadableAudioHasNoDuration() async {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(UUID().uuidString).m4a")
        try? Data("not audio".utf8).write(to: url)
        do {
            _ = try await AudioTrimmer.duration(of: url)
            XCTFail("A text file should not have a duration")
        } catch {
            XCTAssertEqual(error as? AudioTrimError, .unreadable)
        }
    }

    func testSpikyAudioStopsAtThePeakCeiling() {
        let gain = AlarmLoudness.gain(peak: 0.5, meanSquare: 0.001)
        XCTAssertEqual(gain * 0.5, AlarmLoudness.peakCeiling, accuracy: 0.001)
    }

    func testSoundFilenamesIncludeTheExtension() {
        let custom = CustomSound(id: "abc", displayName: "Clip", filename: "abc.caf")
        XCTAssertEqual(SoundFiles.alarmKitName(for: "classic", customSounds: []), "classic.wav")
        XCTAssertEqual(SoundFiles.notificationName(for: "classic", customSounds: []), "classic.wav")
        XCTAssertEqual(SoundFiles.alarmKitName(for: "abc", customSounds: [custom]), "abc.caf")
        XCTAssertEqual(SoundFiles.notificationName(for: "abc", customSounds: [custom]), "abc.caf")
        XCTAssertEqual(SoundFiles.alarmKitName(for: "dawn", customSounds: []), "dawn.caf")
        XCTAssertEqual(SoundFiles.notificationName(for: "sleepy", customSounds: []), "sleepy.caf")
    }

    func testNewSoundsSitBesideTheOriginalFive() {
        XCTAssertEqual(SoundCatalog.defaultID, "classic")
        XCTAssertEqual(
            Array(SoundCatalog.bundled.prefix(5).map(\.id)),
            ["classic", "chime", "rise", "pulse", "bell"]
        )
        XCTAssertEqual(
            SoundCatalog.bundled.dropFirst(5).map(\.id),
            ["dawn", "beep", "bells", "digital", "morning", "birds", "marimba", "sleepy"]
        )
        XCTAssertTrue(SoundCatalog.bundled.prefix(5).allSatisfy { $0.fileExtension == "wav" })
        XCTAssertTrue(SoundCatalog.bundled.dropFirst(5).allSatisfy { $0.fileExtension == "caf" })
    }

    private static func peak(of url: URL) throws -> Float {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            return 0
        }
        try file.read(into: buffer)
        guard let channels = buffer.floatChannelData else { return 0 }
        var peak: Float = 0
        for frame in 0..<Int(buffer.frameLength) {
            peak = max(peak, abs(channels[0][frame]))
        }
        return peak
    }
}

enum M4AFixture {
    static func write(to url: URL, seconds: Double, sampleRate: Double = 44_100) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(sampleRate * seconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw AudioTrimError.exportFailed
        }
        buffer.frameLength = frames
        if let samples = buffer.floatChannelData?[0] {
            for index in 0..<Int(frames) {
                samples[index] = sin(2 * Float.pi * 440 * Float(index) / Float(sampleRate)) * 0.4
            }
        } else if let samples = buffer.int16ChannelData?[0] {
            for index in 0..<Int(frames) {
                samples[index] = Int16(sin(2 * Float.pi * 440 * Float(index) / Float(sampleRate)) * 8_000)
            }
        }
        try file.write(from: buffer)
    }
}

enum WAVFixture {
    static func write(to url: URL, seconds: Double, sampleRate: Int = 44_100) throws {
        let frames = Int(Double(sampleRate) * seconds)
        var data = Data()
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46])
        data.append(uint32(UInt32(36 + frames * 2)))
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45])
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20])
        data.append(uint32(16))
        data.append(uint16(1))
        data.append(uint16(1))
        data.append(uint32(UInt32(sampleRate)))
        data.append(uint32(UInt32(sampleRate * 2)))
        data.append(uint16(2))
        data.append(uint16(16))
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61])
        data.append(uint32(UInt32(frames * 2)))
        for index in 0..<frames {
            let sample = sin(2 * Double.pi * 440 * Double(index) / Double(sampleRate))
            var value = Int16(sample * 8000).littleEndian
            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        try data.write(to: url)
    }

    private static func uint32(_ value: UInt32) -> Data {
        var little = value.littleEndian
        return withUnsafeBytes(of: &little) { Data($0) }
    }

    private static func uint16(_ value: UInt16) -> Data {
        var little = value.littleEndian
        return withUnsafeBytes(of: &little) { Data($0) }
    }
}

final class InviteLinkPolicyTests: XCTestCase {
    func testPendingInviteStaysOpenToTheLink() {
        XCTAssertTrue(InviteLinkPolicy.allowsAnyoneWithLink(grantState: .pending))
    }

    func testAcceptedOrRevokedInviteStopsNewPeople() {
        XCTAssertFalse(InviteLinkPolicy.allowsAnyoneWithLink(grantState: .active))
        XCTAssertFalse(InviteLinkPolicy.allowsAnyoneWithLink(grantState: .revoked))
    }

    func testOnlyHTTPSLinksCanBeCopied() {
        XCTAssertEqual(
            InviteLinkPolicy.url(from: " https://www.icloud.com/share/abc ")?.absoluteString,
            "https://www.icloud.com/share/abc"
        )
        XCTAssertNil(InviteLinkPolicy.url(from: "OLA-DEMO"))
        XCTAssertNil(InviteLinkPolicy.url(from: "http://example.com/share"))
    }

    func testCloudShareLinkIsRecognizedInsideTheInviteMessage() {
        let link = "https://www.icloud.com/share/abc123"
        XCTAssertTrue(InviteLinkPolicy.isCloudShare(URL(string: link)!))
        XCTAssertFalse(InviteLinkPolicy.isCloudShare(URL(string: "https://example.com/share/abc")!))
        XCTAssertEqual(
            InviteLinkPolicy.cloudShareURL(from: "Open this link in Wakito. \(link)")?.absoluteString,
            link
        )
        XCTAssertNil(InviteLinkPolicy.cloudShareURL(from: "no link here"))
    }

    func testAcceptedInviteeIsVisibleToTheOwnerAndCanSetThatPhone() {
        let owner = Participant(id: UUID(), displayName: "A")
        let friend = Participant(id: UUID(), displayName: "B")
        var grant = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/abc",
            secret: "s",
            owner: owner,
            grantee: nil,
            state: .pending,
            createdAt: .now,
            cloudKitRootRecordName: "grant",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "__defaultOwner__"
        )
        XCTAssertEqual(ShareRoster.canSetAlarmsHere(profileID: owner.id, grants: [grant]).count, 1)
        XCTAssertTrue(ShareRoster.phonesICanSet(profileID: owner.id, grants: [grant]).isEmpty)
        grant.grantee = friend
        grant.state = .active
        XCTAssertEqual(ShareRoster.canSetAlarmsHere(profileID: owner.id, grants: [grant]).first?.grantee?.displayName, "B")
        XCTAssertEqual(ShareRoster.phonesICanSet(profileID: friend.id, grants: [grant]).first?.owner.displayName, "A")
    }
}

final class AsyncDeadlineTests: XCTestCase {
    func testAHungCallBecomesATimeout() async {
        do {
            _ = try await AsyncDeadline.run(seconds: 0.05) {
                try await Task.sleep(for: .seconds(5))
                return "late"
            }
            XCTFail("The hung call should time out")
        } catch {
            XCTAssertEqual(error as? AsyncDeadlineError, .timedOut)
        }
    }

    func testAFastCallReturnsBeforeTheDeadline() async throws {
        let value = try await AsyncDeadline.run(seconds: 2) { "ready" }
        XCTAssertEqual(value, "ready")
    }
}

final class ReleaseNotesTests: XCTestCase {
    func testFileOrderIsNewestFirstAndBuildIsOptional() throws {
        let json = """
        {"entries":[
          {"version":"1.0.0","date":"2026-11-19","changes":{"en":["Older"],"pl":["Starsze"]}},
          {"version":"1.0.0","build":22,"date":"2026-11-20","changes":{"en":["Newer"],"pl":["Nowsze"]}}
        ]}
        """.data(using: .utf8)!
        let notes = try ReleaseNotesDocument.decode(json).newestFirst
        XCTAssertEqual(notes.map(\.heading), ["1.0.0", "1.0.0 (22)"])
        XCTAssertEqual(notes[0].bullets(for: "pl"), ["Starsze"])
        XCTAssertEqual(notes[1].bullets(for: "fr"), ["Newer"])
        XCTAssertEqual(notes[0].sections(for: "en").populated, [.highlights])
    }

    func testEmptySectionsAreOmittedAndTheOrderIsFixed() throws {
        let json = """
        {"entries":[
          {"version":"1.0.0","date":"2026-12-01","changes":{
            "en":{"highlights":["Big"],"features":[],"fixes":["Fixed"]},
            "pl":{"highlights":["Duże"],"features":["Nowe"],"fixes":[]}
          }}
        ]}
        """.data(using: .utf8)!
        let note = try ReleaseNotesDocument.decode(json).newestFirst[0]
        XCTAssertEqual(note.sections(for: "en").populated, [.highlights, .fixes])
        XCTAssertEqual(note.bullets(for: "en"), ["Big", "Fixed"])
        XCTAssertEqual(note.sections(for: "pl").populated, [.highlights, .features])
        XCTAssertEqual(note.sections(for: "pl").lines(for: .features), ["Nowe"])
    }

    func testBundledHistoryStartsWithTheLatestChange() {
        let notes = ReleaseNotesDocument.bundled().newestFirst
        XCTAssertGreaterThanOrEqual(notes.count, 9)
        let polish = notes.first?.bullets(for: "pl").joined(separator: " ") ?? ""
        let english = notes.first?.bullets(for: "en").joined(separator: " ") ?? ""
        XCTAssertTrue(polish.contains("stała cena 3 € rocznie na zawsze"))
        XCTAssertFalse(polish.localizedCaseInsensitiveContains("zablokowan"))
        XCTAssertTrue(english.localizedCaseInsensitiveContains("Polish"))
        XCTAssertTrue(english.contains("clearer"))
        XCTAssertTrue(english.contains("early yearly"))
        XCTAssertEqual(notes.first?.sections(for: "en").populated, [.features])
        XCTAssertEqual(notes.first?.sections(for: "pl").populated, [.features])
        guard let recommended = notes.first(where: { $0.bullets(for: "pl").joined(separator: " ").contains("polecany") }) else {
            XCTFail("Missing the recommended yearly plan entry")
            return
        }
        XCTAssertGreaterThan(notes.firstIndex(of: recommended) ?? -1, 0)
        let recommendedPolish = recommended.bullets(for: "pl").joined(separator: " ")
        let recommendedEnglish = recommended.bullets(for: "en").joined(separator: " ")
        XCTAssertTrue(recommendedPolish.contains("100 000"))
        XCTAssertTrue(recommendedPolish.contains("12 EUR"))
        XCTAssertTrue(recommendedPolish.contains("3 EUR"))
        XCTAssertTrue(recommendedEnglish.contains("recommended"))
        XCTAssertTrue(recommendedEnglish.contains("100,000"))
        XCTAssertTrue(recommendedEnglish.contains("12 EUR"))
        XCTAssertTrue(recommendedEnglish.contains("3 EUR"))
        guard let introduced = notes.first(where: { $0.bullets(for: "pl").joined(separator: " ").contains("W Ustawieniach jest Subskrypcja") }) else {
            XCTFail("Missing the subscription introduction entry")
            return
        }
        XCTAssertGreaterThan(notes.firstIndex(of: introduced) ?? -1, 0)
        XCTAssertTrue(introduced.bullets(for: "en").joined(separator: " ").contains("Subscription"))
        guard let quiet = notes.first(where: { $0.bullets(for: "pl").joined(separator: " ").contains("po cichu") }) else {
            XCTFail("Missing the quiet sharing entry")
            return
        }
        XCTAssertTrue(quiet.bullets(for: "en").joined(separator: " ").contains("without a notification"))
        XCTAssertTrue(quiet.bullets(for: "pl").joined(separator: " ").contains("bez powiadomienia"))
        XCTAssertGreaterThan(notes.firstIndex(of: quiet) ?? -1, 0)
        guard let titles = notes.first(where: { $0.bullets(for: "pl").joined(separator: " ").contains("Tytuły kart") }) else {
            XCTFail("Missing the tab title entry")
            return
        }
        XCTAssertTrue(titles.bullets(for: "en").joined(separator: " ").contains("no longer hidden under the search field"))
        XCTAssertGreaterThan(notes.firstIndex(of: titles) ?? -1, 0)
        guard let defaults = notes.first(where: { $0.bullets(for: "pl").joined(separator: " ").contains("domyślny") }) else {
            XCTFail("Missing the default ringtone entry")
            return
        }
        XCTAssertTrue(defaults.bullets(for: "pl").joined(separator: " ").contains("własny"))
        guard let search = notes.first(where: { $0.bullets(for: "pl").joined(separator: " ").contains("Stuknięcie wyniku") }) else {
            XCTFail("Missing the search entry")
            return
        }
        XCTAssertEqual(search.sections(for: "en").populated, [.highlights, .features])
        XCTAssertEqual(search.sections(for: "pl").populated, [.highlights, .features])
        guard let ringtone = notes.first(where: { note in
            note.bullets(for: "en").contains { $0.contains("a copy is kept in iCloud with your alarms") }
        }) else {
            XCTFail("Missing the ringtone entry dated after the calendar")
            return
        }
        XCTAssertGreaterThan(notes.firstIndex(of: ringtone) ?? -1, 0)
        XCTAssertLessThan(defaults.date, ringtone.date)
        let history = notes.flatMap { $0.bullets(for: "en") }.joined(separator: " ")
        XCTAssertTrue(history.contains("full screen"))
        XCTAssertTrue(history.contains("Achievements"))
        XCTAssertFalse(history.localizedCaseInsensitiveContains("Przypomnij"))
    }

    func testSpokenRepeatsAnnounceTheirOwnClockTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parent = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let first = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 6, minute: 30))!
        let alarm = Alarm(
            id: parent,
            schedule: .oneShot(fireAt: first),
            label: "Morning",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let slots = SpokenTimePlan.slots(for: alarm, calendar: calendar)
        XCTAssertEqual(slots.count, SpokenTimePlan.repeatCount)
        XCTAssertEqual(slots[0].hour, 6)
        XCTAssertEqual(slots[0].minute, 30)
        XCTAssertTrue(slots[0].isPrimary)
        XCTAssertEqual(slots[1].hour, 6)
        XCTAssertEqual(slots[1].minute, 35)
        XCTAssertEqual(slots[2].minute, 40)
        XCTAssertEqual(SpokenTimePlan.phrase(hour: 6, minute: 30, languageCode: "pl"), "Jest 6:30")
        XCTAssertEqual(SpokenTimePlan.phrase(hour: 18, minute: 5, languageCode: "pl"), "Jest 18:05")
        XCTAssertEqual(SpokenTimePlan.phrase(hour: 6, minute: 30, languageCode: "en"), "It's 6:30 AM")
        XCTAssertEqual(SpokenTimePlan.phrase(hour: 18, minute: 5, languageCode: "en"), "It's 6:05 PM")
        XCTAssertEqual(SpokenTimePlan.voiceLanguage(languageCode: "pl"), "pl-PL")
        XCTAssertEqual(SpokenTimePlan.voiceLanguage(languageCode: "en"), "en-US")
        XCTAssertEqual(SpokenTimeMix.toneFrameCount(available: 22_050 * 12), 22_050 * 12)
        XCTAssertNotEqual(SpokenTimeMix.toneFrameCount(available: 22_050 * 12), 22_050 * 2)
        XCTAssertTrue(SpokenTimeMix.accepts(toneSeconds: 12, speechSeconds: 2))
        XCTAssertFalse(SpokenTimeMix.accepts(toneSeconds: 28, speechSeconds: 3))
        let again = SpokenTimePlan.alarmID(parent: parent, offsetMinutes: 5)
        XCTAssertEqual(SpokenTimePlan.alarmID(parent: parent, offsetMinutes: 5), again)
        XCTAssertNotEqual(again, parent)
        XCTAssertEqual(SpokenTimePlan.alarmID(parent: parent, offsetMinutes: 0), parent)
        let mondayLate = SpokenTimePlan.clock(hour: 23, minute: 55, addingMinutes: 5)
        XCTAssertEqual(mondayLate.hour, 0)
        XCTAssertEqual(mondayLate.minute, 0)
        XCTAssertEqual(mondayLate.dayShift, 1)
        XCTAssertEqual(SpokenTimePlan.shifted([.monday], by: 1), [.tuesday])
        let name = SpokenTimePlan.filename(parent: parent, hour: 6, minute: 35)
        XCTAssertTrue(name.hasPrefix("spoken-"))
        XCTAssertTrue(name.contains("0635"))
        XCTAssertEqual(
            SpokenTimePlan.staleNames(existing: [name, "spoken-old.caf", "classic.wav"], keeping: [name]),
            ["spoken-old.caf"]
        )
        let defaults = UserDefaults(suiteName: "wakito.tests.speak-time.\(UUID().uuidString)")!
        XCTAssertTrue(SpeakTimeSetting.isEnabled(in: defaults))
        SpeakTimeSetting.setEnabled(false, in: defaults)
        XCTAssertFalse(SpeakTimeSetting.isEnabled(in: defaults))
    }

    func testLongRingtoneIsTrimmedSoTheSpokenTimeFits() {
        let rate = 22_050.0
        let bundled = SpokenTimeMix.plan(toneFrames: 12 * 22_050, speechFrames: 2 * 22_050, sampleRate: rate)
        XCTAssertEqual(bundled?.trimmed, false)
        XCTAssertEqual(bundled?.toneFrames, 12 * 22_050)
        XCTAssertEqual(bundled?.fadeFrames, 0)

        let speech = 3 * 22_050
        let long = SpokenTimeMix.plan(toneFrames: 40 * 22_050, speechFrames: speech, sampleRate: rate)
        XCTAssertEqual(long?.trimmed, true)
        XCTAssertEqual(long?.toneFrames, 27 * 22_050)
        XCTAssertEqual((long?.toneFrames ?? 0) + speech, Int(SpokenTimeMix.maximumSeconds * rate))
        XCTAssertEqual(long?.fadeFrames, Int((SpokenTimeMix.fadeSeconds * rate).rounded()))

        var samples = [Int16](repeating: 1_000, count: 8)
        samples.withUnsafeMutableBufferPointer { buffer in
            SpokenTimeMix.fadeOut(samples: buffer.baseAddress!, count: buffer.count, fadeFrames: 4)
        }
        XCTAssertEqual(samples[0], 1_000)
        XCTAssertEqual(samples[3], 1_000)
        XCTAssertEqual(samples[4], 1_000)
        XCTAssertGreaterThan(samples[4], samples[5])
        XCTAssertGreaterThan(samples[5], samples[6])
        XCTAssertEqual(samples[7], 0)
        XCTAssertEqual(SpokenFileFormat.sampleRate, 44_100)
        XCTAssertEqual(SpokenFileFormat.channels, 1)
        XCTAssertEqual(SpokenFileFormat.bitDepth, 16)
        XCTAssertLessThanOrEqual(12 + 4, SpokenFileFormat.maximumSeconds)
        let legacyName = SpokenTimePlan.filename(parent: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!, hour: 6, minute: 30)
        XCTAssertEqual(legacyName, "spoken-aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee-0630.caf")
    }

    func testSpokenFileInLibrarySoundsIsTheScheduledSound() throws {
        let directory = try SoundFiles.librarySoundsDirectory()
        XCTAssertEqual(directory.lastPathComponent, "Sounds")
        XCTAssertEqual(directory.deletingLastPathComponent().lastPathComponent, "Library")
        let token = UUID().uuidString
        let toneURL = directory.appendingPathComponent("tone-\(token).caf")
        let spokenURL = directory.appendingPathComponent("spoken-\(token).caf")
        defer {
            try? FileManager.default.removeItem(at: toneURL)
            try? FileManager.default.removeItem(at: spokenURL)
        }
        let toneFrames = 22_050
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 22_050, channels: 1, interleaved: true)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 22_050,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let toneBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(toneFrames))!
        toneBuffer.frameLength = AVAudioFrameCount(toneFrames)
        if let channel = toneBuffer.int16ChannelData {
            for index in 0..<toneFrames {
                channel[0][index] = index.isMultiple(of: 2) ? 1_000 : -1_000
            }
        }
        let toneFile = try AVAudioFile(forWriting: toneURL, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try toneFile.write(from: toneBuffer)
        let speech = Array(repeating: Int16(8_000), count: 4_000)
        XCTAssertTrue(SpokenTimeAudio.writeMix(toneURL: toneURL, speechSamples: speech, destination: spokenURL))
        XCTAssertTrue(FileManager.default.fileExists(atPath: spokenURL.path))
        XCTAssertEqual(spokenURL.pathExtension, "caf")
        let written = try AVAudioFile(forReading: spokenURL)
        let speechPeak = SpokenTimeAudio.peak(in: spokenURL, afterFrame: max(0, Int(written.length) - speech.count))
        XCTAssertGreaterThan(speechPeak, 1_000)
        let formatID = (written.fileFormat.settings[AVFormatIDKey] as? NSNumber)?.intValue
            ?? (written.fileFormat.settings[AVFormatIDKey] as? Int)
        let bits = (written.fileFormat.settings[AVLinearPCMBitDepthKey] as? NSNumber)?.intValue
            ?? (written.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int)
        XCTAssertEqual(formatID, Int(kAudioFormatLinearPCM))
        XCTAssertEqual(written.fileFormat.sampleRate, 44_100)
        XCTAssertEqual(Int(written.processingFormat.channelCount), 1)
        XCTAssertEqual(bits, 16)
        let duration = try XCTUnwrap(SpokenTimeAudio.duration(spokenURL))
        XCTAssertLessThanOrEqual(duration, 30)
        XCTAssertGreaterThan(duration, 1)
        XCTAssertTrue(spokenURL.path.contains("/Library/Sounds/"))
        let bytes = (try spokenURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let choice = SpokenTimeSchedule.choose(
            catalogName: "classic.wav",
            spokenFilename: spokenURL.lastPathComponent,
            existsInLibrarySounds: true,
            duration: SpokenTimeAudio.duration(spokenURL),
            byteCount: bytes,
            speechPeak: speechPeak
        )
        XCTAssertTrue(choice.usesSpokenFile)
        XCTAssertEqual(choice.soundName, spokenURL.lastPathComponent)
        let missing = SpokenTimeSchedule.choose(
            catalogName: "classic.wav",
            spokenFilename: spokenURL.lastPathComponent,
            existsInLibrarySounds: false,
            duration: 14,
            byteCount: bytes,
            speechPeak: speechPeak
        )
        XCTAssertFalse(missing.usesSpokenFile)
        XCTAssertEqual(missing.soundName, "classic.wav")
    }

    func testCatalogThenReplaceLeavesExactlyOneAlarm() {
        let id = UUID()
        let rejected = AlarmScheduleBook.afterSave(
            id: id,
            catalog: "classic.wav",
            catalogAccepted: true,
            spoken: "spoken-a.caf",
            spokenAccepted: false
        )
        XCTAssertEqual(rejected.sounds, [id: "classic.wav"])
        XCTAssertTrue(rejected.cancelled.isEmpty)
        XCTAssertEqual(rejected.sounds.count, 1)

        let replaced = AlarmScheduleBook.afterSave(
            id: id,
            catalog: "classic.wav",
            catalogAccepted: true,
            spoken: "spoken-a.caf",
            spokenAccepted: true
        )
        XCTAssertEqual(replaced.sounds, [id: "spoken-a.caf"])
        XCTAssertTrue(replaced.cancelled.isEmpty)
        XCTAssertEqual(replaced.sounds.count, 1)
        XCTAssertFalse(replaced.cancelled.contains(id))
    }

    func testTheToneStaysUntilASpokenFileIsActuallyPlayable() {
        XCTAssertEqual(RepeatFollowUp.ringSeconds, 60)
        XCTAssertNil(SpokenTimeUpgrade.soundName(candidate: "spoken-a.caf", usable: false))
        XCTAssertNil(SpokenTimeUpgrade.soundName(candidate: nil, usable: true))
        XCTAssertEqual(SpokenTimeUpgrade.soundName(candidate: "spoken-a.caf", usable: true), "spoken-a.caf")
        XCTAssertFalse(AlarmSoundCheck.isUsable(
            filename: "spoken-a.m4a",
            exists: true,
            byteCount: 2_000,
            duration: 2,
            readable: true,
            supportedEncoding: true
        ))
        XCTAssertFalse(AlarmSoundCheck.isUsable(
            filename: "spoken-a.caf",
            exists: true,
            byteCount: 2_000,
            duration: 31,
            readable: true,
            supportedEncoding: true
        ))
        XCTAssertFalse(AlarmSoundCheck.isUsable(
            filename: "spoken-a.caf",
            exists: true,
            byteCount: 2_000,
            duration: 2,
            readable: true,
            supportedEncoding: false
        ))
        XCTAssertTrue(AlarmSoundCheck.isUsable(
            filename: "spoken-a.caf",
            exists: true,
            byteCount: 2_000,
            duration: 8,
            readable: true,
            supportedEncoding: true
        ))
        let parent = UUID()
        let other = UUID()
        let reserved: Set<UUID> = [parent, other]
        XCTAssertNil(SpokenTimePlan.companionID(parent: parent, offsetMinutes: 0, reserved: reserved))
        let companion = SpokenTimePlan.companionID(parent: parent, offsetMinutes: 5, reserved: reserved)
        XCTAssertNotNil(companion)
        XCTAssertNotEqual(companion, parent)
        XCTAssertFalse(reserved.contains(companion!))
        let enabled = [parent, other]
        XCTAssertEqual(AlarmPresence.missing(enabled: enabled, present: [parent]), [other])
        XCTAssertEqual(AlarmPresence.missing(enabled: enabled, present: nil), enabled)
        XCTAssertEqual(
            AlarmScheduleHeal.ids(changed: [parent], missing: [parent, other]),
            [parent, other]
        )
    }

    func testOneFollowUpIsSixMinutesAfterTheFireAndAStopCancelsIt() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let fire = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 6, minute: 30))!
        XCTAssertEqual(RepeatFollowUp.date(afterFire: fire), fire.addingTimeInterval(6 * 60))
        XCTAssertEqual(RepeatFollowUp.ending(elapsed: 10, enteredCountdown: false), .userStopped)
        XCTAssertEqual(RepeatFollowUp.ending(elapsed: 10, enteredCountdown: true), .snoozed)
        XCTAssertEqual(RepeatFollowUp.ending(elapsed: 60, enteredCountdown: false), .timedOut)
        XCTAssertFalse(RepeatFollowUp.shouldScheduleAnother(.userStopped))
        XCTAssertTrue(RepeatFollowUp.shouldScheduleAnother(.timedOut))
        let alarm = Alarm(
            id: UUID(),
            schedule: .oneShot(fireAt: fire),
            label: "Once",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let before = fire.addingTimeInterval(-120)
        let pending = RepeatFollowUp.pending(alarm: alarm, suppressedUntil: nil, now: before, calendar: calendar)
        XCTAssertEqual(pending?.fire, fire.addingTimeInterval(6 * 60))
        let stopped = RepeatFollowUp.pending(
            alarm: alarm,
            suppressedUntil: fire.addingTimeInterval(7 * 60),
            now: fire.addingTimeInterval(30),
            calendar: calendar
        )
        XCTAssertNil(stopped)
        XCTAssertFalse(SpeakTimeOnStopIntent.openAppWhenRun)
        XCTAssertFalse(SpeechBufferGate.shouldFinish(frameCount: 0, heardAudio: false))
        XCTAssertTrue(SpeechBufferGate.shouldFinish(frameCount: 0, heardAudio: true))
        XCTAssertFalse(SpeechBufferGate.shouldFinish(frameCount: 400, heardAudio: false))
        let speaking = AlarmScheduleShape.decide(speakTime: true, snoozeEnabled: true, countdownLead: nil)
        XCTAssertTrue(speaking.hasCountdown, "Speaking the time must not strip the countdown build 69 scheduled.")
        XCTAssertTrue(speaking.includesPaused)
        XCTAssertTrue(speaking.schedulesEvenIfSpeechPaused)
        let noSnooze = AlarmScheduleShape.decide(speakTime: true, snoozeEnabled: false, countdownLead: nil)
        XCTAssertFalse(noSnooze.hasCountdown)
        XCTAssertFalse(noSnooze.includesPaused, "A paused screen without a countdown is the configuration AlarmKit rejects.")
        XCTAssertEqual(SpokenTimePlan.languageCode(preferredLocalizations: ["pl"]), "pl")
        XCTAssertEqual(
            SpokenTimePlan.currentPhrase(
                at: Date(timeIntervalSince1970: 1_764_500_000),
                languageCode: SpokenTimePlan.languageCode(preferredLocalizations: ["pl-PL"]),
                calendar: {
                    var calendar = Calendar(identifier: .gregorian)
                    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
                    return calendar
                }()
            ).hasPrefix("Jest "),
            true
        )
        XCTAssertEqual(
            AlarmKitSoundGuard.afterPreparation(.failure(CocoaError(.fileWriteUnknown)), catalogName: "classic.wav"),
            "classic.wav"
        )
        XCTAssertEqual(
            AlarmKitSoundGuard.filename(
                override: "bounded-classic.caf",
                fallback: "classic.wav",
                byteCount: 28_800_068,
                duration: 900
            ),
            "classic.wav"
        )
        XCTAssertEqual(
            AlarmKitSoundGuard.filename(override: nil, fallback: "classic.wav", byteCount: nil, duration: nil),
            "classic.wav"
        )
        XCTAssertEqual(RingBoundSound.audibleSeconds, 60)
        XCTAssertEqual(RingBoundSound.systemCapSeconds, 900)
        XCTAssertGreaterThan(RingBoundSound.silenceSeconds, RepeatFollowUp.laterMinutes * 60)
        XCTAssertEqual(PersonalCloudRecord.type, "WMRoot")
        XCTAssertEqual(PersonalCloudRecord.field, "grantJSON")
        XCTAssertEqual(PersonalCloudRecord.name, "personal-library")
        XCTAssertFalse(PersonalCloudRecord.name.hasPrefix("grant-"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bounded-test-\(UUID().uuidString).caf")
        let tone: [Int16] = [1000, -1000, 500, -500]
        try CAFLinearPCM.write(tone: tone, toneFrames: 8, silenceFrames: 4, sampleRate: 16_000, to: url)
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.prefix(4), Data([0x63, 0x61, 0x66, 0x66]))
        XCTAssertEqual(data.count, CAFLinearPCM.headerBytes + 12 * 2)
        try? FileManager.default.removeItem(at: url)
    }

    func testSwitchingOffAMissingSentAlarmDoesNotThrowAndOnRecreatesIt() throws {
        let owner = Participant(id: UUID(), displayName: "Maja")
        let friend = Participant(id: UUID(), displayName: "Ola")
        var center = PermissionCenter()
        let created = center.createInvite(owner: owner, now: .now, code: "TOGL1234", secret: "s")
        let grant = try center.accept(code: created.inviteCode, grantee: friend, now: .now)
        let alarm = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 7, minute: 0, repeatDays: [.monday]),
            label: "Morning",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: false,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let off = RemoteAlarmCommand(
            id: UUID(),
            grantID: grant.id,
            senderID: friend.id,
            recipientID: owner.id,
            action: .setEnabled,
            createdAt: .now,
            alarm: alarm,
            alarmID: alarm.id,
            enabled: false
        )
        var library = AlarmLibrary()
        try RemoteCommandApplier.apply(command: off, grant: grant, library: &library)
        XCTAssertTrue(library.alarms.isEmpty)
        var on = off
        on.id = UUID()
        on.enabled = true
        on.alarm?.isEnabled = true
        try RemoteCommandApplier.apply(command: on, grant: grant, library: &library)
        XCTAssertEqual(library.alarms.first?.isEnabled, true)
        XCTAssertEqual(library.alarms.first?.id, alarm.id)
    }

    func testADisabledAlarmCancelsOrphanedFiveMinuteRepeats() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 6, minute: 32))!
        let parent = UUID()
        let repeatID = SpokenTimePlan.alarmID(parent: parent, offsetMinutes: 5)
        let stillOn = UUID()
        var disabled = Alarm(
            id: parent,
            schedule: .wallClock(hour: 6, minute: 30, repeatDays: [.monday, .tuesday, .wednesday, .thursday, .friday]),
            label: "Work",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: false,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let keepOff = AlarmKitRoster.keep(
            alarms: [disabled],
            extras: [stillOn],
            suppressedUntil: [:],
            includeRepeats: true,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(keepOff, [stillOn])
        let present: Set<UUID> = [parent, repeatID, stillOn, UUID()]
        let orphans = AlarmKitRoster.unexpected(present: present, keep: keepOff)
        XCTAssertTrue(orphans.contains(parent))
        XCTAssertTrue(orphans.contains(repeatID))
        XCTAssertFalse(orphans.contains(stillOn))

        disabled.isEnabled = true
        let keepOn = AlarmKitRoster.keep(
            alarms: [disabled],
            extras: [],
            suppressedUntil: [:],
            includeRepeats: false,
            now: now,
            calendar: calendar
        )
        XCTAssertTrue(keepOn.contains(parent))
        XCTAssertFalse(keepOn.contains(RepeatFollowUp.id(parent: parent)))
        XCTAssertFalse(keepOn.contains(repeatID))
        let followUp = RepeatFollowUp.id(parent: parent)
        let presentOn: Set<UUID> = [parent, followUp, repeatID]
        let stillThere = AlarmKitRoster.unexpected(present: presentOn, keep: keepOn)
        XCTAssertTrue(stillThere.contains(followUp))
        XCTAssertTrue(stillThere.contains(repeatID))
        XCTAssertFalse(stillThere.contains(parent))

        let until = now.addingTimeInterval(50 * 60)
        let suppressed = AlarmKitRoster.keep(
            alarms: [disabled],
            extras: [],
            suppressedUntil: [parent: until],
            includeRepeats: true,
            now: now,
            calendar: calendar
        )
        XCTAssertTrue(suppressed.contains(parent))
        XCTAssertFalse(suppressed.contains(repeatID))
        XCTAssertEqual(AlarmKitRoster.chainIDs(parent: parent).count, SpokenTimePlan.repeatCount - 1)
    }

    func testAResendSurvivesAStaleGrantSaveAndRingsAgain() throws {
        let sender = Participant(id: UUID(), displayName: "Mateusz")
        let akhi = Participant(id: UUID(), displayName: "Akhi")
        let grant = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/abc",
            secret: "s",
            owner: sender,
            grantee: akhi,
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "root",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_me"
        )
        let alarmID = UUID()
        let firstID = UUID()
        let revisedID = UUID()
        let past = Date(timeIntervalSince1970: 1_700_000_000)
        let future = Date(timeIntervalSince1970: 1_800_000_000)
        let original = RemoteAlarmCommand(
            id: firstID,
            grantID: grant.id,
            senderID: sender.id,
            recipientID: akhi.id,
            action: .upsert,
            createdAt: past,
            alarm: Alarm(
                id: alarmID,
                schedule: .wallClock(hour: 7, minute: 0, repeatDays: []),
                label: "Alarm",
                soundID: "classic",
                snoozeEnabled: true,
                snoozeMinutes: 9,
                isEnabled: true,
                groupID: nil,
                songLink: nil,
                firesOnceAt: past,
                origin: .local,
                resumeWhenGroupEnables: nil
            ),
            alarmID: alarmID,
            enabled: true
        )
        var revisedAlarm = original.alarm!
        revisedAlarm.schedule = .wallClock(hour: 12, minute: 40, repeatDays: [])
        revisedAlarm.firesOnceAt = future
        let revised = RemoteAlarmCommand(
            id: revisedID,
            grantID: grant.id,
            senderID: sender.id,
            recipientID: akhi.id,
            action: .upsert,
            createdAt: future,
            alarm: revisedAlarm,
            alarmID: alarmID,
            enabled: true
        )
        let staleSave = CommandJournal.merging([original], with: [original])
        let kept = CommandJournal.merging(staleSave, with: [original, revised])
        XCTAssertEqual(kept.map(\.id), [firstID, revisedID])
        XCTAssertEqual(CommandJournal.merging([original, revised], with: [original]).map(\.id), [firstID, revisedID])

        var client = grant
        client.deliveredCommandIDs = nil
        var server = grant
        server.deliveredCommandIDs = [firstID]
        let mergedGrant = GrantWriteMerge.merging(client: client, server: server)
        XCTAssertEqual(Set(mergedGrant.deliveredCommandIDs ?? []), [firstID])

        let decision = RemoteCommandGate.partition(
            commands: [original, revised],
            applied: [firstID],
            sealExisting: false
        )
        XCTAssertEqual(decision.apply.map(\.id), [revisedID])
        var library = AlarmLibrary()
        try RemoteCommandApplier.apply(command: revised, grant: grant, library: &library)
        XCTAssertEqual(library.alarm(alarmID)?.schedule.hour, 12)
        XCTAssertEqual(library.alarm(alarmID)?.schedule.minute, 40)
        XCTAssertEqual(library.alarm(alarmID)?.firesOnceAt, future)
        XCTAssertEqual(library.alarm(alarmID)?.isEnabled, true)

        let tracking = WakeTracking(
            alarmID: alarmID,
            commandID: firstID,
            senderID: sender.id,
            firedAt: past,
            snoozeCount: 0,
            dismissedAt: past,
            reported: .asleep
        )
        XCTAssertTrue(WakeTrackingReset.removingSuperseded(alarmID: alarmID, commandID: revisedID, from: [tracking]).isEmpty)

        var sent = SentAlarm(
            alarm: original.alarm!,
            recipientID: akhi.id,
            recipientName: "Akhi",
            sentAt: past,
            commandID: firstID,
            wakeStatus: .asleep,
            wakeStatusAt: past,
            latestCommandID: firstID,
            acknowledgedCommandID: firstID
        )
        sent = SentRevision.applying(revised, alarm: revisedAlarm, to: sent)
        XCTAssertNil(sent.wakeStatus)
        XCTAssertNil(sent.acknowledgedCommandID)
        XCTAssertEqual(sent.latestCommandID, revisedID)
        let oldReport = WakeReport(
            id: UUID(),
            commandID: firstID,
            alarmID: alarmID,
            reporterID: akhi.id,
            reporterName: "Akhi",
            status: .asleep,
            at: past
        )
        XCTAssertTrue(WakeStatusApply.changes(reports: [oldReport], sent: [sent]) { _ in "Akhi" }.isEmpty)
    }

    func testSentAlarmRowFitsOnTwoLines() {
        XCTAssertEqual(
            SentAlarmRowText.detail(label: "Alarm", when: "wt., 1 gru", recipient: "dla Akhi"),
            "Alarm · wt., 1 gru · dla Akhi"
        )
        XCTAssertEqual(
            SentAlarmRowText.status(delivery: "Czeka na dostarczenie", wake: "Jeszcze śpi"),
            "Czeka na dostarczenie · Jeszcze śpi"
        )
        XCTAssertNil(SentAlarmRowText.status(delivery: nil, wake: "   "))
        XCTAssertEqual(SentAlarmRowText.status(delivery: "Waiting", wake: nil), "Waiting")
    }

    func testWhatsNewAppearsOnlyAfterTheBuildChanges() {
        let name = "wakito.tests.release-notes"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        XCTAssertFalse(ReleaseNotesPrompt.shouldShow(currentBuild: "22", defaults: defaults))
        ReleaseNotesPrompt.markSeen(currentBuild: "22", defaults: defaults)
        XCTAssertFalse(ReleaseNotesPrompt.shouldShow(currentBuild: "22", defaults: defaults))
        XCTAssertTrue(ReleaseNotesPrompt.shouldShow(currentBuild: "23", defaults: defaults))
    }
}

final class VoiceClipPolicyTests: XCTestCase {
    func testAVoiceClipStopsAtTwentySeconds() {
        XCTAssertEqual(VoiceClipPolicy.clamped(0), 0)
        XCTAssertEqual(VoiceClipPolicy.clamped(12), 12)
        XCTAssertEqual(VoiceClipPolicy.clamped(20), 20)
        XCTAssertEqual(VoiceClipPolicy.clamped(45), 20)
        XCTAssertEqual(VoiceClipPolicy.clamped(.nan), 0)
    }

    func testAMissingVoiceFileFallsBackToTheDefaultSound() {
        XCTAssertEqual(VoiceClipPolicy.soundID(installed: true, voiceID: "voice-1"), "voice-1")
        XCTAssertEqual(VoiceClipPolicy.soundID(installed: false, voiceID: "voice-1"), SoundCatalog.defaultID)
        XCTAssertEqual(VoiceClipPolicy.soundID(installed: true, voiceID: nil), SoundCatalog.defaultID)
        XCTAssertEqual(VoiceClipPolicy.soundID(installed: true, voiceID: ""), SoundCatalog.defaultID)
    }

    func testAVoicePathStaysARelativeFilenameInsideTheAppContainer() throws {
        XCTAssertEqual(VoiceFiles.relativeFilename(soundID: "voice-abc"), "voice-abc.m4a")
        XCTAssertFalse(VoiceFiles.relativeFilename(soundID: "/tmp/voice-abc.m4a").contains("/"))
        XCTAssertEqual(VoiceFiles.ringingFilename(stored: "voice-abc.m4a"), "voice-abc.caf")
        XCTAssertEqual(VoiceFiles.ringingFilename(stored: "clip.caf"), "clip.caf")
        let directory = URL(fileURLWithPath: "/tmp/WakeMeUpSounds", isDirectory: true)
        let resolved = VoiceFiles.url(
            relativeFilename: "/var/mobile/Containers/Data/Application/tmp/voice-x.m4a",
            in: directory
        )
        XCTAssertEqual(resolved.lastPathComponent, "voice-x.m4a")
        XCTAssertEqual(
            resolved.deletingLastPathComponent().standardizedFileURL.path,
            directory.standardizedFileURL.path
        )
        XCTAssertEqual(VoiceRecordingFormat.fileExtension, "m4a")
        XCTAssertEqual(VoiceRecordingFormat.settings()[AVFormatIDKey] as? Int, Int(kAudioFormatMPEG4AAC))
        let recording = VoiceAudioRoute.recording()
        XCTAssertEqual(recording.category, .playAndRecord)
        XCTAssertTrue(recording.options.contains(.defaultToSpeaker))
        let preview = VoiceAudioRoute.preview()
        XCTAssertEqual(preview.category, .playback)
        XCTAssertTrue(preview.options.contains(.defaultToSpeaker))
        XCTAssertEqual(VoiceClipPolicy.clock(0), "0:00")
        XCTAssertEqual(VoiceClipPolicy.clock(12.8), "0:12")
        XCTAssertEqual(VoiceClipPolicy.clock(20), "0:20")
        XCTAssertEqual(VoiceClipPolicy.clock(65), "0:20")
        XCTAssertEqual(MicrophoneAccess.map(.granted), .granted)
        XCTAssertEqual(MicrophoneAccess.map(.denied), .denied)
        XCTAssertEqual(MicrophoneAccess.map(.undetermined), .undetermined)
    }

    func testInstallingAVoiceKeepsAACAndWritesTheAlarmCAF() throws {
        let directory = try SoundFiles.librarySoundsDirectory()
        let source = directory.appendingPathComponent("src-\(UUID().uuidString).m4a")
        try M4AFixture.write(to: source, seconds: 0.3)
        defer { try? FileManager.default.removeItem(at: source) }
        let id = "voice-\(UUID().uuidString)"
        let sound = try VoiceFiles.install(from: source, soundID: id)
        defer { VoiceFiles.remove(relativeFilename: sound.filename) }
        XCTAssertEqual(sound.filename, "\(id).m4a")
        XCTAssertFalse(sound.filename.contains("/"))
        let stored = VoiceFiles.url(relativeFilename: sound.filename, in: directory)
        XCTAssertTrue(VoiceFileCheck.isStoredAAC(stored))
        XCTAssertGreaterThan(VoiceFileCheck.byteCount(at: stored), 0)
        let ringingName = VoiceFiles.ringingFilename(stored: sound.filename)
        let ringing = directory.appendingPathComponent(ringingName)
        XCTAssertGreaterThan(VoiceFileCheck.byteCount(at: ringing), 0)
        XCTAssertEqual(ringing.pathExtension, "caf")
        XCTAssertEqual(SoundFiles.alarmKitName(for: id, customSounds: [sound]), ringingName)
        XCTAssertEqual(SoundFiles.notificationName(for: id, customSounds: [sound]), ringingName)
        XCTAssertEqual(SoundFiles.previewURL(for: id, customSounds: [sound])?.lastPathComponent, sound.filename)
        let replayed = try AVAudioFile(forReading: stored)
        XCTAssertGreaterThan(replayed.length, 0)
    }
}

final class RemoteCommandGateTests: XCTestCase {
    func testCommandsAlreadyOnTheShareAreSealedWhenTheConnectionStarts() {
        let old = command(action: .triggerNow)
        let applied: Set<UUID> = []
        let sealed = RemoteCommandGate.partition(commands: [old], applied: applied, sealExisting: true)
        XCTAssertTrue(sealed.apply.isEmpty)
        XCTAssertEqual(sealed.seal, [old.id])
        let later = command(action: .upsert)
        let next = RemoteCommandGate.partition(commands: [old, later], applied: Set(sealed.seal), sealExisting: false)
        XCTAssertEqual(next.apply.map(\.id), [later.id])
        XCTAssertTrue(next.seal.isEmpty)
    }

    private func command(action: RemoteAction) -> RemoteAlarmCommand {
        RemoteAlarmCommand(
            id: UUID(),
            grantID: UUID(),
            senderID: UUID(),
            recipientID: UUID(),
            action: action,
            createdAt: .now,
            alarm: nil,
            alarmID: nil,
            enabled: nil
        )
    }
}

final class ContactRosterTests: XCTestCase {
    func testOneMutualConnectionIsASingleContact() {
        let me = UUID()
        let them = UUID()
        var hosted = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/out",
            secret: "s",
            owner: Participant(id: me, displayName: "Me"),
            grantee: Participant(id: them, displayName: "Aleksandra"),
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "a",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_me"
        )
        hosted.inviteeName = "Ola"
        let wake = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/back",
            secret: "s2",
            owner: Participant(id: them, displayName: "Aleksandra"),
            grantee: Participant(id: me, displayName: "Me"),
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "b",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_them"
        )
        let contacts = ContactRoster.contacts(profileID: me, grants: [hosted, wake])
        XCTAssertEqual(contacts.count, 1)
        XCTAssertEqual(contacts[0].name, "Ola")
        XCTAssertEqual(contacts[0].wakeGrantID, wake.id)
        XCTAssertEqual(contacts[0].hostedGrantID, hosted.id)
        XCTAssertFalse(contacts[0].isPending)
        XCTAssertEqual(contacts[0].memberID, them)
    }

    func testAPendingReturnShareDoesNotDuplicateAConnectedPerson() {
        let me = UUID()
        let them = UUID()
        let acceptedID = UUID()
        let accepted = ShareGrant(
            id: acceptedID,
            inviteCode: "https://www.icloud.com/share/theirs",
            secret: "s",
            owner: Participant(id: them, displayName: "Mateusz"),
            grantee: Participant(id: me, displayName: "Akhi"),
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "grant-accepted",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_76b4ce4cbc5b09999462b2f690a9b48a"
        )
        var reciprocal = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/mine",
            secret: "s2",
            owner: Participant(id: me, displayName: "Akhi"),
            grantee: nil,
            state: .pending,
            createdAt: .now,
            cloudKitRootRecordName: "grant-8CFDCC36-07B5-4392-9CC6-2F21EFFC7B48",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_mine"
        )
        reciprocal.reciprocal = true
        reciprocal.reciprocalForGrantID = acceptedID
        let contacts = ContactRoster.contacts(profileID: me, grants: [accepted, reciprocal])
        XCTAssertEqual(contacts.count, 1)
        XCTAssertFalse(contacts[0].isPending)
        XCTAssertEqual(contacts[0].wakeGrantID, acceptedID)
        XCTAssertEqual(contacts[0].hostedGrantID, reciprocal.id)
        XCTAssertEqual(contacts[0].memberID, them)
        XCTAssertTrue(ContactActionPolicy.canWake(contacts[0]))
        XCTAssertTrue(ContactActionPolicy.canAddToGroup(contacts[0]))
        XCTAssertTrue(GroupButtonPolicy.canAddGroup(contactCount: contacts.count))
        XCTAssertFalse(GroupButtonPolicy.canAddGroup(contactCount: 0))
        XCTAssertFalse(
            MutualInvite.shouldCreateReturnShare(accepted: accepted, profileID: me, existing: [accepted, reciprocal])
        )
        XCTAssertTrue(
            MutualInvite.shouldCreateReturnShare(accepted: accepted, profileID: me, existing: [accepted])
        )
        XCTAssertEqual(
            ContactActionPolicy.route(for: contacts[0], grants: [accepted, reciprocal]),
            .theirZone(acceptedID)
        )
        XCTAssertNil(ShareLinkingStatus.afterStep(previous: nil))
        XCTAssertEqual(ShareLinkingStatus.afterStep(previous: "Accepting…"), "Accepting…")
    }

    func testAnAcceptedInviteCanWakeWithoutTheReturnShare() {
        let me = UUID()
        let akhi = UUID()
        var hosted = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/mine",
            secret: "s",
            owner: Participant(id: me, displayName: "Mateusz"),
            grantee: Participant(id: akhi, displayName: "Akhi"),
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "grant-hosted",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_me"
        )
        hosted.inviteeName = "Akhi"
        let contacts = ContactRoster.contacts(profileID: me, grants: [hosted])
        XCTAssertEqual(contacts.count, 1)
        XCTAssertEqual(contacts[0].name, "Akhi")
        XCTAssertNil(contacts[0].wakeGrantID)
        XCTAssertFalse(contacts[0].isPending)
        XCTAssertEqual(ContactActionPolicy.route(for: contacts[0], grants: [hosted]), .myZone(hosted.id))
        XCTAssertNil(ContactActionPolicy.block(
            contact: contacts[0],
            grants: [hosted],
            paused: false,
            unreachableGrantIDs: []
        ))
        XCTAssertTrue(ContactActionPolicy.canAddToGroup(contacts[0]))
        XCTAssertEqual(ContactActionPolicy.block(
            contact: contacts[0],
            grants: [hosted],
            paused: true,
            unreachableGrantIDs: []
        ), .paused)
        XCTAssertEqual(ContactActionPolicy.block(
            contact: contacts[0],
            grants: [hosted],
            paused: false,
            unreachableGrantIDs: [hosted.id]
        ), .unreachable)

        var waiting = hosted
        waiting.grantee = nil
        waiting.state = .pending
        let pendingContacts = ContactRoster.contacts(profileID: me, grants: [waiting])
        XCTAssertEqual(ContactActionPolicy.block(
            contact: pendingContacts[0],
            grants: [waiting],
            paused: false,
            unreachableGrantIDs: []
        ), .waitingForAcceptance)
        XCTAssertEqual(
            ContactActionPolicy.message(.waitingForAcceptance, name: "Akhi"),
            String(localized: "sharing.tile.pending")
        )
        XCTAssertEqual(
            ContactActionPolicy.message(.unreachable, name: "Akhi"),
            String(localized: "sharing.tile.offline")
        )
        XCTAssertTrue(ContactActionPolicy.message(.paused, name: "Akhi").contains("Akhi"))
    }

    func testAddingAkhiToAGroupShowsTheNameWithoutAReturnShare() {
        let me = UUID()
        let akhi = UUID()
        var hosted = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/mine",
            secret: "s",
            owner: Participant(id: me, displayName: "Mateusz"),
            grantee: Participant(id: akhi, displayName: "Akhi"),
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "grant-hosted",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_me"
        )
        hosted.inviteeName = "Akhi"
        let contacts = ContactRoster.contacts(profileID: me, grants: [hosted])
        let groupID = UUID()
        let family = FriendGroup(id: groupID, name: "Rodzina", memberIDs: [])
        let updated = FriendGroupMembership.inserted(akhi, into: [family], groupID: groupID)
        XCTAssertEqual(updated?.first?.memberIDs, [akhi])
        XCTAssertEqual(FriendGroupMembership.names(memberIDs: [akhi], contacts: contacts), ["Akhi"])
        XCTAssertNil(FriendGroupMembership.inserted(akhi, into: [family], groupID: UUID()))
        XCTAssertEqual(
            ContactActionPolicy.route(for: contacts[0], grants: [hosted])?.grantID,
            hosted.id
        )
    }
}

final class AlarmNoteTests: XCTestCase {
    func testANoteIsTrimmedTo140CharactersAndBlankBecomesNil() {
        XCTAssertNil(AlarmNote.cleaned("   "))
        XCTAssertEqual(AlarmNote.cleaned("  Bring the keys  "), "Bring the keys")
        let long = String(repeating: "a", count: 1800)
        XCTAssertEqual(AlarmNote.cleaned(long)?.count, 1000)
    }
}

final class SoundPreviewPolicyTests: XCTestCase {
    func testPreviewStaysWithinTenSeconds() {
        XCTAssertEqual(SoundPreviewPolicy.length(fileDuration: 12, requested: nil), 10)
        XCTAssertEqual(SoundPreviewPolicy.length(fileDuration: 4, requested: nil), 4)
        XCTAssertEqual(SoundPreviewPolicy.length(fileDuration: 40, requested: 20), 10)
        XCTAssertEqual(SoundPreviewPolicy.length(fileDuration: 40, requested: 3), 3)
        XCTAssertEqual(SoundPreviewPolicy.length(fileDuration: 8, requested: 0), 0)
    }
}

private final class MemoryStringStore: StringKeyValueStore {
    var values: [String: String] = [:]

    func string(forKey key: String) -> String? {
        values[key]
    }

    func setString(_ value: String, forKey key: String) {
        values[key] = value
    }
}

final class OwnNamePersistenceTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "wakito.tests.own-name.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testNameSurvivesANewStoreAndAnEmptyWrite() {
        let cloud = MemoryStringStore()
        let store = OwnNameStore(local: UserDefaultsStringStore(defaults: defaults), cloud: cloud)
        store.save("Mateusz")
        store.save("")
        store.save("   ")
        XCTAssertEqual(store.load(), "Mateusz")
        XCTAssertEqual(defaults.string(forKey: OwnNameStore.key), "Mateusz")

        let reopened = OwnNameStore(local: UserDefaultsStringStore(defaults: defaults), cloud: MemoryStringStore())
        XCTAssertEqual(reopened.load(), "Mateusz")
    }

    func testEmptyCloudValueDoesNotClearTheSavedName() {
        let defaultsStore = UserDefaultsStringStore(defaults: defaults)
        let cloud = MemoryStringStore()
        cloud.setString("Ola", forKey: OwnNameStore.key)
        let store = OwnNameStore(local: defaultsStore, cloud: cloud)
        XCTAssertEqual(store.load(), "Ola")
        XCTAssertEqual(defaults.string(forKey: OwnNameStore.key), "Ola")

        cloud.setString("", forKey: OwnNameStore.key)
        XCTAssertEqual(store.load(), "Ola")
        XCTAssertEqual(defaults.string(forKey: OwnNameStore.key), "Ola")
    }

    func testSavedNameWinsOverADifferentCloudName() {
        defaults.set("Mateusz", forKey: OwnNameStore.key)
        let cloud = MemoryStringStore()
        cloud.setString("Someone", forKey: OwnNameStore.key)
        let store = OwnNameStore(local: UserDefaultsStringStore(defaults: defaults), cloud: cloud)
        XCTAssertEqual(store.load(), "Mateusz")
        XCTAssertEqual(cloud.string(forKey: OwnNameStore.key), "Someone")
    }

    func testEmptyFetchedNameDoesNotClearTheStoredLabel() {
        let owner = Participant(id: UUID(), displayName: "Mateusz")
        var local = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/abc",
            secret: "s",
            owner: owner,
            grantee: Participant(id: UUID(), displayName: "Aleksandra"),
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "grant",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "__defaultOwner__"
        )
        local.inviteeName = "Ola"
        var fetched = local
        fetched.inviteeName = " "
        fetched.owner.displayName = ""
        fetched.grantee?.displayName = ""
        let merged = GrantRefreshMerge.merging(fetched, with: local)
        XCTAssertEqual(merged.inviteeName, "Ola")
        let kept = GrantRefreshMerge.applyingOwnName("", to: merged, profileID: owner.id)
        XCTAssertEqual(kept.owner.displayName, "")
        let restored = GrantRefreshMerge.applyingOwnName("Mateusz", to: kept, profileID: owner.id)
        XCTAssertEqual(restored.owner.displayName, "Mateusz")
        XCTAssertEqual(restored.grantee?.displayName, "")
    }
}

final class MutualInviteTests: XCTestCase {
    func testInviterKeepsTheTypedNameWhilePendingAndAfterBothDirections() {
        let owner = Participant(id: UUID(), displayName: "Mateusz")
        let friend = Participant(id: UUID(), displayName: "Aleksandra")
        var outgoing = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/out",
            secret: "s",
            owner: owner,
            grantee: nil,
            state: .pending,
            createdAt: .now,
            cloudKitRootRecordName: "grant-a",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_owner"
        )
        outgoing.inviteeName = "Ola"
        XCTAssertEqual(
            PersonName.listLabel(for: outgoing, profileID: owner.id, grants: [outgoing], generic: "Someone"),
            "Ola"
        )

        outgoing.grantee = friend
        outgoing.state = .active
        var returning = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/back",
            secret: "s2",
            owner: friend,
            grantee: owner,
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "grant-b",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_friend"
        )
        returning.reciprocal = true
        returning.reciprocalForGrantID = outgoing.id
        returning.inviteeName = "Old label"
        outgoing.returnInviteURL = returning.inviteCode
        let grants = [outgoing, returning]

        XCTAssertEqual(ShareRoster.canSetAlarmsHere(profileID: owner.id, grants: grants).count, 1)
        XCTAssertEqual(ShareRoster.phonesICanSet(profileID: owner.id, grants: grants).count, 1)
        XCTAssertEqual(ShareRoster.canSetAlarmsHere(profileID: friend.id, grants: grants).count, 1)
        XCTAssertEqual(ShareRoster.phonesICanSet(profileID: friend.id, grants: grants).count, 1)
        XCTAssertEqual(
            PersonName.listLabel(for: returning, profileID: owner.id, grants: grants, generic: "Someone"),
            "Ola"
        )
        XCTAssertEqual(
            PersonName.listLabel(for: outgoing, profileID: friend.id, grants: grants, generic: "Someone"),
            "Mateusz"
        )
        XCTAssertEqual(
            PersonName.listLabel(for: returning, profileID: friend.id, grants: grants, generic: "Someone"),
            "Mateusz"
        )
    }

    func testOwnNameBeatsICloudAndTheTypedInviteeNameStaysTheSenderFallback() {
        XCTAssertEqual(PersonName.ownName(entered: "Mateusz", cloud: "iCloud Mateusz"), "Mateusz")
        XCTAssertEqual(PersonName.ownName(entered: " ", cloud: "iCloud Mateusz"), "iCloud Mateusz")
        XCTAssertNil(PersonName.ownName(entered: "", cloud: nil))

        let grant = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/out",
            secret: "s",
            owner: Participant(id: UUID(), displayName: "Mateusz"),
            grantee: Participant(id: UUID(), displayName: "Aleksandra"),
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "grant",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_owner",
            inviteeName: "Ola"
        )
        let mateuszID = grant.owner.id
        let akhilaID = grant.grantee?.id ?? UUID()
        let fromOwner = RemoteAlarmCommand(
            id: UUID(),
            grantID: grant.id,
            senderID: mateuszID,
            recipientID: akhilaID,
            action: .upsert,
            createdAt: .now,
            alarm: nil,
            alarmID: nil,
            enabled: true,
            senderName: "Mateusz"
        )
        XCTAssertEqual(PersonName.senderName(command: fromOwner, grant: grant), "Mateusz")
        var legacyOwner = fromOwner
        legacyOwner.senderName = nil
        XCTAssertEqual(PersonName.senderName(command: legacyOwner, grant: grant), "Mateusz")
        var fromGrantee = fromOwner
        fromGrantee.senderID = akhilaID
        fromGrantee.recipientID = mateuszID
        fromGrantee.senderName = nil
        XCTAssertEqual(PersonName.senderName(command: fromGrantee, grant: grant), "Aleksandra")
        var unnamed = grant
        unnamed.grantee?.displayName = " "
        XCTAssertEqual(PersonName.senderName(command: fromGrantee, grant: unnamed), "Ola")
        let returning = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/back",
            secret: "s",
            owner: grant.grantee ?? Participant(id: akhilaID, displayName: "Akhila"),
            grantee: grant.owner,
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "grant-back",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_akhila"
        )
        var mateuszOnHerShare = fromOwner
        mateuszOnHerShare.senderName = nil
        XCTAssertEqual(PersonName.senderName(command: mateuszOnHerShare, grant: returning), "Mateusz")
        XCTAssertNil(RemoteAlarmNotice.banner(action: .upsert))
    }

    func testOneAcceptanceCreatesTheReturnShareAndTheInviterAcceptsItOnce() {
        let owner = Participant(id: UUID(), displayName: "A")
        let friend = Participant(id: UUID(), displayName: "B")
        var accepted = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/out",
            secret: "s",
            owner: owner,
            grantee: friend,
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "grant-a",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_a"
        )
        XCTAssertTrue(MutualInvite.shouldCreateReturnShare(accepted: accepted, profileID: friend.id, existing: [accepted]))
        XCTAssertFalse(MutualInvite.shouldCreateReturnShare(accepted: accepted, profileID: owner.id, existing: [accepted]))

        var back = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/back",
            secret: "s2",
            owner: friend,
            grantee: nil,
            state: .pending,
            createdAt: .now,
            cloudKitRootRecordName: "grant-b",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_b"
        )
        back.reciprocal = true
        back.reciprocalForGrantID = accepted.id
        XCTAssertFalse(MutualInvite.shouldCreateReturnShare(accepted: accepted, profileID: friend.id, existing: [accepted, back]))

        accepted.returnInviteURL = back.inviteCode
        let url = MutualInvite.returnURLToAccept(in: [accepted], profileID: owner.id)
        XCTAssertEqual(url?.absoluteString, back.inviteCode)
        back.grantee = owner
        back.state = .active
        XCTAssertNil(MutualInvite.returnURLToAccept(in: [accepted, back], profileID: owner.id))
        XCTAssertFalse(MutualInvite.shouldCreateReturnShare(accepted: back, profileID: owner.id, existing: [accepted, back]))
    }

    func testJoiningDoesNotLookLikeAnAlarm() {
        let owner = Participant(id: UUID(), displayName: "A")
        var pending = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/out",
            secret: "s",
            owner: owner,
            grantee: nil,
            state: .pending,
            createdAt: .now,
            cloudKitRootRecordName: "grant",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_a",
            inviteeName: "Ola"
        )
        var active = pending
        active.state = .active
        active.grantee = Participant(id: UUID(), displayName: "Aleksandra")
        XCTAssertEqual(ShareChangeNotice.joinedName(previous: pending, updated: active), "Ola")
        XCTAssertNil(ShareChangeNotice.joinedName(previous: active, updated: active))
    }

    func testOldGrantJSONDecodesWithoutTheNewFields() throws {
        let json = """
        {"id":"11111111-1111-1111-1111-111111111111","inviteCode":"https://www.icloud.com/share/abc","secret":"s","owner":{"id":"22222222-2222-2222-2222-222222222222","displayName":"A"},"state":"pending","createdAt":"2026-11-20T12:00:00Z"}
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let grant = try decoder.decode(ShareGrant.self, from: json)
        XCTAssertEqual(grant.owner.displayName, "A")
        XCTAssertNil(grant.inviteeName)
        XCTAssertNil(grant.returnInviteURL)
        XCTAssertNil(grant.reciprocal)
        XCTAssertNil(grant.reciprocalForGrantID)
        XCTAssertNil(grant.wakeReports)
    }

    func testAnExistingVideoRecordIsUpdatedAndTheConflictIsHidden() throws {
        let zone = CKRecordZone.ID(zoneName: "WakeMeUp", ownerName: CKCurrentUserDefaultName)
        let name = "video-46FF5333-2F8C-4879-BE34-3238A08D2A7B"
        let id = CKRecord.ID(recordName: name, zoneID: zone)
        let server = CKRecord(recordType: VideoAssetField.recordType, recordID: id)
        server["grantJSON"] = "keep" as NSString
        let chosen = ExistingRecordSave.record(existing: server, recordType: VideoAssetField.recordType, recordID: id)
        XCTAssertTrue(chosen === server)
        let fresh = ExistingRecordSave.record(existing: nil, recordType: VideoAssetField.recordType, recordID: id)
        XCTAssertNil(fresh.recordChangeTag)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mov")
        let replacement = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mov")
        let voiceFile = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).m4a")
        try Data([0x00, 0x01]).write(to: file)
        try Data([0x02]).write(to: replacement)
        try Data([0x03]).write(to: voiceFile)
        let parent = CKRecord.ID(recordName: "grant-1", zoneID: zone)
        ExistingRecordSave.apply(assetKey: VideoAssetField.key, asset: CKAsset(fileURL: file), parent: parent, to: chosen)
        XCTAssertNotNil(VideoAssetField.asset(from: chosen))
        XCTAssertEqual(chosen["grantJSON"] as? NSString, "keep" as NSString)
        XCTAssertEqual(chosen.parent?.recordID.recordName, parent.recordName)
        ExistingRecordSave.apply(
            assetKey: VideoAssetField.key,
            asset: CKAsset(fileURL: replacement),
            parent: CKRecord.ID(recordName: "other", zoneID: zone),
            to: chosen
        )
        XCTAssertEqual(chosen.parent?.recordID.recordName, parent.recordName)
        let conflict = CKError(.serverRecordChanged, userInfo: [CKRecordChangedErrorServerRecordKey: server])
        XCTAssertTrue(ExistingRecordSave.isConflict(conflict))
        XCTAssertFalse(ExistingRecordSave.shouldSurface(conflict))
        XCTAssertTrue(ExistingRecordSave.serverRecord(in: conflict) === server)
        XCTAssertNil(CloudKitErrorText.alertMessage(for: conflict, context: .sendingAlarm))
        XCTAssertNil(CloudKitErrorText.alertMessage(for: conflict, context: .creatingInvite))
        XCTAssertNil(CloudKitErrorText.userFacingDetail(for: conflict))
        XCTAssertNotNil(CloudKitErrorText.alertMessage(for: CKError(.networkUnavailable), context: .sendingAlarm))
        let partial = CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [id: conflict]])
        XCTAssertTrue(ExistingRecordSave.isConflict(partial))
        XCTAssertTrue(ExistingRecordSave.serverRecord(in: partial) === server)
        XCTAssertEqual(ExistingRecordSave.policy, .changedKeys)
        XCTAssertTrue(GrantConflictRetry.shouldRetry(attempt: 1))
        XCTAssertTrue(GrantConflictRetry.shouldRetry(attempt: 2))
        XCTAssertFalse(GrantConflictRetry.shouldRetry(attempt: GrantConflictRetry.limit))
        let voice = ExistingRecordSave.record(
            existing: nil,
            recordType: VoiceAssetField.recordType,
            recordID: CKRecord.ID(recordName: "voice-1", zoneID: zone)
        )
        ExistingRecordSave.apply(assetKey: VoiceAssetField.key, asset: CKAsset(fileURL: voiceFile), parent: nil, to: voice)
        XCTAssertNotNil(VoiceAssetField.asset(from: voice))
        XCTAssertEqual(voice.recordType, VideoAssetField.recordType)
        let client = CKRecord(recordType: "WMRoot", recordID: CKRecord.ID(recordName: "grant-1", zoneID: zone))
        client["commandsJSON"] = "[{}]" as NSString
        let grantServer = CKRecord(recordType: "WMRoot", recordID: client.recordID)
        grantServer["commandsJSON"] = "[]" as NSString
        ExistingRecordSave.copyChangedKeys(from: client, to: grantServer)
        XCTAssertEqual(grantServer["commandsJSON"] as? NSString, "[{}]" as NSString)
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: replacement)
        try? FileManager.default.removeItem(at: voiceFile)
    }

    func testZoneNotFoundIsRecognizedAndAnExistingZoneIsNot() {
        XCTAssertTrue(CloudKitZoneFailure.isZoneNotFound(CKError(.zoneNotFound)))
        XCTAssertFalse(CloudKitZoneFailure.isZoneNotFound(CKError(.serverRecordChanged)))
        XCTAssertTrue(CloudKitZoneFailure.isZoneAlreadyExists(CKError(.serverRecordChanged)))
        let partial = CKError(.partialFailure, userInfo: [
            CKPartialErrorsByItemIDKey: ["grant": CKError(.zoneNotFound)]
        ])
        XCTAssertTrue(CloudKitZoneFailure.isZoneNotFound(partial))
    }

    func testOnlyAMissingZoneIsCreatedAndADeletedZoneIsLeftAlone() {
        XCTAssertTrue(CloudKitZoneFailure.shouldRecreateZone(CKError(.zoneNotFound)))
        XCTAssertTrue(CloudKitZoneFailure.shouldRecreateZone(CKError(.userDeletedZone)))
        XCTAssertFalse(CloudKitZoneFailure.shouldRecreateZone(CKError(.unknownItem)))
        XCTAssertTrue(CloudKitZoneFailure.isMissingRecord(CKError(.unknownItem)))
        XCTAssertTrue(GrantRecordRecovery.shouldCreateInstead(of: CKError(.zoneNotFound)))
        XCTAssertFalse(GrantRecordRecovery.shouldCreateInstead(of: CKError(.userDeletedZone)))
        XCTAssertFalse(PrivateZonePolicy.shouldCreate(after: CKError(.userDeletedZone)))
        XCTAssertTrue(PrivateZonePolicy.shouldCreate(after: CKError(.zoneNotFound)))
        XCTAssertTrue(GrantRecordRecovery.shouldCreateInstead(of: CKError(.unknownItem)))
        XCTAssertFalse(GrantRecordRecovery.shouldCreateInstead(of: CKError(.networkUnavailable)))
        let wrapped = CKError(.partialFailure, userInfo: [
            CKPartialErrorsByItemIDKey: ["zone": CKError(.userDeletedZone)]
        ])
        XCTAssertTrue(CloudKitZoneFailure.shouldRecreateZone(wrapped))
    }

    func testTheServerZoneOwnerReplacesTheDefaultOwnerPlaceholder() {
        let requested = CKRecordZone.ID(zoneName: "WakeMeUp", ownerName: CKCurrentUserDefaultName)
        let server = CKRecordZone.ID(zoneName: "WakeMeUp", ownerName: "_76b4ce4cbc5b09999462b2f690a9b48a")
        let resolved = PrivateCloudZone.canonical(requested: requested, server: server)
        XCTAssertEqual(resolved.zoneName, "WakeMeUp")
        XCTAssertEqual(resolved.ownerName, "_76b4ce4cbc5b09999462b2f690a9b48a")
        XCTAssertEqual(PrivateCloudZone.canonical(requested: requested, server: nil).ownerName, CKCurrentUserDefaultName)
        let placeholder = CKRecordZone.ID(zoneName: "WakeMeUp", ownerName: CKCurrentUserDefaultName)
        XCTAssertEqual(
            PrivateCloudZone.canonical(requested: requested, server: placeholder).ownerName,
            CKCurrentUserDefaultName
        )
    }

    func testPrivateRecordsUseTheCurrentUserAndSharedRecordsKeepTheShareOwner() {
        let foreign = "_76b4ce4cbc5b09999462b2f690a9b48a"
        let privateID = ShareRecordAddress.zoneID(
            zoneName: "WakeMeUp",
            storedOwnerName: foreign,
            database: .privateDatabase
        )
        XCTAssertEqual(privateID.zoneName, "WakeMeUp")
        XCTAssertEqual(privateID.ownerName, CKCurrentUserDefaultName)
        let sharedID = ShareRecordAddress.zoneID(
            zoneName: "WakeMeUp",
            storedOwnerName: foreign,
            database: .sharedDatabase
        )
        XCTAssertEqual(sharedID.ownerName, foreign)
        XCTAssertEqual(ShareRecordAddress.database(isOwner: true), .privateDatabase)
        XCTAssertEqual(ShareRecordAddress.database(isOwner: false), .sharedDatabase)
        XCTAssertNotEqual(privateID.ownerName, sharedID.ownerName)
    }

    func testAMissingSharedZoneIsAcceptedAgainAndABackgroundSyncDoesNotLookLikeAFailedInvite() {
        let owner = "_76b4ce4cbc5b09999462b2f690a9b48a"
        XCTAssertEqual(
            ShareAccessPlan.decide(preferredOwner: owner, sharedOwners: [owner], hasInviteURL: true),
            .use(ownerName: owner)
        )
        XCTAssertEqual(
            ShareAccessPlan.decide(preferredOwner: owner, sharedOwners: ["_other"], hasInviteURL: false),
            .use(ownerName: "_other")
        )
        XCTAssertEqual(
            ShareAccessPlan.decide(preferredOwner: owner, sharedOwners: ["_a", "_b"], hasInviteURL: true),
            .reaccept
        )
        XCTAssertEqual(
            ShareAccessPlan.decide(preferredOwner: owner, sharedOwners: ["_a", "_b"], hasInviteURL: false),
            .unavailable
        )
        XCTAssertEqual(
            ShareAccessPlan.decide(preferredOwner: CKCurrentUserDefaultName, sharedOwners: [owner], hasInviteURL: false),
            .use(ownerName: owner)
        )
        let error = CKError(.zoneNotFound)
        XCTAssertNil(CloudKitErrorText.alertMessage(for: error, context: .backgroundSync))
        XCTAssertNil(CloudKitErrorText.alertKind(for: .backgroundSync))
        let invite = CloudKitErrorText.alertMessage(for: error, context: .creatingInvite)
        let reach = CloudKitErrorText.alertMessage(for: error, context: .sendingAlarm)
        XCTAssertNotEqual(invite, reach)
        XCTAssertEqual(ContactConnectionNote.note(wakeGrantID: nil, isPending: false), .connecting)
        let wake = UUID()
        XCTAssertNil(ContactConnectionNote.note(wakeGrantID: wake, isPending: false))
        XCTAssertNil(ContactConnectionNote.note(wakeGrantID: nil, isPending: true))
        XCTAssertFalse(ShareLinkLifetime.mayClosePublicLink(revoking: false))
        XCTAssertTrue(ShareLinkLifetime.mayClosePublicLink(revoking: true))
        let gone = NSError(
            domain: CKError.errorDomain,
            code: CKError.unknownItem.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "when fetching short token metadata for https://www.icloud.com/share/abc#Wakito: share not found"]
        )
        XCTAssertEqual(ShareFailureKind.classify(gone), .shareLinkGone)
        XCTAssertNotEqual(ShareFailureKind.classify(CKError(.unknownItem)), .shareLinkGone)
        XCTAssertTrue(ContactActionPolicy.canWake(SharingContact(
            id: "a",
            name: "Mateusz",
            memberID: UUID(),
            wakeGrantID: wake,
            hostedGrantID: nil,
            isPending: false
        )))
    }
}

final class FriendGroupRosterTests: XCTestCase {
    func testAGroupShowsEachPersonAndAnUngroupedAlarmStaysSeparate() {
        let group = UUID()
        let first = sent(name: "Ola", group: group, status: .up, at: Date(timeIntervalSince1970: 300))
        let second = sent(name: "Jan", group: group, status: .asleep, at: Date(timeIntervalSince1970: 200))
        let alone = sent(name: "Ewa", group: nil, status: nil, at: Date(timeIntervalSince1970: 100))
        let sections = FriendGroupRoster.sections(from: [first, second, alone])
        XCTAssertEqual(sections.count, 2)
        XCTAssertEqual(sections[0].title, "Rodzina")
        XCTAssertEqual(sections[0].rows.map(\.name), ["Ola", "Jan"])
        XCTAssertEqual(sections[0].rows.map(\.status), [.up, .asleep])
        XCTAssertNil(sections[1].title)
        XCTAssertEqual(sections[1].rows.map(\.name), ["Ewa"])
    }

    private func sent(name: String, group: UUID?, status: WakeStatusKind?, at: Date) -> SentAlarm {
        SentAlarm(
            alarm: Alarm(
                id: UUID(),
                schedule: .wallClock(hour: 7, minute: 0, repeatDays: []),
                label: "",
                soundID: "classic",
                snoozeEnabled: true,
                snoozeMinutes: 9,
                isEnabled: true,
                groupID: nil,
                songLink: nil,
                origin: .local,
                resumeWhenGroupEnables: nil
            ),
            recipientID: UUID(),
            recipientName: name,
            sentAt: at,
            commandID: UUID(),
            wakeStatus: status,
            friendGroupID: group,
            friendGroupName: group == nil ? nil : "Rodzina"
        )
    }
}

final class WakeReportTests: XCTestCase {
    private let fired = Date(timeIntervalSince1970: 1_700_000_000)

    func testDismissalReportsUpImmediately() {
        let outcome = WakeReportPolicy.outcome(
            firedAt: fired,
            now: fired.addingTimeInterval(30),
            snoozeCount: 0,
            dismissedAt: fired.addingTimeInterval(30)
        )
        XCTAssertEqual(outcome, .up(fired.addingTimeInterval(30)))
    }

    func testTenMinutesWithoutDismissalReportsStillAsleep() {
        XCTAssertEqual(
            WakeReportPolicy.outcome(firedAt: fired, now: fired.addingTimeInterval(9 * 60), snoozeCount: 0, dismissedAt: nil),
            .pending
        )
        XCTAssertEqual(
            WakeReportPolicy.outcome(firedAt: fired, now: fired.addingTimeInterval(10 * 60), snoozeCount: 0, dismissedAt: nil),
            .asleep
        )
    }

    func testASecondSnoozeReportsStillAsleep() {
        XCTAssertEqual(
            WakeReportPolicy.outcome(firedAt: fired, now: fired.addingTimeInterval(60), snoozeCount: 1, dismissedAt: nil),
            .pending
        )
        XCTAssertEqual(
            WakeReportPolicy.outcome(firedAt: fired, now: fired.addingTimeInterval(120), snoozeCount: 2, dismissedAt: nil),
            .asleep
        )
    }

    func testUpReplacesAsleepAndAsleepDoesNotReplaceUp() {
        let command = UUID()
        let sent = [
            SentAlarm(
                alarm: Alarm(
                    id: UUID(),
                    schedule: .wallClock(hour: 6, minute: 30, repeatDays: []),
                    label: "",
                    soundID: "classic",
                    snoozeEnabled: true,
                    snoozeMinutes: 9,
                    isEnabled: true,
                    groupID: nil,
                    songLink: nil,
                    origin: .local,
                    resumeWhenGroupEnables: nil
                ),
                recipientID: UUID(),
                recipientName: "Ola",
                sentAt: fired,
                commandID: command
            )
        ]
        let asleep = WakeReport(
            id: UUID(),
            commandID: command,
            alarmID: sent[0].alarm.id,
            reporterID: UUID(),
            reporterName: "Aleksandra",
            status: .asleep,
            at: fired
        )
        let up = WakeReport(
            id: UUID(),
            commandID: command,
            alarmID: sent[0].alarm.id,
            reporterID: asleep.reporterID,
            reporterName: "Aleksandra",
            status: .up,
            at: fired.addingTimeInterval(60)
        )
        let first = WakeStatusApply.changes(reports: [asleep], sent: sent) { $0.reporterName }
        XCTAssertEqual(first.map(\.status), [.asleep])
        XCTAssertTrue(first[0].notice.contains("Aleksandra"))
        var updated = sent
        updated[0].wakeStatus = .asleep
        let second = WakeStatusApply.changes(reports: [up], sent: updated) { _ in "Ola" }
        XCTAssertEqual(second.map(\.status), [.up])
        XCTAssertTrue(second[0].notice.contains("Ola"))
        updated[0].wakeStatus = .up
        XCTAssertTrue(WakeStatusApply.changes(reports: [asleep], sent: updated) { $0.reporterName }.isEmpty)
    }

    func testAMissingWakeReportOnTheServerDoesNotClearTheLocalOne() {
        var local = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/abc",
            secret: "s",
            owner: Participant(id: UUID(), displayName: "A"),
            grantee: nil,
            state: .active,
            createdAt: fired,
            cloudKitRootRecordName: "grant",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_a"
        )
        local.wakeReports = [
            WakeReport(
                id: UUID(),
                commandID: UUID(),
                alarmID: UUID(),
                reporterID: UUID(),
                reporterName: "Ola",
                status: .up,
                at: fired
            )
        ]
        var fetched = local
        fetched.wakeReports = nil
        XCTAssertEqual(GrantRefreshMerge.merging(fetched, with: local).wakeReports?.count, 1)
    }
}

final class TabEdgeSwipeTests: XCTestCase {
    func testOnlyAnEdgeSwipeChangesTabs() {
        let width: CGFloat = 390
        XCTAssertEqual(
            TabEdgeSwipe.direction(startX: 8, translationX: 90, translationY: 4, width: width),
            .previous
        )
        XCTAssertEqual(
            TabEdgeSwipe.direction(startX: 370, translationX: -90, translationY: 6, width: width),
            .next
        )
        XCTAssertNil(TabEdgeSwipe.direction(startX: 180, translationX: -120, translationY: 0, width: width))
        XCTAssertNil(TabEdgeSwipe.direction(startX: 10, translationX: 20, translationY: 0, width: width))
        XCTAssertNil(TabEdgeSwipe.direction(startX: 10, translationX: 40, translationY: 80, width: width))
        XCTAssertEqual(AppTab.nap.shifted(.next), .alarms)
        XCTAssertEqual(AppTab.alarms.shifted(.next), .sharing)
        XCTAssertEqual(AppTab.sharing.shifted(.next), .calendar)
        XCTAssertEqual(AppTab.calendar.shifted(.next), .achievements)
        XCTAssertEqual(AppTab.sharing.shifted(.previous), .alarms)
        XCTAssertEqual(AppTab.alarms.shifted(.previous), .nap)
        XCTAssertEqual(AppTab.nap.shifted(.previous), .nap)
        XCTAssertEqual(AppTab.achievements.shifted(.next), .achievements)
        XCTAssertEqual(AppTab.displayOrder, [.nap, .alarms, .sharing, .calendar, .achievements])
    }
}

final class ListHygieneTests: XCTestCase {
    func testCommandsYouSentAreNotAlarmsForYou() {
        let me = UUID()
        let them = UUID()
        let outgoing = RemoteAlarmCommand(
            id: UUID(),
            grantID: UUID(),
            senderID: me,
            recipientID: them,
            action: .upsert,
            createdAt: .now,
            alarm: nil,
            alarmID: nil,
            enabled: nil
        )
        let incoming = RemoteAlarmCommand(
            id: UUID(),
            grantID: UUID(),
            senderID: them,
            recipientID: me,
            action: .upsert,
            createdAt: .now,
            alarm: nil,
            alarmID: nil,
            enabled: nil
        )
        XCTAssertFalse(IncomingCommandPolicy.shouldApply(command: outgoing, profileID: me))
        XCTAssertTrue(IncomingCommandPolicy.shouldApply(command: incoming, profileID: me))
        let echo = Alarm(
            id: UUID(),
            schedule: .oneShot(fireAt: .now),
            label: "Echo",
            soundID: "classic",
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .remote(senderID: me, senderName: "Mateusz", commandID: UUID()),
            resumeWhenGroupEnables: nil
        )
        let kept = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 7, minute: 0, repeatDays: [.monday]),
            label: "Mine",
            soundID: "classic",
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        XCTAssertEqual(SelfAlarmCleanup.removingSelfAuthored(from: [echo, kept], profileID: me).map(\.id), [kept.id])
    }

    func testOneTimeAlarmsStaySwitchedOffAfterTheyRingOrTheirTimePasses() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let past = Alarm(
            id: UUID(),
            schedule: .oneShot(fireAt: now.addingTimeInterval(-30)),
            label: "Past",
            soundID: "classic",
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let soon = Alarm(
            id: UUID(),
            schedule: .oneShot(fireAt: now.addingTimeInterval(120)),
            label: "Soon",
            soundID: "classic",
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let daily = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 7, minute: 0, repeatDays: [.monday, .tuesday, .wednesday, .thursday, .friday]),
            label: "Daily",
            soundID: "classic",
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        var once = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 6, minute: 30, repeatDays: []),
            label: "Once",
            soundID: "classic",
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        once.firesOnceAt = now.addingTimeInterval(-5)
        let sent = SentAlarm(
            alarm: past,
            recipientID: UUID(),
            recipientName: "Akhi",
            sentAt: now.addingTimeInterval(-60),
            commandID: UUID()
        )
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let result = OneTimeAlarmExpiry.partition(
            alarms: [past, soon, daily, once],
            sent: [sent],
            now: now,
            calendar: calendar,
            rungIDs: []
        )
        XCTAssertEqual(Set(result.alarms.map(\.label)), Set(["Past", "Soon", "Daily", "Once"]))
        XCTAssertEqual(result.alarms.first { $0.label == "Past" }?.isEnabled, false)
        XCTAssertEqual(result.alarms.first { $0.label == "Once" }?.isEnabled, false)
        XCTAssertEqual(result.alarms.first { $0.label == "Once" }?.firesOnceAt, once.firesOnceAt)
        XCTAssertEqual(result.alarms.first { $0.label == "Soon" }?.isEnabled, true)
        XCTAssertEqual(result.alarms.first { $0.label == "Daily" }?.isEnabled, true)
        XCTAssertEqual(result.sent.map(\.alarm.label), ["Past"])
        XCTAssertEqual(result.sent.first?.alarm.isEnabled, true)
        let ringing = OneTimeAlarmExpiry.partition(
            alarms: [once],
            sent: [],
            now: now,
            calendar: calendar,
            rungIDs: [],
            keepAwake: [once.id]
        )
        XCTAssertEqual(ringing.alarms.first?.isEnabled, true)
        let stillArmed = OneTimeAlarmExpiry.partition(
            alarms: [once],
            sent: [],
            now: now,
            calendar: calendar,
            rungIDs: [],
            stillScheduled: [once.id]
        )
        XCTAssertEqual(stillArmed.alarms.first?.isEnabled, true)
        var staleDay = once
        staleDay.id = UUID()
        staleDay.label = "Stale"
        staleDay.firesOnceAt = now.addingTimeInterval(-86_400)
        staleDay.isEnabled = true
        let stale = OneTimeAlarmExpiry.partition(
            alarms: [staleDay],
            sent: [],
            now: now,
            calendar: calendar,
            rungIDs: []
        )
        XCTAssertEqual(stale.alarms.first?.isEnabled, true)
        XCTAssertNil(stale.alarms.first?.firesOnceAt)
        let stopped = OneTimeAlarmExpiry.partition(
            alarms: [soon],
            sent: [],
            now: now,
            calendar: calendar,
            rungIDs: [soon.id],
            keepAwake: [soon.id]
        )
        XCTAssertEqual(stopped.alarms.count, 1)
        XCTAssertEqual(stopped.alarms.first?.isEnabled, false)
        let again = OneTimeAlarmExpiry.armed(once, now: now, calendar: calendar)
        XCTAssertEqual(again.isEnabled, true)
        XCTAssertNil(again.firesOnceAt)
        let later = OneTimeAlarmExpiry.armed(past, now: now, calendar: calendar)
        guard case let .oneShot(fireAt) = later.schedule else {
            return XCTFail("A passed one-time alarm is aimed at the next clock time")
        }
        XCTAssertGreaterThan(fireAt, now)
        XCTAssertTrue(OneTimeAlarmExpiry.shouldRemove(
            schedule: soon.schedule,
            firesOnceAt: nil,
            now: now,
            hasRung: true
        ))
    }

    func testAReceivedOneTimeAlarmLeavesAndTheSentCopyStays() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let sender = UUID()
        var received = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 6, minute: 0, repeatDays: []),
            label: "From Akhi",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .remote(senderID: sender, senderName: "Akhi", commandID: UUID()),
            resumeWhenGroupEnables: nil
        )
        received.firesOnceAt = now.addingTimeInterval(-10)
        let stillWaiting = Alarm(
            id: UUID(),
            schedule: .oneShot(fireAt: now.addingTimeInterval(3600)),
            label: "Later",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .remote(senderID: sender, senderName: "Akhi", commandID: UUID()),
            resumeWhenGroupEnables: nil
        )
        let repeating = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 7, minute: 0, repeatDays: [.monday]),
            label: "Weekly",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .remote(senderID: sender, senderName: "Akhi", commandID: UUID()),
            resumeWhenGroupEnables: nil
        )
        let mine = Alarm(
            id: UUID(),
            schedule: .oneShot(fireAt: now.addingTimeInterval(-30)),
            label: "Mine",
            soundID: "classic",
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let sent = SentAlarm(
            alarm: received,
            recipientID: UUID(),
            recipientName: "Akhi",
            sentAt: now.addingTimeInterval(-60),
            commandID: UUID()
        )
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let result = OneTimeAlarmExpiry.partition(
            alarms: [received, stillWaiting, repeating, mine],
            sent: [sent],
            now: now,
            calendar: calendar,
            rungIDs: []
        )
        XCTAssertEqual(Set(result.alarms.map(\.label)), Set(["Later", "Weekly", "Mine"]))
        XCTAssertNil(result.alarms.first { $0.label == "From Akhi" })
        XCTAssertEqual(result.alarms.first { $0.label == "Mine" }?.isEnabled, false)
        XCTAssertEqual(result.sent.count, 1)
        XCTAssertEqual(result.sent.first?.alarm.isEnabled, true)
        XCTAssertNil(result.sent.first?.alarm.firesOnceAt)
        XCTAssertFalse(SentAlarmResend.isDue(result.sent[0], now: now))
        XCTAssertTrue(SentAlarmResend.isDue(sent, now: now))
        let future = SentAlarm(
            alarm: stillWaiting,
            recipientID: UUID(),
            recipientName: "Akhi",
            sentAt: now,
            commandID: UUID()
        )
        XCTAssertFalse(SentAlarmResend.isDue(future, now: now))
        XCTAssertFalse(SentAlarmResend.isDue(
            SentAlarm(alarm: repeating, recipientID: UUID(), recipientName: "Akhi", sentAt: now, commandID: UUID()),
            now: now
        ))
    }

    func testAOneTimeAlarmUsesTheChosenCalendarDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let ahead = calendar.date(byAdding: .day, value: 10, to: Date())!
        let day = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: ahead)!
        var draft = AlarmDraft.makeNew(now: day, calendar: calendar, snoozeMinutes: 9, soundID: "bell")
        draft.hour = 6
        draft.minute = 30
        draft.scheduledDay = day
        draft.dateEnabled = true
        draft.repeatDays = []
        draft.label = "Friday"
        let alarm = draft.makeAlarm(calendar: calendar)
        let expected = calendar.date(bySettingHour: 6, minute: 30, second: 0, of: ahead)!
        XCTAssertEqual(alarm?.firesOnceAt, expected)
        XCTAssertEqual(alarm?.schedule.repeatDays, [])
        XCTAssertEqual(AlarmSystemSchedule.fixedDate(for: alarm!, now: expected.addingTimeInterval(-60)), expected)
        draft.repeatDays = [.friday]
        let weekly = draft.makeAlarm(calendar: calendar)
        XCTAssertNil(weekly?.firesOnceAt)
        XCTAssertNil(AlarmSystemSchedule.fixedDate(for: weekly!))
        let label = AlarmDateLabel.text(for: expected, locale: Locale(identifier: "pl_PL"), calendar: calendar)
        XCTAssertTrue(label.contains(String(calendar.component(.day, from: expected))))
        let month = DateFormatter()
        month.locale = Locale(identifier: "pl_PL")
        month.calendar = calendar
        month.dateFormat = "MMM"
        XCTAssertTrue(label.localizedCaseInsensitiveContains(month.string(from: expected)))
        let reopened = AlarmDraft(alarm: alarm!, calendar: calendar)
        XCTAssertEqual(
            AlarmFireMoment.combining(day: reopened.scheduledDay, hour: reopened.hour, minute: reopened.minute, calendar: calendar),
            expected
        )
        XCTAssertTrue(reopened.dateEnabled)
        var undated = AlarmDraft.makeNew(now: day, calendar: calendar, snoozeMinutes: 9, soundID: "bell")
        undated.hour = 6
        undated.minute = 30
        XCTAssertFalse(undated.dateEnabled)
        let open = undated.makeAlarm(calendar: calendar)
        XCTAssertNil(open?.firesOnceAt)
        XCTAssertNil(AlarmSystemSchedule.fixedDate(for: open!, now: day))
        let stale = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 6, minute: 30, repeatDays: []),
            label: "Stale",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            firesOnceAt: day.addingTimeInterval(-86_400),
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let cleared = OptionalAlarmDate.withoutPastDate(stale, now: day)
        XCTAssertNil(cleared.firesOnceAt)
        XCTAssertTrue(AlarmReschedule.mustCancelBeforeSchedule(alreadyRegistered: true))
        XCTAssertFalse(AlarmReschedule.mustCancelBeforeSchedule(alreadyRegistered: false))
    }

    func testFriendSectionsRememberWhenTheyAreCollapsed() {
        let name = "wakito.tests.sections.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        XCTAssertTrue(SectionExpansionStore.isExpanded(SectionExpansionStore.fromOthers, defaults: defaults))
        SectionExpansionStore.setExpanded(false, id: SectionExpansionStore.toOthers, defaults: defaults)
        XCTAssertFalse(SectionExpansionStore.isExpanded(SectionExpansionStore.toOthers, defaults: defaults))
        XCTAssertTrue(SectionExpansionStore.isExpanded(SectionExpansionStore.fromOthers, defaults: defaults))
    }
}

final class HandshakeTests: XCTestCase {
    func testOneLinkLetsBothPeopleWakeEachOtherAndTheLinkStays() throws {
        let mateusz = Participant(id: UUID(), displayName: "Mateusz")
        let akhi = Participant(id: UUID(), displayName: "Akhi")
        let original = URL(string: "https://www.icloud.com/share/original#Wakito")!
        var cloud = HandshakeCloud()
        var mateuszGrants = [cloud.create(owner: mateusz, url: original)]
        var akhiGrants = [try cloud.accept(url: original, grantee: akhi)]
        for _ in 0..<8 {
            try Self.step(&mateuszGrants, person: mateusz, cloud: &cloud)
            try Self.step(&akhiGrants, person: akhi, cloud: &cloud)
            mateuszGrants = cloud.ownedView(mateuszGrants, owner: mateusz.id)
            akhiGrants = cloud.sharedView(akhiGrants, grantee: akhi.id)
            let idle = HandshakePlanner.actions(profileID: mateusz.id, grants: mateuszGrants).isEmpty
                && HandshakePlanner.actions(profileID: akhi.id, grants: akhiGrants).isEmpty
            if idle { break }
        }
        XCTAssertEqual(cloud.url(for: mateuszGrants[0].id), original)
        XCTAssertTrue(cloud.isOpen(mateuszGrants[0].id))
        XCTAssertEqual(ShareRoster.phonesICanSet(profileID: mateusz.id, grants: mateuszGrants).map(\.owner.id), [akhi.id])
        XCTAssertEqual(ShareRoster.phonesICanSet(profileID: akhi.id, grants: akhiGrants).map(\.owner.id), [mateusz.id])
        XCTAssertTrue(HandshakePlanner.actions(profileID: mateusz.id, grants: mateuszGrants).isEmpty)
        XCTAssertTrue(HandshakePlanner.actions(profileID: akhi.id, grants: akhiGrants).isEmpty)
        let shares = cloud.shareCount
        try Self.step(&mateuszGrants, person: mateusz, cloud: &cloud)
        try Self.step(&akhiGrants, person: akhi, cloud: &cloud)
        XCTAssertEqual(cloud.shareCount, shares)
        XCTAssertEqual(cloud.url(for: mateuszGrants[0].id), original)
        XCTAssertFalse(HandshakePlanner.actions(profileID: mateusz.id, grants: mateuszGrants).contains { action in
            if case .createReturnShare = action { return true }
            return false
        })
    }

    private static func step(_ grants: inout [ShareGrant], person: Participant, cloud: inout HandshakeCloud) throws {
        for action in HandshakePlanner.actions(profileID: person.id, grants: grants) {
            switch action {
            case let .createReturnShare(acceptedID):
                let accepted = try XCTUnwrap(grants.first { $0.id == acceptedID })
                grants.append(cloud.createReturn(answering: accepted, owner: person))
            case let .publishReturnURL(url, acceptedID):
                cloud.publish(url, on: acceptedID)
                guard let index = grants.firstIndex(where: { $0.id == acceptedID }) else { continue }
                grants[index].returnInviteURL = url.absoluteString
            case let .acceptReturnURL(url):
                grants.append(try cloud.accept(url: url, grantee: person))
            }
        }
    }
}

private struct HandshakeCloud {
    struct Share {
        var grant: ShareGrant
        var url: URL
        var isOpen: Bool
    }

    private var shares: [UUID: Share] = [:]

    var shareCount: Int { shares.count }

    mutating func create(owner: Participant, url: URL) -> ShareGrant {
        let grant = ShareGrant(
            id: UUID(),
            inviteCode: url.absoluteString,
            secret: "s",
            owner: owner,
            grantee: nil,
            state: .pending,
            createdAt: .now,
            cloudKitRootRecordName: "grant-\(UUID().uuidString)",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: owner.id.uuidString
        )
        shares[grant.id] = Share(grant: grant, url: url, isOpen: true)
        return grant
    }

    mutating func accept(url: URL, grantee: Participant) throws -> ShareGrant {
        guard let id = shares.first(where: { $0.value.url == url })?.key, var share = shares[id] else {
            throw RemoteBackendError.shareLinkGone
        }
        share.grant.grantee = grantee
        share.grant.state = .active
        shares[id] = share
        return share.grant
    }

    mutating func createReturn(answering accepted: ShareGrant, owner: Participant) -> ShareGrant {
        let url = URL(string: "https://www.icloud.com/share/return-\(UUID().uuidString)#Wakito")!
        var grant = create(owner: owner, url: url)
        grant.reciprocal = true
        grant.reciprocalForGrantID = accepted.id
        grant.inviteeName = accepted.owner.displayName
        if var share = shares[grant.id] {
            share.grant = grant
            shares[grant.id] = share
        }
        return grant
    }

    mutating func publish(_ url: URL, on acceptedID: UUID) {
        guard var share = shares[acceptedID] else { return }
        share.grant.returnInviteURL = url.absoluteString
        shares[acceptedID] = share
    }

    func url(for grantID: UUID) -> URL? { shares[grantID]?.url }

    func isOpen(_ grantID: UUID) -> Bool { shares[grantID]?.isOpen == true }

    func ownedView(_ local: [ShareGrant], owner: UUID) -> [ShareGrant] {
        local.map { grant in
            guard grant.owner.id == owner, let stored = shares[grant.id]?.grant else { return grant }
            var merged = stored
            merged.reciprocal = grant.reciprocal ?? stored.reciprocal
            merged.reciprocalForGrantID = grant.reciprocalForGrantID ?? stored.reciprocalForGrantID
            return merged
        }
    }

    func sharedView(_ local: [ShareGrant], grantee: UUID) -> [ShareGrant] {
        local.map { grant in
            guard grant.grantee?.id == grantee, let stored = shares[grant.id]?.grant else { return grant }
            return stored
        }
    }
}

final class EditingUXTests: XCTestCase {
    func testAddToGroupHidesAlarmsThatAlreadyHaveAGroup() {
        let morning = UUID()
        let loose = alarm(hour: 6, group: nil, label: "Loose")
        let placed = alarm(hour: 7, group: morning, label: "Placed")
        let later = alarm(hour: 9, group: nil, label: "Later")
        let candidates = GroupAlarmCandidates.unassigned([placed, later, loose])
        XCTAssertEqual(candidates.map(\.label), ["Loose", "Later"])
    }

    func testBulkEditChangesTimeAndSettingsOnlyForTheSelection() {
        var library = AlarmLibrary()
        var chosen = alarm(hour: 6, group: nil, label: "Chosen")
        chosen.firesOnceAt = Date(timeIntervalSince1970: 1_800_000_000)
        let other = alarm(hour: 8, group: nil, label: "Other")
        library.upsert(chosen)
        library.upsert(other)
        let calendar = Calendar(identifier: .gregorian)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        library.apply(
            BulkAlarmPatch(
                hour: 5,
                minute: 30,
                repeatDays: Set([.monday, .tuesday]),
                soundID: "bell",
                snoozeEnabled: false,
                snoozeMinutes: 4,
                label: "Shared",
                applyLabel: true
            ),
            to: [chosen.id],
            now: now,
            calendar: calendar
        )
        let updated = library.alarm(chosen.id)
        XCTAssertEqual(updated?.schedule, .wallClock(hour: 5, minute: 30, repeatDays: [.monday, .tuesday]))
        XCTAssertEqual(updated?.soundID, "bell")
        XCTAssertEqual(updated?.snoozeEnabled, false)
        XCTAssertEqual(updated?.snoozeMinutes, 4)
        XCTAssertEqual(updated?.label, "Shared")
        XCTAssertNil(updated?.firesOnceAt)
        XCTAssertEqual(library.alarm(other.id)?.label, "Other")
        XCTAssertEqual(library.alarm(other.id)?.schedule.hour, 8)
    }

    func testBulkEditWithoutARepeatStampsOneFireAndLeavesTheLabel() {
        let original = alarm(hour: 6, group: nil, label: "Keep")
        let calendar = Calendar(identifier: .gregorian)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let updated = BulkAlarmEdit.applying(
            BulkAlarmPatch(
                hour: 22,
                minute: 15,
                repeatDays: Set<Weekday>(),
                soundID: "classic",
                snoozeEnabled: true,
                snoozeMinutes: 9,
                label: "Ignored",
                applyLabel: false
            ),
            to: original,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(updated.label, "Keep")
        XCTAssertEqual(updated.schedule.hour, 22)
        XCTAssertEqual(updated.schedule.minute, 15)
        XCTAssertNil(updated.firesOnceAt)
    }

    func testFullBulkEditMovesAFutureOneTimeDateOntoTheNewClock() {
        let calendar = gmtCalendar()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 6, minute: 0))!
        let original = alarm(hour: 6, minute: 0, group: nil, label: "Keep", days: [], firesOnceAt: day)
        let updated = BulkAlarmEdit.applying(
            BulkAlarmPatch(
                hour: 22,
                minute: 15,
                repeatDays: Set<Weekday>(),
                soundID: "classic",
                snoozeEnabled: true,
                snoozeMinutes: 9,
                label: "Ignored",
                applyLabel: false
            ),
            to: original,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(updated.label, "Keep")
        XCTAssertEqual(updated.schedule, .wallClock(hour: 22, minute: 15, repeatDays: []))
        XCTAssertEqual(
            updated.firesOnceAt,
            AlarmFireMoment.combining(day: day, hour: 22, minute: 15, calendar: calendar)
        )
        XCTAssertEqual(updated.soundID, "classic")
        XCTAssertEqual(updated.snoozeEnabled, true)
        XCTAssertEqual(updated.snoozeMinutes, 9)
    }

    func testBulkSoundChangeLeavesTimeRepeatSnoozeAndDateOnEachAlarm() {
        let calendar = gmtCalendar()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let morningDay = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 6, minute: 15))!
        let lateDay = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 22, minute: 40))!
        var morning = alarm(
            hour: 6,
            minute: 15,
            group: UUID(),
            label: "Morning",
            days: [.monday, .tuesday, .wednesday, .thursday, .friday],
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            firesOnceAt: morningDay
        )
        morning.note = "keys"
        morning.videoFileID = "clip"
        morning.countdownLead = 30
        morning.isEnabled = false
        morning.songLink = SongLink.parse("https://open.spotify.com/track/abc")
        morning.origin = .remote(senderID: UUID(), senderName: "Akhi", commandID: UUID())
        let late = alarm(
            hour: 22,
            minute: 40,
            group: UUID(),
            label: "Late",
            days: [.saturday, .sunday],
            soundID: "pulse",
            snoozeEnabled: false,
            snoozeMinutes: 4,
            firesOnceAt: lateDay
        )
        var once = alarm(hour: 11, minute: 5, group: nil, label: "Once", days: [], soundID: "rise", snoozeEnabled: true, snoozeMinutes: 8)
        let onceAt = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 11, minute: 5))!
        once.schedule = .oneShot(fireAt: onceAt)
        once.firesOnceAt = onceAt
        let untouched = alarm(hour: 8, minute: 0, group: nil, label: "Stay", days: [.wednesday], soundID: "chime")

        let patch = BulkAlarmEdit.patch(
            from: morning,
            hour: morning.schedule.hour,
            minute: morning.schedule.minute,
            repeatDays: Set(morning.schedule.repeatDays),
            soundID: "bell",
            snoozeEnabled: morning.snoozeEnabled,
            snoozeMinutes: morning.snoozeMinutes,
            label: "Ignored",
            applyLabel: false
        )
        XCTAssertNil(patch.hour)
        XCTAssertNil(patch.minute)
        XCTAssertNil(patch.repeatDays)
        XCTAssertEqual(patch.soundID, "bell")
        XCTAssertNil(patch.snoozeEnabled)
        XCTAssertNil(patch.snoozeMinutes)
        XCTAssertFalse(patch.applyLabel)

        var library = AlarmLibrary()
        library.upsert(morning)
        library.upsert(late)
        library.upsert(once)
        library.upsert(untouched)
        library.apply(patch, to: [morning.id, late.id, once.id], now: now, calendar: calendar)

        var expectedMorning = morning
        expectedMorning.soundID = "bell"
        var expectedLate = late
        expectedLate.soundID = "bell"
        var expectedOnce = once
        expectedOnce.soundID = "bell"
        XCTAssertEqual(library.alarm(morning.id), expectedMorning)
        XCTAssertEqual(library.alarm(late.id), expectedLate)
        XCTAssertEqual(library.alarm(once.id), expectedOnce)
        XCTAssertEqual(library.alarm(untouched.id), untouched)
    }

    func testBulkTimeChangeLeavesRepeatSnoozeSoundLabelAndMovesAOneTimeDate() {
        let calendar = gmtCalendar()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let seed = alarm(
            hour: 6,
            minute: 0,
            group: nil,
            label: "Seed",
            days: [.monday, .tuesday, .wednesday, .thursday, .friday],
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9
        )
        let weekend = alarm(
            hour: 8,
            minute: 20,
            group: nil,
            label: "Weekend",
            days: [.saturday, .sunday],
            soundID: "pulse",
            snoozeEnabled: false,
            snoozeMinutes: 3
        )
        let datedDay = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 9, minute: 5))!
        let dated = alarm(
            hour: 9,
            minute: 5,
            group: nil,
            label: "Dated",
            days: [],
            soundID: "rise",
            snoozeEnabled: true,
            snoozeMinutes: 8,
            firesOnceAt: datedDay
        )
        let shotDay = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 11, minute: 10))!
        var shot = alarm(hour: 11, minute: 10, group: nil, label: "Shot", days: [], soundID: "chime", snoozeEnabled: false, snoozeMinutes: 5)
        shot.schedule = .oneShot(fireAt: shotDay)
        shot.firesOnceAt = shotDay

        let patch = BulkAlarmEdit.patch(
            from: seed,
            hour: 7,
            minute: 0,
            repeatDays: Set(seed.schedule.repeatDays),
            soundID: seed.soundID,
            snoozeEnabled: seed.snoozeEnabled,
            snoozeMinutes: seed.snoozeMinutes,
            label: seed.label,
            applyLabel: false
        )
        XCTAssertEqual(patch.hour, 7)
        XCTAssertEqual(patch.minute, 0)
        XCTAssertNil(patch.repeatDays)
        XCTAssertNil(patch.soundID)
        XCTAssertNil(patch.snoozeEnabled)
        XCTAssertNil(patch.snoozeMinutes)

        var library = AlarmLibrary()
        library.upsert(seed)
        library.upsert(weekend)
        library.upsert(dated)
        library.upsert(shot)
        library.apply(patch, to: [seed.id, weekend.id, dated.id, shot.id], now: now, calendar: calendar)

        let updatedSeed = library.alarm(seed.id)
        XCTAssertEqual(updatedSeed?.schedule, .wallClock(hour: 7, minute: 0, repeatDays: [.monday, .tuesday, .wednesday, .thursday, .friday]))
        XCTAssertEqual(updatedSeed?.soundID, "classic")
        XCTAssertEqual(updatedSeed?.snoozeEnabled, true)
        XCTAssertEqual(updatedSeed?.snoozeMinutes, 9)
        XCTAssertEqual(updatedSeed?.label, "Seed")
        XCTAssertNil(updatedSeed?.firesOnceAt)

        let updatedWeekend = library.alarm(weekend.id)
        XCTAssertEqual(updatedWeekend?.schedule, .wallClock(hour: 7, minute: 0, repeatDays: [.saturday, .sunday]))
        XCTAssertEqual(updatedWeekend?.soundID, "pulse")
        XCTAssertEqual(updatedWeekend?.snoozeEnabled, false)
        XCTAssertEqual(updatedWeekend?.snoozeMinutes, 3)
        XCTAssertEqual(updatedWeekend?.label, "Weekend")
        XCTAssertNil(updatedWeekend?.firesOnceAt)

        let updatedDated = library.alarm(dated.id)
        XCTAssertEqual(updatedDated?.schedule, .wallClock(hour: 7, minute: 0, repeatDays: []))
        XCTAssertEqual(
            updatedDated?.firesOnceAt,
            AlarmFireMoment.combining(day: datedDay, hour: 7, minute: 0, calendar: calendar)
        )
        XCTAssertEqual(updatedDated?.soundID, "rise")
        XCTAssertEqual(updatedDated?.snoozeEnabled, true)
        XCTAssertEqual(updatedDated?.snoozeMinutes, 8)
        XCTAssertEqual(updatedDated?.label, "Dated")

        let updatedShot = library.alarm(shot.id)
        XCTAssertEqual(
            updatedShot?.schedule,
            .oneShot(fireAt: AlarmFireMoment.combining(day: shotDay, hour: 7, minute: 0, calendar: calendar))
        )
        XCTAssertEqual(
            updatedShot?.firesOnceAt,
            AlarmFireMoment.combining(day: shotDay, hour: 7, minute: 0, calendar: calendar)
        )
        XCTAssertEqual(updatedShot?.soundID, "chime")
        XCTAssertEqual(updatedShot?.label, "Shot")
    }

    func testBulkRepeatChangeLeavesTimeSnoozeSoundAndLabel() {
        let calendar = gmtCalendar()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let seed = alarm(hour: 6, minute: 0, group: nil, label: "Seed", days: [.monday], soundID: "classic")
        let late = alarm(
            hour: 22,
            minute: 15,
            group: nil,
            label: "Late",
            days: [.saturday, .sunday],
            soundID: "pulse",
            snoozeEnabled: false,
            snoozeMinutes: 3
        )
        let datedDay = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 5, minute: 40))!
        let dated = alarm(
            hour: 5,
            minute: 40,
            group: nil,
            label: "Once",
            days: [],
            soundID: "rise",
            snoozeEnabled: true,
            snoozeMinutes: 6,
            firesOnceAt: datedDay
        )
        let weekdays: Set<Weekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]
        let patch = BulkAlarmEdit.patch(
            from: seed,
            hour: seed.schedule.hour,
            minute: seed.schedule.minute,
            repeatDays: weekdays,
            soundID: seed.soundID,
            snoozeEnabled: seed.snoozeEnabled,
            snoozeMinutes: seed.snoozeMinutes,
            label: seed.label,
            applyLabel: false
        )
        XCTAssertNil(patch.hour)
        XCTAssertNil(patch.minute)
        XCTAssertEqual(patch.repeatDays, weekdays)
        XCTAssertNil(patch.soundID)

        var library = AlarmLibrary()
        library.upsert(late)
        library.upsert(dated)
        library.apply(patch, to: [late.id, dated.id], now: now, calendar: calendar)

        let updatedLate = library.alarm(late.id)
        XCTAssertEqual(updatedLate?.schedule, .wallClock(hour: 22, minute: 15, repeatDays: [.monday, .tuesday, .wednesday, .thursday, .friday]))
        XCTAssertNil(updatedLate?.firesOnceAt)
        XCTAssertEqual(updatedLate?.soundID, "pulse")
        XCTAssertEqual(updatedLate?.snoozeEnabled, false)
        XCTAssertEqual(updatedLate?.snoozeMinutes, 3)
        XCTAssertEqual(updatedLate?.label, "Late")

        let updatedDated = library.alarm(dated.id)
        XCTAssertEqual(updatedDated?.schedule, .wallClock(hour: 5, minute: 40, repeatDays: [.monday, .tuesday, .wednesday, .thursday, .friday]))
        XCTAssertNil(updatedDated?.firesOnceAt)
        XCTAssertEqual(updatedDated?.soundID, "rise")
        XCTAssertEqual(updatedDated?.snoozeMinutes, 6)
        XCTAssertEqual(updatedDated?.label, "Once")
    }

    func testBulkRepeatClearedKeepsAFutureDateAndItsClock() {
        let calendar = gmtCalendar()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 18, minute: 0))!
        let seed = alarm(hour: 6, minute: 0, group: nil, label: "Seed", days: [.monday])
        let evening = alarm(
            hour: 18,
            minute: 0,
            group: nil,
            label: "Evening",
            days: [.monday, .tuesday, .wednesday, .thursday, .friday],
            soundID: "bell",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            firesOnceAt: day
        )
        let patch = BulkAlarmEdit.patch(
            from: seed,
            hour: 6,
            minute: 0,
            repeatDays: [],
            soundID: seed.soundID,
            snoozeEnabled: seed.snoozeEnabled,
            snoozeMinutes: seed.snoozeMinutes,
            label: seed.label,
            applyLabel: false
        )
        let updated = BulkAlarmEdit.applying(patch, to: evening, now: now, calendar: calendar)
        XCTAssertEqual(updated.schedule, .wallClock(hour: 18, minute: 0, repeatDays: []))
        XCTAssertEqual(updated.firesOnceAt, day)
        XCTAssertEqual(updated.soundID, "bell")
        XCTAssertEqual(updated.label, "Evening")
    }

    func testBulkSnoozeSwitchLeavesTheLengthAndSchedule() {
        let on = alarm(hour: 6, minute: 30, group: nil, label: "On", days: [.monday], soundID: "classic", snoozeEnabled: true, snoozeMinutes: 9)
        let off = alarm(hour: 21, minute: 10, group: nil, label: "Off", days: [.friday], soundID: "pulse", snoozeEnabled: false, snoozeMinutes: 4)
        let patch = BulkAlarmEdit.patch(
            from: on,
            hour: on.schedule.hour,
            minute: on.schedule.minute,
            repeatDays: Set(on.schedule.repeatDays),
            soundID: on.soundID,
            snoozeEnabled: false,
            snoozeMinutes: on.snoozeMinutes,
            label: on.label,
            applyLabel: false
        )
        XCTAssertNil(patch.hour)
        XCTAssertNil(patch.snoozeMinutes)
        XCTAssertEqual(patch.snoozeEnabled, false)

        var library = AlarmLibrary()
        library.upsert(on)
        library.upsert(off)
        library.apply(patch, to: [on.id, off.id])

        XCTAssertEqual(library.alarm(on.id)?.snoozeEnabled, false)
        XCTAssertEqual(library.alarm(on.id)?.snoozeMinutes, 9)
        XCTAssertEqual(library.alarm(on.id)?.schedule, on.schedule)
        XCTAssertEqual(library.alarm(on.id)?.soundID, "classic")
        XCTAssertEqual(library.alarm(off.id)?.snoozeEnabled, false)
        XCTAssertEqual(library.alarm(off.id)?.snoozeMinutes, 4)
        XCTAssertEqual(library.alarm(off.id)?.schedule.hour, 21)
        XCTAssertEqual(library.alarm(off.id)?.schedule.minute, 10)
        XCTAssertEqual(library.alarm(off.id)?.label, "Off")
    }

    func testBulkSnoozeLengthLeavesTheSwitchAndSchedule() {
        let on = alarm(hour: 6, minute: 30, group: nil, label: "On", days: [.monday], soundID: "classic", snoozeEnabled: true, snoozeMinutes: 9)
        let off = alarm(hour: 21, minute: 10, group: nil, label: "Off", days: [.friday], soundID: "pulse", snoozeEnabled: false, snoozeMinutes: 4)
        let patch = BulkAlarmEdit.patch(
            from: on,
            hour: on.schedule.hour,
            minute: on.schedule.minute,
            repeatDays: Set(on.schedule.repeatDays),
            soundID: on.soundID,
            snoozeEnabled: on.snoozeEnabled,
            snoozeMinutes: 40,
            label: on.label,
            applyLabel: false
        )
        XCTAssertNil(patch.snoozeEnabled)
        XCTAssertEqual(patch.snoozeMinutes, 40)
        XCTAssertNil(patch.hour)
        XCTAssertNil(patch.soundID)

        var library = AlarmLibrary()
        library.upsert(on)
        library.upsert(off)
        library.apply(patch, to: [on.id, off.id])
        XCTAssertEqual(library.alarm(on.id)?.snoozeEnabled, true)
        XCTAssertEqual(library.alarm(on.id)?.snoozeMinutes, 30)
        XCTAssertEqual(library.alarm(on.id)?.schedule, on.schedule)
        XCTAssertEqual(library.alarm(on.id)?.label, "On")
        XCTAssertEqual(library.alarm(off.id)?.snoozeEnabled, false)
        XCTAssertEqual(library.alarm(off.id)?.snoozeMinutes, 30)
        XCTAssertEqual(library.alarm(off.id)?.schedule.hour, 21)
        XCTAssertEqual(library.alarm(off.id)?.soundID, "pulse")

        let shortened = BulkAlarmEdit.applying(BulkAlarmPatch(snoozeMinutes: 0), to: on)
        XCTAssertEqual(shortened.snoozeMinutes, 1)
        XCTAssertEqual(shortened.snoozeEnabled, true)
        XCTAssertEqual(shortened.schedule, on.schedule)
    }

    func testBulkLabelChangeLeavesEveryOtherSetting() {
        let calendar = gmtCalendar()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 7, minute: 45))!
        let first = alarm(
            hour: 7,
            minute: 45,
            group: nil,
            label: "First",
            days: [.monday],
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            firesOnceAt: day
        )
        let second = alarm(
            hour: 18,
            minute: 5,
            group: nil,
            label: "Second",
            days: [.sunday],
            soundID: "bell",
            snoozeEnabled: false,
            snoozeMinutes: 2
        )
        let patch = BulkAlarmEdit.patch(
            from: first,
            hour: first.schedule.hour,
            minute: first.schedule.minute,
            repeatDays: Set(first.schedule.repeatDays),
            soundID: first.soundID,
            snoozeEnabled: first.snoozeEnabled,
            snoozeMinutes: first.snoozeMinutes,
            label: "  Shift  ",
            applyLabel: true
        )
        var library = AlarmLibrary()
        library.upsert(first)
        library.upsert(second)
        library.apply(patch, to: [first.id, second.id], now: now, calendar: calendar)
        XCTAssertEqual(library.alarm(first.id)?.label, "Shift")
        XCTAssertEqual(library.alarm(first.id)?.schedule, first.schedule)
        XCTAssertEqual(library.alarm(first.id)?.firesOnceAt, day)
        XCTAssertEqual(library.alarm(first.id)?.soundID, "classic")
        XCTAssertEqual(library.alarm(first.id)?.snoozeMinutes, 9)
        XCTAssertEqual(library.alarm(second.id)?.label, "Shift")
        XCTAssertEqual(library.alarm(second.id)?.schedule.hour, 18)
        XCTAssertEqual(library.alarm(second.id)?.schedule.minute, 5)
        XCTAssertEqual(library.alarm(second.id)?.schedule.repeatDays, [.sunday])
        XCTAssertEqual(library.alarm(second.id)?.soundID, "bell")
        XCTAssertEqual(library.alarm(second.id)?.snoozeEnabled, false)

        let leftAlone = BulkAlarmEdit.applying(
            BulkAlarmEdit.patch(
                from: first,
                hour: first.schedule.hour,
                minute: first.schedule.minute,
                repeatDays: Set(first.schedule.repeatDays),
                soundID: first.soundID,
                snoozeEnabled: first.snoozeEnabled,
                snoozeMinutes: first.snoozeMinutes,
                label: "Nope",
                applyLabel: false
            ),
            to: second,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(leftAlone, second)
    }

    func testUnchangedBulkEditCopiesNothingFromTheSeed() {
        let calendar = gmtCalendar()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 19, minute: 30))!
        let seed = alarm(
            hour: 19,
            minute: 30,
            group: nil,
            label: "Alarm",
            days: [.monday, .tuesday, .wednesday, .thursday, .friday],
            soundID: "classic"
        )
        var other = alarm(
            hour: 6,
            minute: 45,
            group: nil,
            label: "Work",
            days: [.saturday],
            soundID: "bell",
            snoozeEnabled: false,
            snoozeMinutes: 5,
            firesOnceAt: day
        )
        other.schedule = .oneShot(fireAt: day)
        let patch = BulkAlarmEdit.patch(
            from: seed,
            hour: 19,
            minute: 30,
            repeatDays: Set(seed.schedule.repeatDays),
            soundID: seed.soundID,
            snoozeEnabled: seed.snoozeEnabled,
            snoozeMinutes: seed.snoozeMinutes,
            label: seed.label,
            applyLabel: false
        )
        XCTAssertNil(patch.hour)
        XCTAssertNil(patch.minute)
        XCTAssertNil(patch.repeatDays)
        XCTAssertNil(patch.soundID)
        XCTAssertNil(patch.snoozeEnabled)
        XCTAssertNil(patch.snoozeMinutes)
        let updated = BulkAlarmEdit.applying(patch, to: other, now: now, calendar: calendar)
        XCTAssertEqual(updated, other)
    }

    func testOwnAlarmsAndSoundsCanBeRenamedAndDeleted() {
        var library = AlarmLibrary()
        let mine = alarm(hour: 6, group: nil, label: "Old")
        let remote = alarm(
            hour: 7,
            group: nil,
            label: "Theirs",
            origin: .remote(senderID: UUID(), senderName: "Akhi", commandID: UUID())
        )
        library.upsert(mine)
        library.upsert(remote)
        XCTAssertTrue(library.rename(alarmID: mine.id, to: "  Morning  "))
        XCTAssertEqual(library.alarm(mine.id)?.label, "Morning")
        XCTAssertFalse(library.rename(alarmID: remote.id, to: "Nope"))
        XCTAssertEqual(library.alarm(remote.id)?.label, "Theirs")

        let voice = CustomSound(id: "voice-1", displayName: "Wiadomość głosowa", filename: "voice-1.m4a")
        let imported = CustomSound(id: "file-1", displayName: "Song", filename: "file-1.caf")
        XCTAssertTrue(SoundLibraryEdit.isVoiceRecording(voice.id))
        XCTAssertFalse(SoundLibraryEdit.isVoiceRecording(imported.id))
        XCTAssertEqual(SoundLibraryEdit.renamed([voice], id: voice.id, to: "  Wakacje ")?.first?.displayName, "Wakacje")
        XCTAssertNil(SoundLibraryEdit.renamed([voice], id: voice.id, to: "   "))
        var using = mine
        using.soundID = voice.id
        XCTAssertEqual(SoundLibraryEdit.clearing(voice.id, in: [using]).first?.soundID, SoundCatalog.defaultID)
        XCTAssertTrue(SoundLibraryEdit.removed([voice, imported], id: voice.id).allSatisfy { $0.id != voice.id })
    }

    func testPausedContactDoesNotRingOrAcceptTheirAlarms() {
        let me = Participant(id: UUID(), displayName: "Mateusz")
        let friend = Participant(id: UUID(), displayName: "Akhi")
        var grant = share(owner: friend, grantee: me)
        grant.collaborationPaused = true
        grant.collaborationPausedAt = Date(timeIntervalSince1970: 20)
        grant.collaborationPausedBy = me.id
        let incoming = alarm(
            hour: 6,
            group: nil,
            label: "From Akhi",
            origin: .remote(senderID: friend.id, senderName: "Akhi", commandID: UUID())
        )
        let own = alarm(hour: 7, group: nil, label: "Mine")
        XCTAssertTrue(CollaborationPause.isPaused(profileID: me.id, otherID: friend.id, grants: [grant]))
        XCTAssertTrue(CollaborationPause.suppressesRinging(incoming, profileID: me.id, grants: [grant]))
        XCTAssertFalse(CollaborationPause.suppressesRinging(own, profileID: me.id, grants: [grant]))
        let scheduled = CollaborationPause.alarmsForSync([incoming, own], profileID: me.id, grants: [grant])
        XCTAssertEqual(scheduled.first?.isEnabled, false)
        XCTAssertEqual(scheduled.last?.isEnabled, true)
        let contact = SharingContact(
            id: friend.id.uuidString,
            name: "Akhi",
            memberID: friend.id,
            wakeGrantID: grant.id,
            hostedGrantID: nil,
            isPending: false
        )
        XCTAssertTrue(CollaborationPause.isPaused(contact: contact, profileID: me.id, grants: [grant]))

        var older = grant
        older.collaborationPaused = false
        older.collaborationPausedAt = Date(timeIntervalSince1970: 10)
        let kept = GrantRefreshMerge.merging(older, with: grant)
        XCTAssertEqual(kept.collaborationPaused, true)
        var newer = grant
        newer.collaborationPaused = false
        newer.collaborationPausedAt = Date(timeIntervalSince1970: 30)
        newer.collaborationPausedBy = me.id
        let resumed = GrantRefreshMerge.merging(newer, with: grant)
        XCTAssertEqual(resumed.collaborationPaused, false)
        XCTAssertEqual(resumed.collaborationPausedBy, me.id)
    }

    func testEachPersonOwnsTheirPauseFromEitherSideOfTheShare() {
        let me = Participant(id: UUID(), displayName: "Mateusz")
        let friend = Participant(id: UUID(), displayName: "Akhi")
        let mine = share(owner: me, grantee: friend)
        let theirs = share(owner: friend, grantee: me)
        let pausedAt = Date(timeIntervalSince1970: 20)
        let alsoAt = Date(timeIntervalSince1970: 40)
        var myCopy = CollaborationPauseLedger.recording(paused: true, at: pausedAt, by: me.id, on: mine)
        var theirCopy = CollaborationPauseLedger.recording(paused: true, at: pausedAt, by: me.id, on: theirs)
        XCTAssertEqual(CollaborationPause.side(profileID: me.id, otherID: friend.id, grants: [myCopy, theirCopy]), .mine)
        XCTAssertEqual(CollaborationPause.side(profileID: friend.id, otherID: me.id, grants: [myCopy, theirCopy]), .theirs)
        XCTAssertTrue(CollaborationPause.canChange(.mine))
        XCTAssertFalse(CollaborationPause.canChange(.theirs))
        XCTAssertEqual(CollaborationPause.footer(side: .mine, theirName: "Akhi"), String(localized: "sharing.pause.byMe"))
        let blamed = CollaborationPause.footer(side: .theirs, theirName: "Mateusz") ?? ""
        XCTAssertTrue(blamed.contains("Mateusz"))
        XCTAssertFalse(blamed.contains("Akhi"))
        myCopy = CollaborationPauseLedger.recording(paused: true, at: alsoAt, by: friend.id, on: myCopy)
        theirCopy = CollaborationPauseLedger.recording(paused: true, at: alsoAt, by: friend.id, on: theirCopy)
        XCTAssertEqual(CollaborationPause.side(profileID: me.id, otherID: friend.id, grants: [myCopy, theirCopy]), .both)
        XCTAssertEqual(CollaborationPause.side(profileID: friend.id, otherID: me.id, grants: [myCopy, theirCopy]), .both)
        XCTAssertTrue(CollaborationPauseLedger.marks(on: myCopy).contains { $0.by == me.id && $0.paused })
        XCTAssertTrue(CollaborationPauseLedger.marks(on: myCopy).contains { $0.by == friend.id && $0.paused })
        myCopy = CollaborationPauseLedger.recording(paused: false, at: Date(timeIntervalSince1970: 50), by: me.id, on: myCopy)
        theirCopy = CollaborationPauseLedger.recording(paused: false, at: Date(timeIntervalSince1970: 50), by: me.id, on: theirCopy)
        XCTAssertEqual(CollaborationPause.side(profileID: me.id, otherID: friend.id, grants: [myCopy, theirCopy]), .theirs)
        XCTAssertEqual(CollaborationPause.side(profileID: friend.id, otherID: me.id, grants: [myCopy, theirCopy]), .mine)
        let stale = mine
        let merged = GrantRefreshMerge.merging(stale, with: myCopy)
        XCTAssertEqual(CollaborationPause.side(profileID: me.id, otherID: friend.id, grants: [merged]), .theirs)
        let existing = UUID()
        XCTAssertTrue(CollaborationPause.shouldApply(action: .upsert, alarmID: existing, paused: true, alreadyOnPhone: [existing]))
        XCTAssertFalse(CollaborationPause.shouldApply(action: .upsert, alarmID: UUID(), paused: true, alreadyOnPhone: [existing]))
        XCTAssertTrue(CollaborationPause.shouldApply(action: .cancel, alarmID: UUID(), paused: true, alreadyOnPhone: []))
        XCTAssertTrue(SentAlarmResend.isBlocked(profileID: me.id, otherID: friend.id, grants: [myCopy, theirCopy]))
        XCTAssertFalse(SentAlarmResend.isBlocked(profileID: me.id, otherID: friend.id, grants: [mine, theirs]))
    }

    func testPauseBlocksOnlyNewAlarms() {
        let existing = UUID()
        let fresh = UUID()
        let onPhone: Set<UUID> = [existing]
        XCTAssertTrue(CollaborationPause.shouldApply(action: .upsert, alarmID: existing, paused: true, alreadyOnPhone: onPhone))
        XCTAssertTrue(CollaborationPause.shouldApply(action: .cancel, alarmID: existing, paused: true, alreadyOnPhone: onPhone))
        XCTAssertTrue(CollaborationPause.shouldApply(action: .setEnabled, alarmID: existing, paused: true, alreadyOnPhone: []))
        XCTAssertFalse(CollaborationPause.shouldApply(action: .upsert, alarmID: fresh, paused: true, alreadyOnPhone: onPhone))
        XCTAssertFalse(CollaborationPause.shouldApply(action: .upsert, alarmID: nil, paused: true, alreadyOnPhone: onPhone))
        XCTAssertFalse(CollaborationPause.shouldApply(action: .triggerNow, alarmID: fresh, paused: true, alreadyOnPhone: onPhone))
        XCTAssertTrue(CollaborationPause.shouldApply(action: .upsert, alarmID: fresh, paused: false, alreadyOnPhone: []))
        XCTAssertTrue(CollaborationPause.shouldApply(action: .triggerNow, alarmID: fresh, paused: false, alreadyOnPhone: []))
    }

    func testDeliveryStatusAndPendingRetry() {
        let commandID = UUID()
        XCTAssertNil(SentDelivery.status(latest: nil, acknowledged: nil))
        XCTAssertEqual(SentDelivery.status(latest: commandID, acknowledged: nil), .waiting)
        XCTAssertEqual(SentDelivery.status(latest: commandID, acknowledged: UUID()), .waiting)
        XCTAssertEqual(SentDelivery.status(latest: commandID, acknowledged: commandID), .delivered)
        let command = RemoteAlarmCommand(
            id: commandID,
            grantID: UUID(),
            senderID: UUID(),
            recipientID: UUID(),
            action: .cancel,
            createdAt: .now,
            alarm: nil,
            alarmID: UUID(),
            enabled: nil
        )
        let queued = PendingDelivery.enqueue(command, into: [])
        XCTAssertEqual(PendingDelivery.enqueue(command, into: queued), queued)
        XCTAssertTrue(PendingDelivery.removing(commandID, from: queued).isEmpty)
        XCTAssertEqual(SilentPushSubscription.privateID, "wakemeup-private-db")
        XCTAssertEqual(SilentPushSubscription.sharedID, "wakemeup-shared-db")
        XCTAssertTrue(SilentPushSubscription.sendsContentAvailable)
    }

    func testDeliveredCommandIDsDecodeWhenMissing() throws {
        let me = Participant(id: UUID(), displayName: "Mateusz")
        let grant = share(owner: me, grantee: nil)
        let data = try JSONEncoder().encode(grant)
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        object.removeValue(forKey: "deliveredCommandIDs")
        let stripped = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(ShareGrant.self, from: stripped)
        XCTAssertNil(decoded.deliveredCommandIDs)
    }

    func testGrantWithoutPauseFieldsStillDecodes() throws {
        let me = Participant(id: UUID(), displayName: "Mateusz")
        let grant = share(owner: me, grantee: nil)
        let data = try JSONEncoder().encode(grant)
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        object.removeValue(forKey: "collaborationPaused")
        object.removeValue(forKey: "collaborationPausedAt")
        object.removeValue(forKey: "collaborationPausedBy")
        let stripped = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(ShareGrant.self, from: stripped)
        XCTAssertNil(decoded.collaborationPaused)
        XCTAssertEqual(decoded.owner.displayName, "Mateusz")
    }

    func testVideoMessageStaysUnderThirtySecondsAndDropsWhenUploadFails() throws {
        XCTAssertEqual(VideoMessagePolicy.clamped(45), 30)
        XCTAssertEqual(VideoMessagePolicy.clamped(12), 12)
        XCTAssertFalse(VideoMessagePolicy.fits(byteCount: 0))
        XCTAssertTrue(VideoMessagePolicy.fits(byteCount: 1024))
        XCTAssertFalse(VideoMessagePolicy.fits(byteCount: VideoMessagePolicy.maxBytes + 1))
        XCTAssertEqual(
            OutgoingVideo.payload(recordName: "video-1", uploaded: true),
            OutgoingVideo.Payload(recordName: "video-1", warn: false)
        )
        XCTAssertEqual(
            OutgoingVideo.payload(recordName: "video-1", uploaded: false),
            OutgoingVideo.Payload(recordName: nil, warn: true)
        )
        XCTAssertEqual(
            OutgoingVideo.payload(recordName: nil, uploaded: false),
            OutgoingVideo.Payload(recordName: nil, warn: false)
        )
        let alarm = Alarm(
            id: UUID(),
            schedule: .oneShot(fireAt: Date(timeIntervalSince1970: 1)),
            label: "Clip",
            soundID: "classic",
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let data = try JSONEncoder().encode(alarm)
        var object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        object.removeValue(forKey: "videoFileID")
        let decoded = try JSONDecoder().decode(Alarm.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.videoFileID)
        let command = RemoteAlarmCommand(
            id: UUID(),
            grantID: UUID(),
            senderID: UUID(),
            recipientID: UUID(),
            action: .upsert,
            createdAt: Date(timeIntervalSince1970: 1),
            alarm: decoded,
            alarmID: nil,
            enabled: true
        )
        let commandData = try JSONEncoder().encode(command)
        var commandObject = try JSONSerialization.jsonObject(with: commandData) as! [String: Any]
        commandObject.removeValue(forKey: "videoRecordName")
        commandObject.removeValue(forKey: "soundRecordName")
        let decodedCommand = try JSONDecoder().decode(RemoteAlarmCommand.self, from: JSONSerialization.data(withJSONObject: commandObject))
        XCTAssertNil(decodedCommand.videoRecordName)
        XCTAssertNil(decodedCommand.soundRecordName)
    }

    func testAReceivedCustomToneIsCopiedIntoLibrarySounds() throws {
        let id = "15FF7945-F4AA-402A-AD52-7B6A60C7F1D8"
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        try Data("tone-bytes".utf8).write(to: source)
        let sound = try SharedToneFiles.install(from: source, soundID: id, displayName: "Akhi")
        XCTAssertEqual(sound.id, id)
        XCTAssertEqual(sound.displayName, "Akhi")
        XCTAssertEqual(sound.filename, "\(id).caf")
        let stored = try SoundFiles.librarySoundsDirectory().appendingPathComponent(sound.filename)
        XCTAssertEqual(try Data(contentsOf: stored), Data("tone-bytes".utf8))
        XCTAssertEqual(SoundFiles.alarmKitName(for: id, customSounds: [sound]), sound.filename)
        try? FileManager.default.removeItem(at: source)
        try? FileManager.default.removeItem(at: stored)
    }

    private func share(owner: Participant, grantee: Participant?) -> ShareGrant {
        ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/abc",
            secret: "s",
            owner: owner,
            grantee: grantee,
            state: grantee == nil ? .pending : .active,
            createdAt: Date(timeIntervalSince1970: 1),
            cloudKitRootRecordName: "root",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "__defaultOwner__"
        )
    }

    private func alarm(
        hour: Int,
        minute: Int = 0,
        group: UUID?,
        label: String,
        days: [Weekday] = [.monday],
        soundID: String = "classic",
        snoozeEnabled: Bool = true,
        snoozeMinutes: Int = 9,
        firesOnceAt: Date? = nil,
        origin: AlarmOrigin = .local
    ) -> Alarm {
        Alarm(
            id: UUID(),
            schedule: .wallClock(hour: hour, minute: minute, repeatDays: days),
            label: label,
            soundID: soundID,
            snoozeEnabled: snoozeEnabled,
            snoozeMinutes: snoozeMinutes,
            isEnabled: true,
            groupID: group,
            songLink: nil,
            firesOnceAt: firesOnceAt,
            origin: origin,
            resumeWhenGroupEnables: nil
        )
    }

    private func gmtCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
}

final class NapCalendarTests: XCTestCase {
    func testSpokenAlarmUsesTheClockTimeAndAContactMatchPrefersSomeoneYouCanWake() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let spoken = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 6, minute: 30))!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 5, minute: 0))!
        let alarm = SpokenAlarm.make(at: spoken, now: now, calendar: calendar)
        XCTAssertEqual(alarm.schedule.hour, 6)
        XCTAssertEqual(alarm.schedule.minute, 30)
        XCTAssertEqual(alarm.schedule.repeatDays, [])
        XCTAssertNotNil(alarm.firesOnceAt)
        let akhi = SharingContact(id: "akhi", name: "Akhi", memberID: UUID(), wakeGrantID: UUID(), hostedGrantID: nil, isPending: false)
        let other = SharingContact(id: "ola", name: "Ola", memberID: UUID(), wakeGrantID: nil, hostedGrantID: UUID(), isPending: false)
        XCTAssertEqual(SpokenContactMatch.match(name: "akhi", contacts: [other, akhi])?.id, "akhi")
        XCTAssertEqual(SpokenContactMatch.match(name: "  AKHI ", contacts: [akhi])?.wakeGrantID, akhi.wakeGrantID)
        XCTAssertNil(SpokenContactMatch.match(name: "   ", contacts: [akhi]))
    }

    func testNapIsAOneShotAtTheChosenLength() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let alarm = NapAlarm.make(minutes: 15, now: now, id: UUID())
        guard case let .oneShot(fireAt) = alarm.schedule else {
            return XCTFail("A nap is a one-time alarm")
        }
        XCTAssertEqual(fireAt.timeIntervalSince(now), 15 * 60, accuracy: 0.1)
        XCTAssertEqual(alarm.countdownLead, nil)
        XCTAssertFalse(alarm.snoozeEnabled)
        XCTAssertEqual(NapSettings.presets, [10, 15, 20, 30, 45, 60])
        XCTAssertEqual(NapSettings.clamped(7), 7)
        XCTAssertEqual(NapSettings.clamped(15), 15)
        XCTAssertEqual(NapSettings.clamped(200), 180)
        XCTAssertEqual(NapCountdown.clock(75), "01:15")
        XCTAssertEqual(NapCountdown.clock(15 * 60), "15:00")
        let defaults = UserDefaults(suiteName: "nap-\(UUID().uuidString)")!
        XCTAssertEqual(NapSettings.minutes(in: defaults), NapSettings.defaultMinutes)
        NapSettings.setMinutes(30, in: defaults)
        XCTAssertEqual(NapSettings.minutes(in: defaults), 30)
        XCTAssertEqual(NapFailure.message(authorization: .authorized, scheduleFailure: nil), nil)
        XCTAssertEqual(NapFailure.message(authorization: .authorized, scheduleFailure: "AlarmKit"), "AlarmKit")
        XCTAssertNotNil(NapFailure.message(authorization: .denied, scheduleFailure: nil))
        let snoozeDefaults = UserDefaults(suiteName: "snooze-\(UUID().uuidString)")!
        XCTAssertEqual(DefaultSnooze.minutes(in: snoozeDefaults), DefaultSnooze.fallback)
        DefaultSnooze.setMinutes(12, in: snoozeDefaults)
        XCTAssertEqual(DefaultSnooze.minutes(in: snoozeDefaults), 12)
        XCTAssertEqual(NapSettings.minutes(in: snoozeDefaults), NapSettings.defaultMinutes)
    }

    func testNewAlarmsUseTheChosenSoundAndExistingOnesKeepTheirs() {
        let defaults = UserDefaults(suiteName: "default-sound-\(UUID().uuidString)")!
        XCTAssertEqual(DefaultAlarmSound.soundID(in: defaults), SoundCatalog.defaultID)
        XCTAssertNotEqual(DefaultAlarmSound.key, NapSettings.soundKey)
        DefaultAlarmSound.setSoundID("bell", in: defaults)
        XCTAssertEqual(DefaultAlarmSound.soundID(in: defaults), "bell")
        DefaultAlarmSound.setSoundID("   ", in: defaults)
        XCTAssertEqual(DefaultAlarmSound.soundID(in: defaults), SoundCatalog.defaultID)
        XCTAssertEqual(DefaultAlarmSound.resolved("bell", availableCustomIDs: []), "bell")
        XCTAssertEqual(DefaultAlarmSound.resolved("voice-mine", availableCustomIDs: ["voice-mine"]), "voice-mine")
        XCTAssertEqual(DefaultAlarmSound.resolved("voice-gone", availableCustomIDs: []), SoundCatalog.defaultID)
        XCTAssertEqual(DefaultAlarmSound.resolved("  ", availableCustomIDs: ["voice-mine"]), SoundCatalog.defaultID)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 8, minute: 0))!
        let existing = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 7, minute: 0, repeatDays: [.saturday]),
            label: "Already set",
            soundID: "chime",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let draft = AlarmDraft.makeNew(now: now, calendar: calendar, snoozeMinutes: 9, soundID: "bell")
        XCTAssertEqual(draft.soundID, "bell")
        XCTAssertEqual(existing.soundID, "chime")
        XCTAssertEqual(AlarmDraft.makeNew().soundID, SoundCatalog.defaultID)
        let spoken = SpokenAlarm.make(at: now, now: now, calendar: calendar, soundID: "rise")
        XCTAssertEqual(spoken.soundID, "rise")
        XCTAssertEqual(SpokenAlarm.make(at: now, now: now, calendar: calendar).soundID, SoundCatalog.defaultID)
        let dated = CalendarAlarmDraft(day: now, calendar: calendar, soundID: "pulse")
        XCTAssertEqual(dated.soundID, "pulse")
        XCTAssertEqual(CalendarAlarmDraft(day: now, calendar: calendar).soundID, SoundCatalog.defaultID)
        XCTAssertEqual(NapAlarm.make(minutes: 10, soundID: "birds", now: now).soundID, "birds")
        XCTAssertEqual(NapSettings.soundID(in: defaults), SoundCatalog.defaultID)
    }

    func testNewAlarmsReadTheStoredSoundAndDeletingAVoiceDoesNotPreview() {
        let defaults = UserDefaults(suiteName: "fresh-sound-\(UUID().uuidString)")!
        DefaultAlarmSound.setSoundID("morning", in: defaults)
        let chosen = DefaultAlarmSound.forNewAlarm(in: defaults, availableCustomIDs: ["voice-akhi"])
        XCTAssertEqual(chosen, "morning")
        DefaultAlarmSound.setSoundID("voice-akhi", in: defaults)
        XCTAssertEqual(DefaultAlarmSound.forNewAlarm(in: defaults, availableCustomIDs: ["voice-akhi"]), "voice-akhi")
        XCTAssertEqual(DefaultAlarmSound.forNewAlarm(in: defaults, availableCustomIDs: []), SoundCatalog.defaultID)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 9, minute: 0))!
        let sound = DefaultAlarmSound.forNewAlarm(in: defaults, availableCustomIDs: ["voice-akhi"])
        XCTAssertEqual(AlarmDraft.makeNew(now: now, calendar: calendar, soundID: sound).soundID, sound)
        XCTAssertEqual(SpokenAlarm.make(at: now, now: now, calendar: calendar, soundID: sound).soundID, sound)
        XCTAssertEqual(CalendarAlarmDraft(day: now, calendar: calendar, soundID: sound).soundID, sound)
        XCTAssertEqual(VoiceRemoval.sound(afterClearing: "voice-akhi", fallback: sound), sound)
        XCTAssertEqual(VoiceRemoval.sound(afterClearing: "chime", fallback: sound), "chime")
        XCTAssertFalse(SoundChoicePreview.plays(whenPickerChanges: false))
        XCTAssertTrue(SoundChoicePreview.plays(whenPickerChanges: true))
    }

    func testCustomRingtoneStaysTheDefaultWhenCreatingAlarms() {
        let uuid = "A1B2C3D4-E5F6-7890-ABCD-EF1234567890"
        let library: Set<String> = [uuid, "voice-akhi"]
        let defaults = UserDefaults(suiteName: "custom-default-\(UUID().uuidString)")!

        DefaultAlarmSound.setSoundID(uuid, in: defaults)
        XCTAssertEqual(DefaultAlarmSound.forNewAlarm(in: defaults, availableCustomIDs: library), uuid)

        DefaultAlarmSound.setSoundID(uuid.lowercased(), in: defaults)
        XCTAssertEqual(DefaultAlarmSound.resolved(uuid.lowercased(), availableCustomIDs: library), uuid)
        XCTAssertEqual(DefaultAlarmSound.forNewAlarm(in: defaults, availableCustomIDs: library), uuid)

        DefaultAlarmSound.setSoundID("custom-\(uuid.lowercased())", in: defaults)
        XCTAssertEqual(DefaultAlarmSound.forNewAlarm(in: defaults, availableCustomIDs: library), uuid)
        XCTAssertEqual(
            DefaultAlarmSound.resolved("custom-\(uuid)", availableCustomIDs: ["custom-\(uuid)"]),
            "custom-\(uuid)"
        )
        XCTAssertEqual(DefaultAlarmSound.resolved("VOICE-AKHI", availableCustomIDs: library), "voice-akhi")
        XCTAssertEqual(DefaultAlarmSound.resolved("BELL", availableCustomIDs: []), "bell")
        XCTAssertEqual(DefaultAlarmSound.resolved("custom-\(uuid)", availableCustomIDs: []), SoundCatalog.defaultID)
        XCTAssertFalse(DefaultAlarmSound.persists(SoundCatalog.defaultID, replacing: "custom-\(uuid)"))
        XCTAssertTrue(DefaultAlarmSound.persists(uuid, replacing: "custom-\(uuid.lowercased())"))
        XCTAssertFalse(DefaultAlarmSound.persists(uuid, replacing: uuid))
        XCTAssertTrue(DefaultAlarmSound.persists(SoundCatalog.defaultID, replacing: "CLASSIC"))

        let options = SoundMenu.optionIDs(
            bundled: SoundCatalog.bundled.map(\.id),
            voiceIDs: ["voice-akhi"],
            importedIDs: [uuid]
        )
        XCTAssertEqual(options.first, SoundCatalog.defaultID)
        XCTAssertEqual(options.last, uuid)
        XCTAssertEqual(SoundMenu.tag(stored: "custom-\(uuid.lowercased())", options: options), uuid)
        XCTAssertNotEqual(SoundMenu.tag(stored: uuid, options: options), SoundCatalog.defaultID)
        XCTAssertEqual(SoundMenu.tag(stored: "CLASSIC", options: options), SoundCatalog.defaultID)
        XCTAssertEqual(
            SettingsSoundImport.defaultSoundID(afterImporting: uuid, currentDefault: uuid),
            uuid
        )

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 7, minute: 30))!
        let sound = DefaultAlarmSound.forNewAlarm(in: defaults, availableCustomIDs: library)
        XCTAssertEqual(AlarmDraft.makeNew(now: now, calendar: calendar, soundID: sound).soundID, uuid)
        XCTAssertEqual(SpokenAlarm.make(at: now, now: now, calendar: calendar, soundID: sound).soundID, uuid)
        XCTAssertEqual(CalendarAlarmDraft(day: now, calendar: calendar, soundID: sound).soundID, uuid)
        XCTAssertEqual(
            DefaultSoundRestore.resolved(stored: "custom-\(uuid.lowercased())", customIDs: library, backupKnown: true),
            uuid
        )
        XCTAssertEqual(
            DefaultSoundRestore.resolved(stored: "custom-\(uuid)", customIDs: [], backupKnown: false),
            "custom-\(uuid)"
        )
        XCTAssertEqual(
            DefaultSoundRestore.resolved(stored: "custom-\(uuid)", customIDs: [], backupKnown: true),
            SoundCatalog.defaultID
        )

        let tone = CustomSound(id: uuid, displayName: "Budzik 1", filename: "\(uuid).caf")
        XCTAssertEqual(SoundFiles.alarmKitName(for: "custom-\(uuid.lowercased())", customSounds: [tone]), "\(uuid).caf")
        XCTAssertTrue(SharedAlarmTone.isImported("custom-\(uuid.lowercased())", customSounds: [tone]))
        XCTAssertEqual(SharedAlarmTone.ringingFilename(soundID: uuid.lowercased(), customSounds: [tone]), "\(uuid).caf")
        XCTAssertFalse(SharedAlarmTone.isImported(uuid, customSounds: []))
    }

    func testNapSessionStaysOutOfTheAlarmList() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let session = NapSession.make(minutes: 15, soundID: "classic", now: now)
        XCTAssertEqual(session.fireAt.timeIntervalSince(now), 15 * 60, accuracy: 0.1)
        XCTAssertTrue(session.isRunning(at: now.addingTimeInterval(10)))
        XCTAssertFalse(session.isRunning(at: session.fireAt))
        XCTAssertEqual(NapCountdown.remaining(until: session.fireAt, now: now), 15 * 60, accuracy: 0.1)

        let defaults = UserDefaults(suiteName: "nap-session-\(UUID().uuidString)")!
        NapSessionStore.save(session, to: defaults)
        XCTAssertEqual(NapSessionStore.load(from: defaults, now: now.addingTimeInterval(30))?.id, session.id)
        let finished = NapSessionStore.load(from: defaults, now: session.fireAt.addingTimeInterval(1))
        XCTAssertEqual(finished?.id, session.id)
        XCTAssertFalse(finished?.isRunning(at: session.fireAt.addingTimeInterval(1)) ?? true)

        let nap = session.alarm()
        let oldNap = Alarm(
            id: UUID(),
            schedule: .oneShot(fireAt: now.addingTimeInterval(600)),
            label: "Drzemka",
            soundID: "classic",
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            note: nil,
            countdownLead: 600,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let meeting = Alarm(
            id: UUID(),
            schedule: .oneShot(fireAt: now.addingTimeInterval(3600)),
            label: "Meeting",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            note: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let cleaned = NapListCleanup.removing(from: [nap, oldNap, meeting], sessionID: session.id)
        XCTAssertEqual(cleaned.map(\.id), [meeting.id])
        XCTAssertEqual(
            NapListCleanup.idsToCancel(in: [nap, oldNap], sessionID: session.id, legacyID: oldNap.id),
            [oldNap.id]
        )
    }

    func testNapEndNeverLeavesAnEmptyRingingCover() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let session = NapSession.make(minutes: 20, soundID: "classic", now: now)
        let idle = RingingOverlayState(ringingID: nil, held: nil, nap: session)

        let firing = RingingOverlay.apply(
            alerting: [session.id],
            state: idle,
            now: session.fireAt,
            libraryAlarm: { _ in nil },
            calendarAlarm: { _ in nil }
        )
        XCTAssertEqual(firing.ringingID, session.id)
        XCTAssertEqual(firing.held?.id, session.id)
        XCTAssertNil(firing.nap)
        XCTAssertNotNil(firing.presentedAlarm(libraryAlarm: { _ in nil }, calendarAlarm: { _ in nil }))

        let stopped = RingingOverlay.apply(
            alerting: [],
            state: firing,
            now: session.fireAt.addingTimeInterval(5),
            libraryAlarm: { _ in nil },
            calendarAlarm: { _ in nil }
        )
        XCTAssertNil(stopped.ringingID)
        XCTAssertNil(stopped.held)
        XCTAssertNil(stopped.presentedAlarm(libraryAlarm: { _ in nil }, calendarAlarm: { _ in nil }))

        let relaunched = RingingOverlayState(ringingID: nil, held: nil, nap: session)
        let unknown = UUID()
        let unresolved = RingingOverlay.apply(
            alerting: [unknown],
            state: relaunched,
            now: session.fireAt,
            libraryAlarm: { _ in nil },
            calendarAlarm: { _ in nil }
        )
        XCTAssertNil(unresolved.ringingID, "An alarm id with nothing to draw must not present a cover")
        XCTAssertNil(unresolved.presentedAlarm(libraryAlarm: { _ in nil }, calendarAlarm: { _ in nil }))
        XCTAssertNil(unresolved.nap)

        let duringNap = RingingOverlay.apply(
            alerting: [unknown],
            state: idle,
            now: now.addingTimeInterval(30),
            libraryAlarm: { _ in nil },
            calendarAlarm: { _ in nil }
        )
        XCTAssertEqual(duringNap.nap?.id, session.id)
        XCTAssertNil(duringNap.ringingID)

        let running = RingingOverlay.apply(
            alerting: [],
            state: idle,
            now: now.addingTimeInterval(30),
            libraryAlarm: { _ in nil },
            calendarAlarm: { _ in nil }
        )
        XCTAssertEqual(running.nap?.id, session.id)
        XCTAssertNil(running.ringingID)

        let meeting = Alarm(
            id: UUID(),
            schedule: .wallClock(hour: 7, minute: 0, repeatDays: [.monday]),
            label: "Meeting",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let listed = RingingOverlay.apply(
            alerting: [meeting.id],
            state: RingingOverlayState(),
            now: now,
            libraryAlarm: { $0 == meeting.id ? meeting : nil },
            calendarAlarm: { _ in nil }
        )
        XCTAssertEqual(listed.presentedAlarm(libraryAlarm: { $0 == meeting.id ? meeting : nil }, calendarAlarm: { _ in nil })?.id, meeting.id)

        let blank = RingingOverlayState(ringingID: unknown, held: nil, nap: nil)
        XCTAssertNil(blank.presentedAlarm(libraryAlarm: { _ in nil }, calendarAlarm: { _ in nil }))
    }

    func testOneTimeCalendarAlarmsLeaveAndStayOutOfTheAlarmList() {
        let calendar = gregorian()
        let now = moment(2026, 11, 25, 8, 0, calendar)
        let future = sample(year: 2026, month: 11, day: 25, hour: 9, minute: 30, rule: .once, label: "Dentist")
        let past = sample(year: 2026, month: 11, day: 24, hour: 9, minute: 0, rule: .once, label: "Gone")
        XCTAssertEqual(future.nextFire(from: now, calendar: calendar), moment(2026, 11, 25, 9, 30, calendar))
        XCTAssertNil(past.nextFire(from: now, calendar: calendar))
        XCTAssertTrue(CalendarFire.shouldRemove(past, now: now, calendar: calendar, hasRung: false))
        XCTAssertFalse(CalendarFire.shouldRemove(future, now: now, calendar: calendar, hasRung: false))
        XCTAssertTrue(CalendarFire.shouldRemove(future, now: now, calendar: calendar, hasRung: true))
        let kept = CalendarFire.keeping([future, past], now: now, calendar: calendar, rungIDs: [])
        XCTAssertEqual(kept.map(\.label), ["Dentist"])
        let scheduled = CalendarFire.scheduled(kept, now: now, calendar: calendar)
        XCTAssertEqual(scheduled.map(\.id), [future.id])
        XCTAssertTrue(AlarmLibrary().alarms.isEmpty)
    }

    func testRepeatingCalendarAlarmsStayAndFindTheNextDate() {
        let calendar = gregorian()
        let morning = moment(2026, 11, 25, 6, 0, calendar)
        let weekly = sample(year: 2026, month: 11, day: 25, hour: 7, minute: 0, rule: .weekly, label: "Weekly")
        XCTAssertEqual(weekly.nextFire(from: morning, calendar: calendar), moment(2026, 11, 25, 7, 0, calendar))
        XCTAssertEqual(
            weekly.nextFire(from: moment(2026, 11, 25, 8, 0, calendar), calendar: calendar),
            moment(2026, 12, 2, 7, 0, calendar)
        )
        XCTAssertFalse(CalendarFire.shouldRemove(weekly, now: morning, calendar: calendar, hasRung: true))
        XCTAssertTrue(weekly.occurs(on: moment(2026, 12, 2, 12, 0, calendar), calendar: calendar))
        XCTAssertFalse(weekly.occurs(on: moment(2026, 11, 24, 12, 0, calendar), calendar: calendar))

        let monthly = sample(year: 2026, month: 1, day: 31, hour: 9, minute: 0, rule: .monthly, label: "Month")
        XCTAssertEqual(
            monthly.nextFire(from: moment(2026, 2, 1, 0, 0, calendar), calendar: calendar),
            moment(2026, 2, 28, 9, 0, calendar)
        )
        XCTAssertFalse(CalendarFire.shouldRemove(monthly, now: morning, calendar: calendar, hasRung: true))

        let yearly = sample(year: 2024, month: 2, day: 29, hour: 8, minute: 15, rule: .yearly, label: "Year")
        XCTAssertEqual(
            yearly.nextFire(from: moment(2025, 3, 1, 0, 0, calendar), calendar: calendar),
            moment(2026, 2, 28, 8, 15, calendar)
        )
    }

    func testMonthGridFollowsTheFirstWeekday() {
        var calendar = gregorian()
        calendar.firstWeekday = 2
        let cells = CalendarGrid.cells(monthContaining: moment(2026, 11, 15, 0, 0, calendar), calendar: calendar)
        XCTAssertEqual(cells.count % 7, 0)
        XCTAssertFalse(cells[0].inMonth)
        XCTAssertTrue(cells[6].inMonth)
        XCTAssertEqual(calendar.component(.day, from: cells[6].date), 1)
    }

    func testSavedLibraryWithoutCalendarAlarmsDecodes() throws {
        let profile = Participant(id: UUID(), displayName: "Maja")
        let snapshot = LibrarySnapshot.empty(profile: profile)
        let encoder = JSONEncoder()
        var object = try JSONSerialization.jsonObject(with: encoder.encode(snapshot)) as! [String: Any]
        object.removeValue(forKey: "calendarAlarms")
        let decoded = try JSONDecoder().decode(LibrarySnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(decoded.calendarAlarms.isEmpty)
    }

    private func gregorian() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func moment(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func sample(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        rule: CalendarRepeat,
        label: String
    ) -> CalendarAlarm {
        CalendarAlarm(
            id: UUID(),
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            repeatRule: rule,
            label: label,
            soundID: "classic",
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: true
        )
    }
}

final class DemoScreenshotTests: XCTestCase {
    func testDemoDataFillsEveryStoreScreenAndStaysOutOfTheRealLibrary() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 9, minute: 41))!
        let snapshot = DemoData.storeSnapshot(now: now, calendar: calendar)
        let names = ContactRoster.contacts(profileID: snapshot.profile.id, grants: snapshot.permissions.grants).map(\.name)
        XCTAssertEqual(names, ["Akhi", "Mama", "Ola", "Tomek"])
        XCTAssertTrue(ContactRoster.contacts(profileID: snapshot.profile.id, grants: snapshot.permissions.grants).allSatisfy { $0.wakeGrantID != nil })
        XCTAssertEqual(snapshot.library.groups.first?.id, DemoData.weekdaysID)
        XCTAssertEqual(snapshot.library.groups.dropFirst().first?.id, DemoData.weekendID)
        let loved = snapshot.library.alarm(DemoData.lovedOneAlarmID)
        XCTAssertEqual(loved?.label, "Akhi")
        XCTAssertEqual(loved?.soundID, DemoData.voiceSoundID)
        XCTAssertEqual(loved?.videoFileID, DemoData.videoID)
        let ringing = snapshot.library.alarm(DemoData.ringingAlarmID)
        XCTAssertEqual(ringing?.origin.senderName, "Akhi")
        XCTAssertFalse(ringing?.note?.isEmpty ?? true)
        XCTAssertEqual(snapshot.sentAlarms.map(\.recipientName), ["Ola", "Tomek"])
        XCTAssertEqual(snapshot.calendarAlarms.count, 4)
        XCTAssertTrue(snapshot.calendarAlarms.contains { $0.occurs(on: now, calendar: calendar) })
        let session = DemoData.napSession(now: now)
        XCTAssertTrue(session.isRunning(at: now))
        XCTAssertEqual(session.minutes, 10)
        let firstUse = DemoTenure.firstUse(now: now, calendar: calendar)
        XCTAssertTrue(SupportMilestone.oneYear.isUnlocked(firstUse: firstUse, now: now, calendar: calendar))
        XCTAssertFalse(SupportMilestone.twoYears.isUnlocked(firstUse: firstUse, now: now, calendar: calendar))
        let wav = DemoMedia.wavData(seconds: 12)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertGreaterThan(wav.count, 12 * 8_000)
    }
}

final class PickedVideoFileTests: XCTestCase {
    func testCameraFileIsCopiedBeforeThePickerDeletesIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let inbox = root.appendingPathComponent("Inbox", isDirectory: true)
        let source = root.appendingPathComponent("capture.mov")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("video-bytes".utf8).write(to: source)
        let copy = try PickedVideoFile.durableCopy(of: source, inbox: inbox)
        try FileManager.default.removeItem(at: source)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: copy), Data("video-bytes".utf8))
        XCTAssertEqual(copy.pathExtension, "mov")
        try FileManager.default.removeItem(at: root)
    }

    func testStoppingAVideoAlarmIsAnnouncedOnceAndASnoozeIsNot() {
        let id = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let due = VideoNoticeArm(alarmID: id, videoFileID: "video-clip", label: "Morning", fireAt: now.addingTimeInterval(-60))
        let held = VideoMessageNotice.noticesDue(arms: [due], alerting: [id], countingDown: [], now: now)
        XCTAssertTrue(held.post.isEmpty)
        XCTAssertEqual(held.keep, [due])
        let snoozed = VideoMessageNotice.noticesDue(arms: [due], alerting: [], countingDown: [id], now: now)
        XCTAssertTrue(snoozed.post.isEmpty)
        XCTAssertEqual(snoozed.keep, [due])
        let stopped = VideoMessageNotice.noticesDue(arms: [due], alerting: [], countingDown: [], now: now)
        XCTAssertEqual(stopped.post, [due])
        XCTAssertTrue(stopped.keep.isEmpty)
        let stale = VideoMessageNotice.noticesDue(
            arms: [due],
            alerting: [],
            countingDown: [],
            now: now.addingTimeInterval(VideoMessageNotice.staleAfter + 1)
        )
        XCTAssertTrue(stale.post.isEmpty)
        XCTAssertTrue(stale.keep.isEmpty)
        let tomorrow = VideoNoticeArm(alarmID: id, videoFileID: "video-clip", label: "Morning", fireAt: now.addingTimeInterval(86_400))
        let waiting = VideoMessageNotice.noticesDue(arms: [tomorrow], alerting: [], countingDown: [], now: now)
        XCTAssertTrue(waiting.post.isEmpty)
        XCTAssertEqual(waiting.keep, [tomorrow])
    }

    func testAPassedVideoFireStaysArmedUntilItIsAnnounced() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 8, minute: 0))!
        let id = UUID()
        let passed = VideoNoticeArm(
            alarmID: id,
            videoFileID: "video-clip",
            label: "Morning",
            fireAt: now.addingTimeInterval(-120)
        )
        let alarm = Alarm(
            id: id,
            schedule: .wallClock(hour: 7, minute: 58, repeatDays: [.saturday]),
            label: "Morning",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            videoFileID: "video-clip",
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        let next = VideoMessageNotice.arms(for: [alarm], now: now, calendar: calendar)
        XCTAssertEqual(next.count, 1)
        XCTAssertGreaterThan(next[0].fireAt, now)
        let merged = VideoMessageNotice.merge(existing: [passed], scheduled: next, now: now)
        XCTAssertEqual(merged, [passed])
        let ringing = VideoMessageNotice.noteRinging(
            arms: merged,
            alarmID: id,
            videoFileID: "video-clip",
            label: "Morning",
            now: now
        )
        XCTAssertEqual(ringing, [passed])
        let added = VideoMessageNotice.noteRinging(
            arms: [],
            alarmID: id,
            videoFileID: "video-clip",
            label: "Morning",
            now: now
        )
        XCTAssertEqual(added.first?.fireAt, now)
        let later = VideoNoticeArm(alarmID: id, videoFileID: "video-clip", label: "Morning", fireAt: now.addingTimeInterval(3_600))
        let pinned = VideoMessageNotice.noteRinging(
            arms: [later],
            alarmID: id,
            videoFileID: "video-clip",
            label: "Morning",
            now: now
        )
        XCTAssertEqual(pinned.first?.fireAt, now)
        var disabled = alarm
        disabled.isEnabled = false
        disabled.videoFileID = "voice-nope"
        XCTAssertTrue(VideoMessageNotice.arms(for: [disabled], now: now, calendar: calendar).isEmpty)
        XCTAssertFalse(VideoMessageNotice.shouldPost(videoFileID: nil))
        XCTAssertFalse(VideoMessageNotice.shouldPost(videoFileID: "voice-nope"))
        XCTAssertTrue(VideoMessageNotice.shouldPost(videoFileID: "video-clip"))
        let defaults = UserDefaults(suiteName: "video-notice-\(UUID().uuidString)")!
        VideoMessageNotice.save([passed], defaults: defaults)
        XCTAssertEqual(VideoMessageNotice.load(defaults: defaults), [passed])
        VideoMessageNotice.save([], defaults: defaults)
        XCTAssertTrue(VideoMessageNotice.load(defaults: defaults).isEmpty)
        XCTAssertEqual(VideoMessageNotice.identifier(alarmID: id), "video-message-\(id.uuidString)")
    }

    func testStoppingAReceivedVideoAlarmFindsTheClipEvenAfterTheAlarmIsGone() {
        let id = UUID()
        let sender = UUID()
        let alarm = Alarm(
            id: id,
            schedule: .wallClock(hour: 7, minute: 0, repeatDays: []),
            label: "From Akhi",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            videoFileID: "video-clip",
            origin: .remote(senderID: sender, senderName: "Akhi", commandID: UUID()),
            resumeWhenGroupEnables: nil
        )
        let file = URL(fileURLWithPath: "/tmp/video-clip.mp4")
        let ready = VideoMessageNotice.stopReport(
            alarmID: id,
            alarms: [alarm],
            arms: [],
            fileURL: { $0 == "video-clip" ? file : nil },
            byteCount: { _ in 1_200 }
        )
        XCTAssertTrue(ready.shouldPost)
        XCTAssertTrue(ready.assetPresent)
        XCTAssertEqual(ready.byteCount, 1_200)
        XCTAssertEqual(ready.path, file.path)
        XCTAssertTrue(ready.logLine.contains("asset present"))
        let stored = VideoNoticeArm(alarmID: id, videoFileID: "video-clip", label: "From Akhi", fireAt: Date())
        let gone = VideoMessageNotice.stopReport(
            alarmID: id,
            alarms: [],
            arms: [stored],
            fileURL: { _ in file },
            byteCount: { _ in 800 }
        )
        XCTAssertTrue(gone.shouldPost)
        XCTAssertEqual(gone.videoFileID, "video-clip")
        XCTAssertEqual(gone.label, "From Akhi")
        let missing = VideoMessageNotice.stopReport(
            alarmID: id,
            alarms: [alarm],
            arms: [],
            fileURL: { _ in nil },
            byteCount: { _ in 0 }
        )
        XCTAssertFalse(missing.shouldPost)
        XCTAssertEqual(missing.reason, "asset missing")
        XCTAssertTrue(missing.logLine.contains("asset missing"))
        let plain = VideoMessageNotice.stopReport(
            alarmID: UUID(),
            alarms: [],
            arms: [],
            fileURL: { _ in nil },
            byteCount: { _ in 0 }
        )
        XCTAssertEqual(plain.reason, "no alarm and no stored arm")
    }
}

final class EditorDraftSessionTests: XCTestCase {
    func testCameraDismissalDoesNotDropTheOpenDraft() {
        let draft = AlarmDraft.makeNew()
        XCTAssertEqual(
            EditorDraftSession.draft(current: draft, proposed: nil, capturingVideo: true)?.id,
            draft.id
        )
        XCTAssertNil(EditorDraftSession.draft(current: draft, proposed: nil, capturingVideo: false))
        let replacement = AlarmDraft.makeNew()
        XCTAssertEqual(
            EditorDraftSession.draft(current: draft, proposed: replacement, capturingVideo: true)?.id,
            replacement.id
        )
    }
}

final class OnboardingStoreTests: XCTestCase {
    func testWelcomeAndTipsAreShownOnceAndStayHiddenInDemo() {
        let defaults = UserDefaults(suiteName: "onboarding-\(UUID().uuidString)")!
        XCTAssertTrue(OnboardingStore.shouldShowWelcome(demo: false, defaults: defaults))
        XCTAssertFalse(OnboardingStore.shouldShowWelcome(demo: true, defaults: defaults))
        XCTAssertFalse(OnboardingStore.shouldOfferGroupTip(demo: false, defaults: defaults))

        OnboardingStore.markWelcomeSeen(defaults: defaults)
        XCTAssertFalse(OnboardingStore.shouldShowWelcome(demo: false, defaults: defaults))
        XCTAssertTrue(OnboardingStore.shouldShowGroupTip(demo: false, defaults: defaults))
        XCTAssertTrue(OnboardingStore.shouldShowVoiceTip(demo: false, defaults: defaults))
        XCTAssertFalse(OnboardingStore.shouldShowGroupTip(demo: true, defaults: defaults))
        XCTAssertFalse(OnboardingStore.shouldShowVoiceTip(demo: true, defaults: defaults))

        OnboardingStore.markGroupTipSeen(defaults: defaults)
        XCTAssertFalse(OnboardingStore.shouldShowGroupTip(demo: false, defaults: defaults))
        XCTAssertFalse(OnboardingStore.shouldOfferGroupTip(demo: false, defaults: defaults))
        XCTAssertTrue(OnboardingStore.shouldShowVoiceTip(demo: false, defaults: defaults))

        OnboardingStore.markVoiceTipSeen(defaults: defaults)
        XCTAssertFalse(OnboardingStore.shouldShowVoiceTip(demo: false, defaults: defaults))
        OnboardingStore.markWelcomeSeen(defaults: defaults)
        OnboardingStore.markGroupTipSeen(defaults: defaults)
        XCTAssertFalse(OnboardingStore.shouldShowWelcome(demo: false, defaults: defaults))
        XCTAssertFalse(OnboardingStore.shouldShowGroupTip(demo: false, defaults: defaults))
    }
}

final class RingtoneLibraryTests: XCTestCase {
    func testAFailedReadIsNotAnEmptyLibraryAndDoesNotReplaceTheFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.json")
        let id = UUID().uuidString
        var saved = LibrarySnapshot.empty(profile: Participant(id: UUID(), displayName: "Maja"))
        saved.customSounds = [CustomSound(id: id, displayName: "Budzik1", filename: "\(id).caf")]

        let fresh = LibraryStore(url: url)
        XCTAssertEqual(fresh.load(protectedDataAvailable: false), .unreadable)
        fresh.save(LibrarySnapshot.empty(profile: Participant(id: UUID(), displayName: "")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        XCTAssertEqual(fresh.load(protectedDataAvailable: true), .missing)
        fresh.save(saved)
        let original = try Data(contentsOf: url)

        let blocked = LibraryStore(url: url)
        XCTAssertEqual(blocked.load(protectedDataAvailable: false), .unreadable)
        blocked.save(LibrarySnapshot.empty(profile: Participant(id: UUID(), displayName: "Empty")))
        XCTAssertEqual(try Data(contentsOf: url), original)

        try Data("not json".utf8).write(to: url)
        let corrupt = LibraryStore(url: url)
        XCTAssertEqual(corrupt.load(protectedDataAvailable: true), .unreadable)
        corrupt.save(LibrarySnapshot.empty(profile: Participant(id: UUID(), displayName: "Empty")))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "not json")

        try original.write(to: url)
        guard case .loaded(let loaded) = LibraryStore(url: url).load(protectedDataAvailable: true) else {
            return XCTFail("Expected the saved library")
        }
        XCTAssertEqual(loaded.customSounds.map(\.displayName), ["Budzik1"])
    }

    func testAnOlderLibraryFileWithoutSoundTombstonesStillOpens() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("library-old-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.json")
        let id = UUID().uuidString
        var saved = LibrarySnapshot.empty(profile: Participant(id: UUID(), displayName: "Maja"))
        saved.customSounds = [CustomSound(id: id, displayName: "Budzik1", filename: "\(id).caf")]
        let store = LibraryStore(url: url)
        XCTAssertEqual(store.load(protectedDataAvailable: true), .missing)
        store.save(saved)
        var object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        object.removeValue(forKey: "deletedSoundIDs")
        object.removeValue(forKey: "soundOffers")
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        guard case .loaded(let loaded) = LibraryStore(url: url).load(protectedDataAvailable: true) else {
            return XCTFail("Expected the older library to open")
        }
        XCTAssertEqual(loaded.customSounds.map(\.id), [id])
        XCTAssertTrue(loaded.deletedSoundIDs.isEmpty)
        XCTAssertTrue(loaded.soundOffers.isEmpty)
    }

    func testProtectedDataIsNeverTreatedAsAMissingFile() {
        XCTAssertEqual(
            LibraryFileLoad.read(protectedDataAvailable: false, fileExists: false, bytes: nil),
            .unreadable
        )
        XCTAssertEqual(
            LibraryFileLoad.read(protectedDataAvailable: false, fileExists: true, bytes: Data("x".utf8)),
            .unreadable
        )
        XCTAssertEqual(
            LibraryFileLoad.read(protectedDataAvailable: true, fileExists: false, bytes: nil),
            .missing
        )
        XCTAssertEqual(
            LibraryFileLoad.read(protectedDataAvailable: true, fileExists: true, bytes: nil),
            .unreadable
        )
    }

    func testOrphanRingtoneFilesComeBackAndDeletedOnesStayGone() {
        let kept = UUID().uuidString
        let deleted = UUID().uuidString
        let orphan = UUID().uuidString
        let voice = "voice-\(UUID().uuidString)"
        let spoken = SpokenTimePlan.filename(parent: UUID(), hour: 6, minute: 30)
        let names = [
            "\(orphan).caf",
            "\(kept).caf",
            "\(deleted).caf",
            "\(voice).caf",
            "\(voice).m4a",
            spoken,
            "bounded-\(orphan).caf",
            "dawn.caf",
            "classic.wav",
            "notes.txt"
        ]
        let plan = OrphanRingtoneRecovery.plan(
            filenames: names,
            existing: [CustomSound(id: kept, displayName: "Kept", filename: "\(kept).caf")],
            deletedIDs: [deleted],
            recoveredName: "Recovered ringtone"
        )
        let added: [CustomSound] = plan.actions.compactMap { action in
            if case .add(let sound) = action { return sound }
            return nil
        }
        XCTAssertEqual(added.map(\.id), [orphan])
        XCTAssertEqual(added.first?.displayName, "Recovered ringtone")
        XCTAssertEqual(added.first?.filename, "\(orphan).caf")
        XCTAssertTrue(plan.notes.contains { $0.filename == "\(voice).caf" && $0.reason == "voice recording" })
        XCTAssertTrue(plan.notes.contains { $0.filename == spoken && $0.reason == "spoken-time file" })
        XCTAssertTrue(plan.notes.contains { $0.filename == "\(deleted).caf" && $0.reason == "deleted" })
        XCTAssertTrue(plan.notes.contains { $0.filename == "bounded-\(orphan).caf" && $0.reason == "bounded copy; original ringtone is already on this phone" })
        XCTAssertTrue(plan.notes.contains { $0.filename == "dawn.caf" && $0.reason == "bundled sound" })
        XCTAssertTrue(plan.notes.contains { $0.filename == "classic.wav" && $0.reason == "not a ringtone file" })
    }

    func testANamedRingtoneFileAndABoundedCopyWithoutItsOriginalComeBack() throws {
        let missing = UUID().uuidString
        let deleted = UUID().uuidString
        let plan = OrphanRingtoneRecovery.plan(
            filenames: [
                "Budzik1.caf",
                "bounded-\(missing).caf",
                "bounded-\(deleted).caf",
                "bounded-classic.caf"
            ],
            existing: [],
            deletedIDs: [deleted],
            recoveredName: "Recovered ringtone"
        )
        let added = plan.actions.compactMap { action -> CustomSound? in
            if case .add(let sound) = action { return sound }
            return nil
        }
        XCTAssertEqual(added.map(\.displayName), ["Budzik1"])
        XCTAssertEqual(added.first?.filename, "Budzik1.caf")
        guard let rebuild = plan.actions.first(where: {
            if case .rebuild = $0 { return true }
            return false
        }), case .rebuild(let sound, let bounded) = rebuild else {
            return XCTFail("Expected a rebuild from the bounded copy")
        }
        XCTAssertEqual(sound.id, missing)
        XCTAssertEqual(sound.filename, "\(missing).caf")
        XCTAssertEqual(bounded, "bounded-\(missing).caf")
        XCTAssertEqual(plan.actions.filter {
            if case .rebuild = $0 { return true }
            return false
        }.count, 1)
        XCTAssertTrue(plan.notes.contains { $0.filename == "bounded-\(deleted).caf" && $0.reason == "deleted" })
        XCTAssertTrue(plan.notes.contains { $0.filename == "bounded-classic.caf" && $0.reason == "bounded copy of a bundled sound" })

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("bounded-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("bounded-\(missing).caf")
        let sibling = directory.appendingPathComponent("spoken-keep.caf")
        let tone: [Int16] = [1000, -1000, 500, -500]
        try CAFLinearPCM.write(tone: tone, toneFrames: tone.count, silenceFrames: 4, sampleRate: 16_000, to: source)
        try Data("keep".utf8).write(to: sibling)
        let destination = directory.appendingPathComponent("\(missing).caf")
        XCTAssertTrue(try BoundedToneExtract.extractAudibleHead(from: source, to: destination))
        XCTAssertGreaterThan(VoiceFileCheck.byteCount(at: destination), 0)
        XCTAssertGreaterThan(VoiceFileCheck.byteCount(at: source), 0)
        XCTAssertEqual(try String(contentsOf: sibling), "keep")
        XCTAssertFalse(try BoundedToneExtract.extractAudibleHead(from: source, to: destination))

        let report = SoundLibraryReport.text(
            files: [("Budzik1.caf", 1200), ("bounded-\(missing).caf", 28_000_000)],
            notes: plan.notes,
            sounds: [CustomSound(id: "voice-1", displayName: "Wiadomość głosowa", filename: "voice-1.m4a")],
            deletedIDs: [deleted],
            defaultSoundID: missing,
            recoveryActions: ["rebuilt \(missing).caf from bounded-\(missing).caf as Recovered ringtone"]
        )
        XCTAssertTrue(report.contains("default sound: \(missing)"))
        XCTAssertTrue(report.contains("id voice-1 | Wiadomość głosowa | voice-1.m4a"))
        XCTAssertTrue(report.contains("deleted sound ids: \(deleted)"))
        XCTAssertTrue(report.contains("Budzik1.caf 1200 bytes"))
        XCTAssertTrue(report.contains("imported ringtone, not in the list"))
        XCTAssertTrue(report.contains("original ringtone file is missing"))
        XCTAssertTrue(report.contains("rebuilt \(missing).caf"))
    }

    func testImportStoresTheSourceNameAndRecoveryUsesIt() throws {
        let imported = RingtoneNames.imported(sourceFilename: "Budzik 1.mp3", chosenDisplayName: "Budzik 1")
        XCTAssertEqual(imported.sourceName, "Budzik 1")
        XCTAssertEqual(imported.displayName, "Budzik 1")
        let edited = RingtoneNames.imported(sourceFilename: "Budzik 1.mp3", chosenDisplayName: "Poranny")
        XCTAssertEqual(edited.sourceName, "Budzik 1")
        XCTAssertEqual(edited.displayName, "Poranny")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("names-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID().uuidString
        RingtoneNames.save(imported, soundID: id, in: directory)
        XCTAssertEqual(RingtoneNames.load(soundID: id, in: directory), imported)
        XCTAssertEqual(RingtoneNames.loadAll(in: directory)[id.lowercased()], imported)

        let renamed = RingtoneNames.recording(existing: imported, displayName: "Rano", sourceFileName: imported.sourceName)
        XCTAssertEqual(renamed?.sourceName, "Budzik 1")
        XCTAssertEqual(renamed?.displayName, "Rano")
        XCTAssertNil(RingtoneNames.recording(existing: nil, displayName: "Odzyskany dzwonek", sourceFileName: nil))
        XCTAssertNil(RingtoneNames.recording(existing: nil, displayName: "Recovered ringtone", sourceFileName: nil))
        let kept = RingtoneNames.recording(existing: nil, displayName: "Budzik 1", sourceFileName: nil)
        XCTAssertEqual(kept?.sourceName, "Budzik 1")
        XCTAssertEqual(kept?.displayName, "Budzik 1")

        let stored = [id.lowercased(): imported]
        let withName = OrphanRingtoneRecovery.plan(
            filenames: ["\(id).caf", "\(id).wakito-name", "bounded-\(id).caf"],
            existing: [],
            deletedIDs: [],
            recoveredName: "Recovered ringtone",
            storedNames: stored
        )
        let added = withName.actions.compactMap { action -> CustomSound? in
            if case .add(let sound) = action { return sound }
            return nil
        }
        XCTAssertEqual(added.map(\.displayName), ["Budzik 1"])
        XCTAssertEqual(added.first?.sourceFileName, "Budzik 1")
        XCTAssertTrue(withName.notes.contains { $0.filename == "\(id).wakito-name" && $0.reason == "stored ringtone name" })
        XCTAssertFalse(SpokenTimePlan.staleNames(existing: ["\(id).wakito-name", "spoken-old.caf"], keeping: []).contains("\(id).wakito-name"))

        let missingName = UUID().uuidString
        let fallback = OrphanRingtoneRecovery.plan(
            filenames: ["\(missingName).caf", "bounded-\(missingName).caf"],
            existing: [],
            deletedIDs: [],
            recoveredName: "Recovered ringtone"
        )
        let plain = fallback.actions.compactMap { action -> String? in
            switch action {
            case .add(let sound): return sound.displayName
            case .rebuild(let sound, _): return sound.displayName
            }
        }
        XCTAssertEqual(plain, ["Recovered ringtone"])

        let fromBounded = UUID().uuidString
        let bounded = OrphanRingtoneRecovery.plan(
            filenames: ["bounded-\(fromBounded).caf"],
            existing: [],
            deletedIDs: [],
            recoveredName: "Odzyskany dzwonek",
            storedNames: [fromBounded.lowercased(): RingtoneNameRecord(sourceName: "Budzik 1", displayName: "Poranny")]
        )
        guard case .rebuild(let rebuilt, _) = bounded.actions.first else {
            return XCTFail("Expected the bounded copy to be rebuilt")
        }
        XCTAssertEqual(rebuilt.displayName, "Poranny")
        XCTAssertEqual(rebuilt.sourceFileName, "Budzik 1")

        RingtoneNames.remove(soundID: id, in: directory)
        XCTAssertNil(RingtoneNames.load(soundID: id, in: directory))

        let report = SoundLibraryReport.text(
            files: [("\(id).caf", 10), ("\(id).wakito-name", 40)],
            notes: withName.notes,
            sounds: added,
            deletedIDs: [],
            defaultSoundID: id,
            recoveryActions: ["added \(id).caf as Budzik 1"],
            storedNames: stored
        )
        XCTAssertTrue(report.contains("source Budzik 1"))
        XCTAssertTrue(report.contains("stored names: 1"))
        XCTAssertTrue(report.contains("display Budzik 1"))
    }

    func testPersonalBackupKeepsLocalRingtonesAndRestoresMissingOnes() throws {
        let budzik = UUID().uuidString
        let other = UUID().uuidString
        let localSound = CustomSound(id: budzik, displayName: "Budzik1", filename: "\(budzik).caf")
        let remoteSound = CustomSound(id: other, displayName: "From iPhone", filename: "\(other).caf")
        let profile = Participant(id: UUID(), displayName: "Maja")
        var snapshot = LibrarySnapshot.empty(profile: profile)
        snapshot.customSounds = [localSound]
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        let local = PersonalRevisions().document(
            from: snapshot,
            settings: ringtoneSettings(soundID: budzik, at: when, profile: profile.id)
        )
        let legacy = try legacyBackup(from: local)
        XCTAssertNil(legacy.customSounds)
        XCTAssertNil(legacy.deletedSoundIDs)
        let kept = PersonalCloudDocument.merge(local: local, remote: legacy)
        XCTAssertEqual(kept.customSounds?.map(\.id) ?? [], [budzik])
        XCTAssertEqual(legacy.applying(to: snapshot).customSounds.map(\.id), [budzik])

        var remote = local
        remote.customSounds = []
        remote.deletedSoundIDs = [budzik]
        let possession = PersonalCloudDocument.merge(local: local, remote: remote)
        XCTAssertEqual(possession.customSounds?.map(\.id) ?? [], [budzik])
        XCTAssertFalse(possession.deletedSoundIDs?.contains(budzik) ?? true)

        remote.customSounds = [remoteSound]
        remote.deletedSoundIDs = []
        let added = PersonalCloudDocument.merge(local: local, remote: remote)
        XCTAssertEqual(Set(added.customSounds?.map(\.id) ?? []), Set([budzik, other]))

        var tombstoned = local
        tombstoned.customSounds = []
        tombstoned.deletedSoundIDs = [other]
        let blocked = PersonalCloudDocument.merge(local: tombstoned, remote: remote)
        XCTAssertFalse(blocked.customSounds?.contains(where: { $0.id == other }) ?? true)
        XCTAssertTrue(blocked.deletedSoundIDs?.contains(other) ?? false)

        let restored = added.applying(to: LibrarySnapshot.empty(profile: profile))
        XCTAssertEqual(Set(restored.customSounds.map(\.id)), Set([budzik, other]))
        XCTAssertEqual(
            DefaultSoundRestore.resolved(stored: budzik, customIDs: Set(restored.customSounds.map(\.id)), backupKnown: true),
            budzik
        )
        XCTAssertEqual(DefaultSoundRestore.resolved(stored: budzik, customIDs: [], backupKnown: false), budzik)
        XCTAssertEqual(DefaultSoundRestore.resolved(stored: budzik, customIDs: [], backupKnown: true), SoundCatalog.defaultID)
    }

    func testPersonalSoundFilesAreCopiedWithoutDeletingWhatIsAlreadyThere() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tones-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sibling = directory.appendingPathComponent("sibling.caf")
        let existing = directory.appendingPathComponent("budzik.caf")
        let source = directory.appendingPathComponent("download.caf")
        try Data("sibling".utf8).write(to: sibling)
        try Data("local".utf8).write(to: existing)
        try Data("remote".utf8).write(to: source)
        try PersonalSoundFiles.install(filename: "budzik.caf", from: source, in: directory)
        try PersonalSoundFiles.install(filename: "fresh.caf", from: source, in: directory)
        XCTAssertEqual(try String(contentsOf: existing), "local")
        XCTAssertEqual(try String(contentsOf: sibling), "sibling")
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("fresh.caf")), "remote")

        let sound = CustomSound(id: "abc", displayName: "Budzik1", filename: "abc.caf")
        let voice = CustomSound(id: "voice-1", displayName: "Voice", filename: "voice-1.m4a")
        XCTAssertEqual(PersonalSoundBackup.assets(for: sound).map(\.recordName), ["personal-tone-abc"])
        XCTAssertEqual(
            PersonalSoundBackup.assets(for: voice).map(\.filename),
            ["voice-1.m4a", "voice-1.caf"]
        )
        XCTAssertNotEqual(PersonalSoundBackup.recordName(soundID: "abc"), "abc")
        XCTAssertFalse(PersonalSoundBackup.needsUpload(recordName: "personal-tone-abc", bytes: 4, remembered: ["personal-tone-abc": 4]))
        XCTAssertTrue(PersonalSoundBackup.needsUpload(recordName: "personal-tone-abc", bytes: 4, remembered: [:]))
        XCTAssertFalse(PersonalSoundBackup.needsUpload(recordName: "personal-tone-abc", bytes: 0, remembered: [:]))
    }

    func testARingtoneCanBeSentBothWaysAndDownloadedIntoTheSoundList() throws {
        let mateusz = Participant(id: UUID(), displayName: "Mateusz")
        let akhi = Participant(id: UUID(), displayName: "Akhi")
        let grant = ShareGrant(
            id: UUID(),
            inviteCode: "https://www.icloud.com/share/abc",
            secret: "s",
            owner: mateusz,
            grantee: akhi,
            state: .active,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            cloudKitRootRecordName: "root",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "_me"
        )
        let ownerRoute = ContactActionPolicy.route(
            for: try XCTUnwrap(ContactRoster.contacts(profileID: mateusz.id, grants: [grant]).first),
            grants: [grant]
        )
        let guestRoute = ContactActionPolicy.route(
            for: try XCTUnwrap(ContactRoster.contacts(profileID: akhi.id, grants: [grant]).first),
            grants: [grant]
        )
        XCTAssertEqual(ownerRoute?.grantID, grant.id as UUID?)
        XCTAssertEqual(guestRoute?.grantID, grant.id as UUID?)

        let toneID = UUID().uuidString
        let tone = CustomSound(id: toneID, displayName: "Budzik1", filename: "\(toneID).caf")
        let voice = CustomSound(id: "voice-1", displayName: "Hi", filename: "voice-1.m4a")
        XCTAssertFalse(SharedRingtone.isShareable("classic", customSounds: []))
        XCTAssertTrue(SharedRingtone.isShareable(toneID, customSounds: [tone]))
        XCTAssertFalse(SharedRingtone.isShareable("voice-1", customSounds: [voice]))
        XCTAssertEqual(SharedRingtone.soundsToSend([tone, voice]).map(\.id), [toneID])
        XCTAssertTrue(SharedRingtone.soundsToSend([]).isEmpty)
        XCTAssertNil(SharedRingtone.uploadRecordName(soundID: "classic", customSounds: []))
        XCTAssertEqual(SharedRingtone.uploadRecordName(soundID: toneID, customSounds: [tone]), toneID)

        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let fromOwner = SharedRingtone.makeCommand(
            grantID: grant.id,
            senderID: mateusz.id,
            recipientID: akhi.id,
            senderName: "Mateusz",
            soundID: toneID,
            displayName: "Budzik1",
            recordName: toneID,
            now: now
        )
        let fromGuest = SharedRingtone.makeCommand(
            grantID: grant.id,
            senderID: akhi.id,
            recipientID: mateusz.id,
            senderName: "Akhi",
            soundID: "classic",
            displayName: "Classic",
            recordName: nil,
            now: now
        )
        XCTAssertTrue(grant.delivers(fromOwner))
        XCTAssertTrue(grant.delivers(fromGuest))
        XCTAssertTrue(CollaborationPause.shouldApply(action: .offerSound, alarmID: nil, paused: true, alreadyOnPhone: []))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let roundTrip = try decoder.decode(RemoteAlarmCommand.self, from: encoder.encode(fromOwner))
        let offer = try XCTUnwrap(SharedRingtone.offer(from: roundTrip, senderName: "Mateusz"))
        XCTAssertEqual(offer.soundID, toneID)
        XCTAssertEqual(offer.displayName, "Budzik1")
        XCTAssertEqual(offer.recordName, toneID)

        let forAkhi = SharedRingtone.incoming(
            commands: [fromOwner, fromGuest],
            profileID: akhi.id,
            grant: grant,
            existingIDs: [],
            applied: []
        )
        XCTAssertEqual(forAkhi.map(\.soundID), [toneID])
        let forMateusz = SharedRingtone.incoming(
            commands: [fromOwner, fromGuest],
            profileID: mateusz.id,
            grant: grant,
            existingIDs: [],
            applied: []
        )
        XCTAssertEqual(forMateusz.map(\.soundID), ["classic"])
        XCTAssertTrue(SharedRingtone.incoming(
            commands: [fromOwner],
            profileID: akhi.id,
            grant: grant,
            existingIDs: [fromOwner.id],
            applied: []
        ).isEmpty)

        var library = AlarmLibrary()
        try RemoteCommandApplier.apply(command: fromOwner, grant: grant, library: &library)
        XCTAssertTrue(library.alarms.isEmpty, "A ringtone offer must not become an alarm")

        let installed = CustomSound(id: toneID, displayName: "Budzik1", filename: "\(toneID).caf")
        let once = SharedRingtone.afterAccept(sounds: [], installed: installed)
        XCTAssertEqual(SharedRingtone.afterAccept(sounds: once, installed: installed).map(\.id), [toneID])
        XCTAssertEqual(SharedRingtone.afterAccept(sounds: [], installed: nil), [])
    }

    private func ringtoneSettings(soundID: String, at date: Date, profile: UUID) -> PersonalSettings {
        PersonalSettings(
            modifiedAt: date,
            displayName: "Maja",
            profileID: profile,
            speakTime: true,
            defaultSoundID: soundID,
            snoozeMinutes: 9,
            napMinutes: 20,
            napSoundID: "classic",
            theme: "system",
            accent: "orange",
            icon: "primary"
        )
    }

    private func legacyBackup(from document: PersonalCloudDocument) throws -> PersonalCloudDocument {
        let json = try XCTUnwrap(PersonalCloudDocument.json(document))
        var object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        object.removeValue(forKey: "customSounds")
        object.removeValue(forKey: "deletedSoundIDs")
        let stripped = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        return try XCTUnwrap(PersonalCloudDocument.decode(stripped))
    }
}

final class SettingsSoundImportTests: XCTestCase {
    func testImportFromSettingsListsTheRingtoneAndKeepsTheDefault() {
        let voice = CustomSound(id: "voice-1", displayName: "Wiadomość", filename: "voice-1.m4a")
        let existing = CustomSound(id: "file-1", displayName: "Poranny", filename: "file-1.caf")
        let imported = CustomSound(id: "file-2", displayName: "Budzik 1", filename: "file-2.caf")
        let library = SoundLibraryEdit.appended(imported, to: [voice, existing])

        XCTAssertTrue(SettingsSoundImport.showsOnDefaultSound)
        XCTAssertFalse(SettingsSoundImport.showsOnNapSound)
        XCTAssertEqual(library.map(\.id), ["voice-1", "file-1", "file-2"])
        XCTAssertEqual(SoundLibraryEdit.voiceRecordings(in: library).map(\.id), ["voice-1"])
        XCTAssertEqual(SoundLibraryEdit.importedRingtones(in: library).map(\.id), ["file-1", "file-2"])
        XCTAssertEqual(
            SettingsSoundImport.defaultSoundID(afterImporting: imported.id, currentDefault: SoundCatalog.defaultID),
            SoundCatalog.defaultID
        )
        XCTAssertEqual(
            SettingsSoundImport.defaultSoundID(afterImporting: imported.id, currentDefault: "bell"),
            "bell"
        )
        XCTAssertEqual(
            DefaultAlarmSound.resolved(imported.id, availableCustomIDs: Set(library.map(\.id))),
            imported.id
        )
        XCTAssertEqual(SoundLibraryEdit.renamed(library, id: imported.id, to: "Rano")?.last?.displayName, "Rano")
        XCTAssertEqual(
            SoundLibraryEdit.removed(library, id: imported.id).map(\.id),
            ["voice-1", "file-1"]
        )
    }
}

final class SentAlarmEditDeliveryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testAnEditStaysOnThisPhoneUntilSendAgain() {
        let morning = alarm(hour: 6, minute: 30, label: "Morning", days: [.monday])
        let sent = sentAlarm(morning, name: "Ola", wake: .up)
        let unchanged = SentAlarmEdit.holding(sent, edited: morning)
        XCTAssertEqual(unchanged, sent)
        XCTAssertFalse(SentAlarmEdit.hasUnsentEdit(unchanged))
        XCTAssertFalse(SentAlarmResend.showsTile(unchanged, now: now))

        var later = morning
        later.schedule = .wallClock(hour: 8, minute: 15, repeatDays: [.monday])
        later.label = "Later"
        let held = SentAlarmEdit.holding(sent, edited: later)
        XCTAssertEqual(held.alarm.id, morning.id)
        XCTAssertEqual(held.alarm.label, "Later")
        XCTAssertEqual(held.alarm.schedule.hour, 8)
        XCTAssertEqual(held.deliveredAlarm, morning)
        XCTAssertEqual(held.wakeStatus, .up)
        XCTAssertEqual(held.latestCommandID, sent.latestCommandID)
        XCTAssertEqual(held.acknowledgedCommandID, sent.acknowledgedCommandID)
        XCTAssertEqual(
            SentDelivery.status(latest: held.latestCommandID, acknowledged: held.acknowledgedCommandID),
            .delivered
        )
        XCTAssertTrue(SentAlarmEdit.hasUnsentEdit(held))
        XCTAssertTrue(SentAlarmResend.showsTile(held, now: now))
        XCTAssertFalse(SentAlarmResend.isDue(held, now: now))

        var again = later
        again.label = "Even later"
        let revised = SentAlarmEdit.holding(held, edited: again)
        XCTAssertEqual(revised.deliveredAlarm, morning)
        XCTAssertEqual(revised.alarm.label, "Even later")

        let reverted = SentAlarmEdit.holding(revised, edited: morning)
        XCTAssertEqual(reverted.alarm, morning)
        XCTAssertNil(reverted.deliveredAlarm)
        XCTAssertFalse(SentAlarmEdit.hasUnsentEdit(reverted))
        XCTAssertFalse(SentAlarmResend.showsTile(reverted, now: now))

        let command = RemoteAlarmCommand(
            id: UUID(),
            grantID: UUID(),
            senderID: UUID(),
            recipientID: sent.recipientID,
            action: .upsert,
            createdAt: now.addingTimeInterval(60),
            alarm: held.alarm,
            alarmID: held.alarm.id,
            enabled: true
        )
        let queued = PendingDelivery.enqueue(command, into: [])
        XCTAssertEqual(queued.map(\.alarm?.label), ["Later"])
        let published = SentRevision.applying(command, alarm: held.alarm, to: held)
        XCTAssertNil(published.deliveredAlarm)
        XCTAssertFalse(SentAlarmEdit.hasUnsentEdit(published))
        XCTAssertNil(published.wakeStatus)
        XCTAssertEqual(published.latestCommandID, command.id)
        XCTAssertNil(published.acknowledgedCommandID)
        XCTAssertFalse(SentAlarmResend.showsTile(published, now: now))

        let group = UUID()
        var ola = sent
        ola.friendGroupID = group
        ola.friendGroupName = "Rodzina"
        var janAlarm = morning
        janAlarm.id = UUID()
        var jan = sentAlarm(janAlarm, name: "Jan", wake: nil)
        jan.friendGroupID = group
        jan.friendGroupName = "Rodzina"
        let heldGroup = SentAlarmEdit.targets(in: [ola, jan], commandID: ola.commandID).map {
            SentAlarmEdit.holding($0, edited: later)
        }
        XCTAssertEqual(heldGroup.map(\.alarm.id), [ola.alarm.id, jan.alarm.id])
        XCTAssertEqual(heldGroup.map(\.alarm.label), ["Later", "Later"])
        XCTAssertEqual(heldGroup.map(\.deliveredAlarm?.label), ["Morning", "Morning"])
        XCTAssertTrue(heldGroup.allSatisfy(SentAlarmEdit.hasUnsentEdit))
    }

    func testTheSendAgainTileAppearsForAnUnsentEditAndStaysForAFinishedAlarm() {
        let morning = alarm(hour: 6, minute: 30, label: "Morning", days: [.monday])
        let repeating = sentAlarm(morning, name: "Ola", wake: nil)
        XCTAssertFalse(SentAlarmResend.showsTile(repeating, now: now))

        var future = alarm(hour: 9, minute: 0, label: "Later", days: [])
        future.firesOnceAt = now.addingTimeInterval(3_600)
        let waiting = sentAlarm(future, name: "Ola", wake: nil)
        XCTAssertFalse(SentAlarmResend.showsTile(waiting, now: now))

        var finishedAlarm = alarm(hour: 5, minute: 0, label: "Morning", days: [])
        finishedAlarm.firesOnceAt = now.addingTimeInterval(-60)
        let finished = sentAlarm(finishedAlarm, name: "Ola", wake: nil)
        XCTAssertTrue(SentAlarmResend.isDue(finished, now: now))
        XCTAssertTrue(SentAlarmResend.showsTile(finished, now: now))
        XCTAssertFalse(SentAlarmEdit.hasUnsentEdit(finished))

        let moved = SentAlarmEdit.holding(finished, edited: future)
        XCTAssertFalse(SentAlarmResend.isDue(moved, now: now))
        XCTAssertTrue(SentAlarmResend.showsTile(moved, now: now))
        let command = RemoteAlarmCommand(
            id: UUID(),
            grantID: UUID(),
            senderID: UUID(),
            recipientID: finished.recipientID,
            action: .upsert,
            createdAt: now,
            alarm: moved.alarm,
            alarmID: moved.alarm.id,
            enabled: true
        )
        let published = SentRevision.applying(command, alarm: moved.alarm, to: moved)
        XCTAssertFalse(SentAlarmResend.showsTile(published, now: now))

        let stillPast = SentRevision.applying(command, alarm: finished.alarm, to: finished)
        XCTAssertTrue(SentAlarmResend.showsTile(stillPast, now: now))
        XCTAssertFalse(SentAlarmEdit.hasUnsentEdit(stillPast))
    }

    func testASwitchDoesNotPublishTheUnsentEdit() throws {
        var morning = alarm(hour: 6, minute: 30, label: "Morning", days: [])
        morning.firesOnceAt = now.addingTimeInterval(-3_600)
        var later = alarm(hour: 8, minute: 15, label: "Later", days: [])
        later.firesOnceAt = now.addingTimeInterval(3_600)
        later.id = morning.id
        let held = SentAlarmEdit.holding(sentAlarm(morning, name: "Ola", wake: .asleep), edited: later)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let command = SentAlarmToggle.command(
            sent: held,
            enabled: true,
            senderID: UUID(),
            senderName: "Mateusz",
            grantID: UUID(),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(command.action, .setEnabled)
        XCTAssertEqual(command.alarm?.label, "Morning")
        XCTAssertEqual(command.alarm?.schedule.hour, 6)
        XCTAssertNil(command.alarm?.firesOnceAt)
        XCTAssertEqual(command.alarm?.isEnabled, true)
        let applied = SentRevision.applying(command, alarm: try XCTUnwrap(command.alarm), to: held)
        XCTAssertEqual(applied.alarm.label, "Later")
        XCTAssertEqual(applied.alarm.schedule.hour, 8)
        XCTAssertEqual(applied.alarm.firesOnceAt, later.firesOnceAt)
        XCTAssertTrue(applied.alarm.isEnabled)
        XCTAssertEqual(applied.deliveredAlarm?.label, "Morning")
        XCTAssertNil(applied.deliveredAlarm?.firesOnceAt)
        XCTAssertEqual(applied.deliveredAlarm?.isEnabled, true)
        XCTAssertTrue(SentAlarmEdit.hasUnsentEdit(applied))
        XCTAssertTrue(SentAlarmResend.showsTile(applied, now: now))
        XCTAssertNil(applied.wakeStatus)
    }

    func testAHeldEditSurvivesTheBackgroundPassAndAnOlderSave() throws {
        var morning = alarm(hour: 6, minute: 30, label: "Morning", days: [.monday])
        morning.firesOnceAt = now.addingTimeInterval(-3_600)
        var later = morning
        later.label = "Later"
        later.firesOnceAt = now.addingTimeInterval(-30)
        let sent = sentAlarm(morning, name: "Ola", wake: nil)
        let held = SentAlarmEdit.holding(sent, edited: later)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let passed = OneTimeAlarmExpiry.partition(
            alarms: [],
            sent: [held],
            now: now,
            calendar: calendar,
            rungIDs: []
        )
        XCTAssertEqual(passed.sent.first?.deliveredAlarm, morning)
        XCTAssertNil(passed.sent.first?.alarm.firesOnceAt)
        XCTAssertEqual(passed.sent.first?.alarm.label, "Later")
        XCTAssertTrue(SentAlarmEdit.hasUnsentEdit(try XCTUnwrap(passed.sent.first)))

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var object = try JSONSerialization.jsonObject(with: encoder.encode(held)) as! [String: Any]
        object.removeValue(forKey: "deliveredAlarm")
        let stripped = try decoder.decode(SentAlarm.self, from: try JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(stripped.deliveredAlarm)
        XCTAssertEqual(stripped.alarm.label, "Later")
        XCTAssertFalse(SentAlarmEdit.hasUnsentEdit(stripped))
        XCTAssertEqual(try decoder.decode(SentAlarm.self, from: encoder.encode(held)), held)

        let older = CloudRecord(id: held.commandID, value: sent, modifiedAt: now, deleted: false)
        let newer = CloudRecord(id: held.commandID, value: held, modifiedAt: now.addingTimeInterval(10), deleted: false)
        XCTAssertEqual(CloudLedger.merge(local: [newer], remote: [older]).first?.value, held)
        XCTAssertEqual(CloudLedger.merge(local: [older], remote: [newer]).first?.value, held)
    }

    private func alarm(hour: Int, minute: Int, label: String, days: [Weekday]) -> Alarm {
        Alarm(
            id: UUID(),
            schedule: .wallClock(hour: hour, minute: minute, repeatDays: days),
            label: label,
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
    }

    private func sentAlarm(_ alarm: Alarm, name: String, wake: WakeStatusKind?) -> SentAlarm {
        let commandID = UUID()
        return SentAlarm(
            alarm: alarm,
            recipientID: UUID(),
            recipientName: name,
            sentAt: now,
            commandID: commandID,
            wakeStatus: wake,
            wakeStatusAt: wake == nil ? nil : now,
            latestCommandID: commandID,
            acknowledgedCommandID: commandID
        )
    }
}

final class RingtoneSendRosterTests: XCTestCase {
    func testAPersonOrAGroupCanBeChosenAndAPausedPersonIsLeftOut() {
        let me = UUID()
        let ola = UUID()
        let jan = UUID()
        let paused = UUID()
        let olaGrant = grant(owner: me, grantee: ola)
        let janGrant = grant(owner: me, grantee: jan)
        var pausedGrant = grant(owner: me, grantee: paused)
        pausedGrant.collaborationPauses = [CollaborationPauseMark(by: me, paused: true, at: .now)]
        let grants = [olaGrant, janGrant, pausedGrant]
        let contacts = [
            contact(name: "Ola", member: ola, hosted: olaGrant.id),
            contact(name: "Jan", member: jan, hosted: janGrant.id),
            contact(name: "Ada", member: paused, hosted: pausedGrant.id),
            contact(name: "New", member: UUID(), hosted: nil, pending: true),
        ]
        let people = RingtoneSendRoster.people(
            contacts: contacts,
            grants: grants,
            profileID: me,
            unreachableGrantIDs: [janGrant.id]
        )
        XCTAssertEqual(people.map(\.name), ["Ola"])
        XCTAssertEqual(people.map(\.grantID), [olaGrant.id])

        let morning = FriendGroup(id: UUID(), name: "Rano", memberIDs: [ola, jan, paused])
        let empty = FriendGroup(id: UUID(), name: "Pusto", memberIDs: [paused])
        let groups = RingtoneSendRoster.groups(
            groups: [morning, empty],
            contacts: contacts,
            grants: grants,
            profileID: me,
            unreachableGrantIDs: [janGrant.id]
        )
        XCTAssertEqual(groups.map(\.name), ["Rano"])
        XCTAssertEqual(groups.first?.grantIDs, [olaGrant.id])
    }

    func testSeveralPeopleAndGroupsShareOneSendAndAPersonIsIncludedOnce() {
        let ola = UUID()
        let jan = UUID()
        let ewa = UUID()
        let people = [
            RingtoneSendRoster.Person(id: "ola", name: "Ola", grantID: ola),
            RingtoneSendRoster.Person(id: "jan", name: "Jan", grantID: jan),
            RingtoneSendRoster.Person(id: "ewa", name: "Ewa", grantID: ewa),
        ]
        let morning = RingtoneSendRoster.Group(id: UUID(), name: "Rano", grantIDs: [ola, jan])
        let evening = RingtoneSendRoster.Group(id: UUID(), name: "Wieczór", grantIDs: [jan, ewa])
        XCTAssertEqual(
            RingtoneSendRoster.grantIDs(
                people: people,
                groups: [morning, evening],
                selectedPeople: ["ola", "ewa"],
                selectedGroups: []
            ),
            [ola, ewa]
        )
        XCTAssertEqual(
            RingtoneSendRoster.grantIDs(
                people: people,
                groups: [morning, evening],
                selectedPeople: [],
                selectedGroups: [morning.id, evening.id]
            ),
            [ola, jan, ewa]
        )
        XCTAssertEqual(
            RingtoneSendRoster.grantIDs(
                people: people,
                groups: [morning, evening],
                selectedPeople: ["ola"],
                selectedGroups: [morning.id, evening.id]
            ),
            [ola, jan, ewa]
        )
        XCTAssertEqual(
            RingtoneSendRoster.grantIDs(
                people: people,
                groups: [morning, evening],
                selectedPeople: [],
                selectedGroups: []
            ),
            []
        )
    }

    private func grant(owner: UUID, grantee: UUID) -> ShareGrant {
        ShareGrant(
            id: UUID(),
            inviteCode: "code",
            secret: "secret",
            owner: Participant(id: owner, displayName: "Me"),
            grantee: Participant(id: grantee, displayName: "Friend"),
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "root",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "owner"
        )
    }

    private func contact(name: String, member: UUID, hosted: UUID?, pending: Bool = false) -> SharingContact {
        SharingContact(
            id: member.uuidString,
            name: name,
            memberID: member,
            wakeGrantID: nil,
            hostedGrantID: hosted,
            isPending: pending
        )
    }
}

final class FriendGroupWakeAndRemovalTests: XCTestCase {
    func testWakeNowReachesOpenMembersAndSkipsPausedPendingAndOffline() {
        let me = UUID()
        let ola = UUID()
        let jan = UUID()
        let paused = UUID()
        let pending = UUID()
        let missing = UUID()
        let olaGrant = grant(owner: me, grantee: ola)
        let janGrant = grant(owner: me, grantee: jan)
        var pausedGrant = grant(owner: me, grantee: paused)
        pausedGrant.collaborationPauses = [CollaborationPauseMark(by: me, paused: true, at: .now)]
        let grants = [olaGrant, janGrant, pausedGrant]
        let contacts = [
            contact(name: "Ola", member: ola, hosted: olaGrant.id),
            contact(name: "Jan", member: jan, hosted: janGrant.id),
            contact(name: "Ada", member: paused, hosted: pausedGrant.id),
            contact(name: "Ewa", member: pending, hosted: nil, pending: true),
        ]
        let plan = FriendGroupWake.plan(
            memberIDs: [ola, paused, jan, pending, missing, ola],
            contacts: contacts,
            grants: grants,
            profileID: me,
            unreachableGrantIDs: [janGrant.id]
        )
        XCTAssertEqual(plan.targets.map(\.name), ["Ola"])
        XCTAssertEqual(plan.targets.map(\.grantID), [olaGrant.id])
        XCTAssertEqual(plan.skipped.map(\.name), ["Ada", "Jan", "Ewa", String(localized: "sharing.someone")])
        XCTAssertEqual(plan.skipped.map(\.block), [.paused, .unreachable, .waitingForAcceptance, .connecting])
        XCTAssertEqual(plan.skipped[0].detail, String(localized: "sharing.pause.byMe"))
        XCTAssertEqual(plan.skipped[1].detail, String(localized: "sharing.tile.offline"))
        XCTAssertEqual(plan.skipped[2].detail, String(localized: "sharing.tile.pending"))
        XCTAssertTrue(plan.skipped[3].detail.contains(String(localized: "sharing.someone")))
    }

    func testAFullGroupWakeUsesTheSameSoonMessage() {
        let notice = FriendGroupWake.notice(woken: 3, skipped: [])
        XCTAssertEqual(notice.title, String(localized: "sharing.wakeNow"))
        XCTAssertEqual(notice.message, String(localized: "sharing.wakeNow.soon"))
    }

    func testOneBlockedMemberKeepsThatPersonsMessage() {
        let skip = FriendGroupWake.Skip(name: "Ada", block: .paused, detail: "You paused collaboration")
        let notice = FriendGroupWake.notice(woken: 0, skipped: [skip])
        XCTAssertEqual(notice.title, String(localized: "sharing.tile.blockedTitle"))
        XCTAssertEqual(notice.message, "You paused collaboration")
    }

    func testAPartialWakeNamesEveryoneWhoDidNotGetIt() {
        let skipped = [
            FriendGroupWake.Skip(name: "Jan", block: .unreachable, detail: "offline"),
            FriendGroupWake.Skip(name: "Ewa", block: .waitingForAcceptance, detail: "pending"),
        ]
        let notice = FriendGroupWake.notice(woken: 1, skipped: skipped)
        let skippedLine = String(format: String(localized: "sharing.friendGroups.wakeSkipped"), "Jan, Ewa")
        XCTAssertEqual(notice.title, String(localized: "sharing.wakeNow"))
        XCTAssertEqual(
            notice.message,
            String(format: String(localized: "sharing.friendGroups.wakePartial"), skippedLine)
        )
    }

    func testOneMissedPersonAmongAWakeKeepsThatDetail() {
        let skip = FriendGroupWake.Skip(name: "Jan", block: .unreachable, detail: "No connection to iCloud.")
        let notice = FriendGroupWake.notice(woken: 2, skipped: [skip])
        XCTAssertEqual(
            notice.message,
            String(format: String(localized: "sharing.friendGroups.wakePartial"), "No connection to iCloud.")
        )
    }

    func testAnEmptyGroupSaysNobodyCouldBeWoken() {
        let notice = FriendGroupWake.notice(woken: 0, skipped: [])
        XCTAssertEqual(notice.title, String(localized: "sharing.tile.blockedTitle"))
        XCTAssertEqual(notice.message, String(localized: "sharing.friendGroups.wakeNone"))
    }

    func testRemovingSomeMembersKeepsTheGroupAndTheRestInOrder() {
        let groupID = UUID()
        let otherID = UUID()
        let ola = UUID()
        let jan = UUID()
        let ewa = UUID()
        let family = FriendGroup(id: groupID, name: "Rodzina", memberIDs: [ola, jan, ewa])
        let work = FriendGroup(id: otherID, name: "Praca", memberIDs: [ola])
        let removal = FriendGroupMembership.removed([jan], from: [family, work], groupID: groupID)
        XCTAssertEqual(removal?.deletedGroup, false)
        XCTAssertEqual(removal?.groups.map(\.id), [groupID, otherID])
        XCTAssertEqual(removal?.groups[0].memberIDs, [ola, ewa])
        XCTAssertEqual(removal?.groups[1].memberIDs, [ola])
    }

    func testRemovingEveryMemberDeletesOnlyThatGroup() {
        let groupID = UUID()
        let otherID = UUID()
        let ola = UUID()
        let jan = UUID()
        let family = FriendGroup(id: groupID, name: "Rodzina", memberIDs: [ola, jan])
        let work = FriendGroup(id: otherID, name: "Praca", memberIDs: [ola])
        let removal = FriendGroupMembership.removed([ola, jan, UUID()], from: [family, work], groupID: groupID)
        XCTAssertEqual(removal?.deletedGroup, true)
        XCTAssertEqual(removal?.groups, [work])
    }

    func testAnEmptyRemovalAndAMissingGroupDoNotChangeMembership() {
        let groupID = UUID()
        let ola = UUID()
        let family = FriendGroup(id: groupID, name: "Rodzina", memberIDs: [ola])
        let untouched = FriendGroupMembership.removed([], from: [family], groupID: groupID)
        XCTAssertEqual(untouched?.deletedGroup, false)
        XCTAssertEqual(untouched?.groups, [family])
        XCTAssertNil(FriendGroupMembership.removed([ola], from: [family], groupID: UUID()))
    }

    private func grant(owner: UUID, grantee: UUID) -> ShareGrant {
        ShareGrant(
            id: UUID(),
            inviteCode: "code",
            secret: "secret",
            owner: Participant(id: owner, displayName: "Me"),
            grantee: Participant(id: grantee, displayName: "Friend"),
            state: .active,
            createdAt: .now,
            cloudKitRootRecordName: "root",
            cloudKitZoneName: "WakeMeUp",
            cloudKitOwnerName: "owner"
        )
    }

    private func contact(name: String, member: UUID, hosted: UUID?, pending: Bool = false) -> SharingContact {
        SharingContact(
            id: member.uuidString,
            name: name,
            memberID: member,
            wakeGrantID: nil,
            hostedGrantID: hosted,
            isPending: pending
        )
    }
}

final class AlarmStopScheduleTests: XCTestCase {
    private var calendar: Calendar!

    override func setUp() {
        super.setUp()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        self.calendar = calendar
    }

    func testStopLeavesARepeatingAlarmThatIsAlreadyWaitingForItsNextDay() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0, second: 20)
        let alarm = alarm(hour: 10, minute: 0, days: [.wednesday])
        let action = AlarmStopSchedule.action(
            alarm: alarm,
            now: now,
            calendar: calendar,
            registered: true,
            alerting: false,
            countingDown: false,
            stopped: true,
            armedThisMinute: false
        )
        XCTAssertEqual(action, .leave)
    }

    func testStopDoesNotScheduleAOneShotAgain() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0, second: 20)
        let own = alarm(hour: 10, minute: 0, days: [])
        let friend = alarm(
            hour: 10,
            minute: 0,
            days: [],
            origin: .remote(senderID: UUID(), senderName: "Akhi", commandID: UUID())
        )
        for alarm in [own, friend] {
            let missing = AlarmStopSchedule.action(
                alarm: alarm,
                now: now,
                calendar: calendar,
                registered: false,
                alerting: false,
                countingDown: false,
                stopped: true,
                armedThisMinute: false
            )
            XCTAssertEqual(missing, .drop)
            let restart = AlarmStopSchedule.action(
                alarm: alarm,
                now: now,
                calendar: calendar,
                registered: true,
                alerting: true,
                countingDown: false,
                stopped: true,
                armedThisMinute: true
            )
            XCTAssertEqual(restart, .drop)
        }
    }

    func testAStoppedRepeatThatWasArmedAgainMovesToTheFollowingOccurrence() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0, second: 20)
        let alarm = alarm(hour: 10, minute: 0, days: [.wednesday])
        let action = AlarmStopSchedule.action(
            alarm: alarm,
            now: now,
            calendar: calendar,
            registered: true,
            alerting: true,
            countingDown: false,
            stopped: true,
            armedThisMinute: true
        )
        let next = date(year: 2026, month: 11, day: 25, hour: 10, minute: 0)
        XCTAssertEqual(action, .schedule(fixedOverride: next))
        XCTAssertGreaterThan(next, now)
        XCTAssertFalse(calendar.isDate(next, equalTo: now, toGranularity: .minute))
    }

    func testAMissingRepeatAfterStopIsArmedForTheFollowingWeekNotThisMinute() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0, second: 20)
        let alarm = alarm(hour: 10, minute: 0, days: [.wednesday])
        let action = AlarmStopSchedule.action(
            alarm: alarm,
            now: now,
            calendar: calendar,
            registered: false,
            alerting: false,
            countingDown: false,
            stopped: true,
            armedThisMinute: false
        )
        XCTAssertEqual(action, .schedule(fixedOverride: date(year: 2026, month: 11, day: 25, hour: 10, minute: 0)))
    }

    func testAnOwnAlarmThatIsNotRegisteredCanStillBeScheduledForThisMinute() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0, second: 20)
        let alarm = alarm(hour: 10, minute: 0, days: [.wednesday])
        let action = AlarmStopSchedule.action(
            alarm: alarm,
            now: now,
            calendar: calendar,
            registered: false,
            alerting: false,
            countingDown: false,
            stopped: false,
            armedThisMinute: false
        )
        XCTAssertEqual(action, .schedule(fixedOverride: nil))
    }

    func testARegisteredAlarmIsNotCancelledDuringItsMinute() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0, second: 20)
        let alarm = alarm(hour: 10, minute: 0, days: [.monday, .tuesday, .wednesday, .thursday, .friday])
        let action = AlarmStopSchedule.action(
            alarm: alarm,
            now: now,
            calendar: calendar,
            registered: true,
            alerting: false,
            countingDown: false,
            stopped: false,
            armedThisMinute: false
        )
        XCTAssertEqual(action, .leave)
    }

    func testAFutureAlarmIsScheduledAndASnoozeIsLeftAlone() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0, second: 20)
        let later = alarm(hour: 11, minute: 15, days: [])
        XCTAssertEqual(
            AlarmStopSchedule.action(
                alarm: later,
                now: now,
                calendar: calendar,
                registered: false,
                alerting: false,
                countingDown: false,
                stopped: false,
                armedThisMinute: false
            ),
            .schedule(fixedOverride: nil)
        )
        let ringing = alarm(hour: 10, minute: 0, days: [.wednesday])
        XCTAssertEqual(
            AlarmStopSchedule.action(
                alarm: ringing,
                now: now,
                calendar: calendar,
                registered: true,
                alerting: true,
                countingDown: false,
                stopped: false,
                armedThisMinute: false
            ),
            .leave
        )
        XCTAssertEqual(
            AlarmStopSchedule.action(
                alarm: ringing,
                now: now,
                calendar: calendar,
                registered: true,
                alerting: false,
                countingDown: true,
                stopped: true,
                armedThisMinute: false
            ),
            .leave
        )
    }

    func testAChosenDateInTheFutureDoesNotCountAsThisMinute() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0, second: 20)
        var dated = alarm(hour: 10, minute: 0, days: [])
        dated.firesOnceAt = date(year: 2026, month: 11, day: 20, hour: 10, minute: 0)
        XCTAssertFalse(AlarmStopSchedule.wouldAlertImmediately(dated, now: now, calendar: calendar))
        XCTAssertTrue(AlarmStopSchedule.wouldAlertImmediately(alarm(hour: 10, minute: 0, days: []), now: now, calendar: calendar))
        let past = alarm(schedule: .oneShot(fireAt: now.addingTimeInterval(-5)))
        XCTAssertTrue(AlarmStopSchedule.wouldAlertImmediately(past, now: now, calendar: calendar))
        let upcoming = alarm(schedule: .oneShot(fireAt: now.addingTimeInterval(3600)))
        XCTAssertFalse(AlarmStopSchedule.wouldAlertImmediately(upcoming, now: now, calendar: calendar))
        let otherDay = alarm(hour: 10, minute: 0, days: [.monday])
        XCTAssertFalse(AlarmStopSchedule.wouldAlertImmediately(otherDay, now: now, calendar: calendar))
    }

    func testTheFollowingOccurrenceIsNeverThisMinute() {
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0, second: 20)
        let once = alarm(hour: 10, minute: 0, days: [])
        XCTAssertEqual(
            AlarmStopSchedule.nextOccurrence(alarm: once, after: now, calendar: calendar),
            date(year: 2026, month: 11, day: 19, hour: 10, minute: 0)
        )
        var dated = once
        dated.firesOnceAt = now.addingTimeInterval(-20)
        XCTAssertEqual(
            AlarmStopSchedule.nextOccurrence(alarm: dated, after: now, calendar: calendar),
            date(year: 2026, month: 11, day: 19, hour: 10, minute: 0)
        )
    }

    func testAStopIsRememberedOnlyForThisOccurrence() {
        let name = "wakito.tests.stop.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let id = UUID()
        let now = date(year: 2026, month: 11, day: 18, hour: 10, minute: 0, second: 20)
        AlarmStopLedger.record(id, now: now, defaults: defaults)
        XCTAssertTrue(AlarmStopLedger.contains(id, now: now.addingTimeInterval(30), defaults: defaults))
        XCTAssertTrue(AlarmStopLedger.ids(now: now.addingTimeInterval(90), defaults: defaults).contains(id))
        XCTAssertFalse(AlarmStopLedger.contains(id, now: now.addingTimeInterval(121), defaults: defaults))
        AlarmStopLedger.noteImmediateArm(id, now: now, defaults: defaults)
        XCTAssertTrue(AlarmStopLedger.armedImmediately(id, now: now.addingTimeInterval(10), defaults: defaults))
        AlarmStopLedger.clearImmediateArm(id, defaults: defaults)
        XCTAssertFalse(AlarmStopLedger.armedImmediately(id, now: now, defaults: defaults))
        defaults.removePersistentDomain(forName: name)
    }

    private func date(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func alarm(
        hour: Int = 7,
        minute: Int = 0,
        days: [Weekday] = [],
        schedule: AlarmSchedule? = nil,
        origin: AlarmOrigin = .local
    ) -> Alarm {
        Alarm(
            id: UUID(),
            schedule: schedule ?? .wallClock(hour: hour, minute: minute, repeatDays: days),
            label: "Alarm",
            soundID: "classic",
            snoozeEnabled: true,
            snoozeMinutes: 9,
            isEnabled: true,
            groupID: nil,
            songLink: nil,
            origin: origin,
            resumeWhenGroupEnables: nil
        )
    }
}

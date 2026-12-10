import XCTest
@testable import WakeMeUp

final class AlarmHistoryTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private var now: Date {
        date(year: 2026, month: 12, day: 10, hour: 18, minute: 0)
    }

    func testAChangeKeepsTheEarlierCopyAndAMassChangeDoesNotReplaceIt() {
        XCTAssertEqual(AlarmHistoryLimits.massChangeMinimum, 2)
        let work = UUID()
        let morning = alarm(hour: 6, minute: 30, days: [.monday, .tuesday], label: "Work", sound: "rise", group: work)
        let school = alarm(hour: 7, minute: 0, days: [.monday, .friday], label: "School")
        let gym = alarm(hour: 8, minute: 15, label: "Gym", firesOnceAt: date(year: 2026, month: 12, day: 11, hour: 8, minute: 15))
        let friend = alarm(
            hour: 9,
            minute: 0,
            label: "From Ola",
            origin: .remote(senderID: UUID(), senderName: "Ola", commandID: UUID())
        )
        let original = [morning, school, gym, friend]

        var edited = morning
        edited.schedule = .wallClock(hour: 6, minute: 45, repeatDays: [.monday, .tuesday])
        let oneChange = AlarmHistoryLog.recording(
            previous: original,
            next: [edited, school, gym, friend],
            into: AlarmHistoryLog(),
            at: now,
            calendar: calendar,
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        )
        XCTAssertEqual(oneChange.versions.count, 1)
        XCTAssertFalse(oneChange.versions[0].beforeMassChange)
        XCTAssertEqual(
            oneChange.versions[0].alarms.map(\.id),
            [morning.id, school.id, gym.id].sorted { $0.uuidString < $1.uuidString }
        )
        XCTAssertEqual(oneChange.versions[0].alarms.first { $0.id == morning.id }?.hour, 6)
        XCTAssertEqual(oneChange.versions[0].alarms.first { $0.id == morning.id }?.minute, 30)
        XCTAssertFalse(oneChange.versions[0].alarms.contains { $0.id == friend.id })

        let unchanged = AlarmHistoryLog.recording(
            previous: [edited, school, gym, friend],
            next: [edited, school, gym, friend],
            into: oneChange,
            at: now.addingTimeInterval(60),
            calendar: calendar
        )
        XCTAssertEqual(unchanged, oneChange)

        let bad = [morning, school, gym].map { alarm -> Alarm in
            var copy = alarm
            copy.schedule = .wallClock(hour: 19, minute: 30, repeatDays: [])
            copy.firesOnceAt = nil
            return copy
        }
        let massID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let afterMass = AlarmHistoryLog.recording(
            previous: [edited, school, gym, friend],
            next: bad + [friend],
            into: oneChange,
            at: now.addingTimeInterval(120),
            calendar: calendar,
            id: massID
        )
        XCTAssertEqual(afterMass.versions.map(\.id), [massID, oneChange.versions[0].id])
        let mass = try! XCTUnwrap(afterMass.versions.first { $0.id == massID })
        XCTAssertTrue(mass.beforeMassChange)
        XCTAssertEqual(mass.alarms.first { $0.id == morning.id }?.minute, 45)
        XCTAssertEqual(mass.alarms.first { $0.id == school.id }?.hour, 7)
        XCTAssertEqual(mass.alarms.first { $0.id == gym.id }?.hour, 8)
        XCTAssertEqual(afterMass.versions.first { $0.id == oneChange.versions[0].id }?.alarms.first { $0.id == morning.id }?.minute, 30)

        let badOnly = AlarmHistoryLog(versions: [AlarmHistoryVersion(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
            capturedAt: now.addingTimeInterval(300),
            beforeMassChange: false,
            alarms: AlarmHistoryAlarm.capturing(bad, calendar: calendar)
        )])
        let merged = AlarmHistoryLog.merge(local: afterMass, remote: badOnly, now: now.addingTimeInterval(300), calendar: calendar)
        XCTAssertTrue(merged.versions.contains { $0.id == massID })
        XCTAssertEqual(merged.versions.first { $0.id == massID }?.alarms.first { $0.id == school.id }?.hour, 7)

        var rewritten = mass
        rewritten.beforeMassChange = false
        rewritten.alarms = AlarmHistoryAlarm.capturing(bad, calendar: calendar)
        let overwritten = AlarmHistoryLog.merge(
            local: AlarmHistoryLog(versions: [mass]),
            remote: AlarmHistoryLog(versions: [rewritten]),
            now: now.addingTimeInterval(300),
            calendar: calendar
        )
        XCTAssertEqual(overwritten.versions.count, 1)
        XCTAssertTrue(overwritten.versions[0].beforeMassChange)
        XCTAssertEqual(overwritten.versions[0].alarms.first { $0.id == school.id }?.hour, 7)
        XCTAssertNotEqual(overwritten.versions[0].alarms.first { $0.id == school.id }?.hour, 19)

        XCTAssertNil(AlarmHistoryLog.merging(local: afterMass, remoteJSON: "{", now: now, calendar: calendar))
        let uploaded = AlarmHistoryLog.merging(local: afterMass, remoteJSON: nil, now: now, calendar: calendar)
        XCTAssertEqual(uploaded?.versions.map(\.id), afterMass.versions.map(\.id))

        var library = AlarmLibrary()
        let group = library.addGroup(name: "Work")
        let groupedAlarm = alarm(hour: 7, minute: 0, label: "In group", group: group.id, enabled: true)
        library.upsert(groupedAlarm)
        let beforeGroupOff = library.alarms
        library.setGroupEnabled(false, groupID: group.id)
        let grouped = AlarmHistoryLog.recording(
            previous: beforeGroupOff,
            next: library.alarms,
            into: AlarmHistoryLog(),
            at: now,
            calendar: calendar
        )
        XCTAssertTrue(grouped.versions.isEmpty)
    }

    func testPruningKeepsRecentDaysAndTheCopyFromBeforeAMassChange() {
        XCTAssertEqual(AlarmHistoryLimits.retentionDays, 21)
        XCTAssertEqual(AlarmHistoryLimits.dailyCount, 14)
        XCTAssertEqual(AlarmHistoryLimits.recentCount, 8)
        XCTAssertEqual(AlarmHistoryLimits.massChangeCount, 8)
        XCTAssertEqual(AlarmHistoryLimits.maxVersions, 20)
        XCTAssertEqual(AlarmHistoryLimits.maxJSONBytes, 180_000)

        let massID = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
        let mass = version(
            id: massID,
            at: date(year: 2026, month: 11, day: 20, hour: 8, minute: 0),
            hour: 6,
            minute: 30,
            mass: true
        )
        var versions = [mass]
        var sameDayIDs: [UUID] = []
        for hour in 1...12 {
            let id = UUID()
            sameDayIDs.append(id)
            versions.append(version(id: id, at: date(year: 2026, month: 12, day: 10, hour: hour, minute: 0), hour: 19, minute: 30, mass: false))
        }
        let staleID = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
        versions.append(version(
            id: staleID,
            at: date(year: 2026, month: 11, day: 1, hour: 8, minute: 0),
            hour: 5,
            minute: 0,
            mass: true
        ))
        for day in 1...20 {
            versions.append(version(
                id: UUID(),
                at: date(year: 2026, month: 11, day: 20, hour: 15, minute: 0).addingTimeInterval(TimeInterval(day) * 24 * 60 * 60),
                hour: 7,
                minute: day,
                mass: false
            ))
        }

        let pruned = AlarmHistoryLog(versions: versions).pruned(now: now, calendar: calendar)
        XCTAssertLessThanOrEqual(pruned.versions.count, AlarmHistoryLimits.maxVersions)
        XCTAssertTrue(pruned.versions.contains { $0.id == massID })
        XCTAssertEqual(pruned.versions.first { $0.id == massID }?.alarms.first?.hour, 6)
        XCTAssertEqual(pruned.versions.first { $0.id == massID }?.alarms.first?.minute, 30)
        XCTAssertFalse(pruned.versions.contains { $0.id == staleID })
        XCTAssertFalse(pruned.versions.contains { $0.id == sameDayIDs[0] })
        XCTAssertTrue(pruned.versions.contains { $0.id == sameDayIDs[11] })

        let onlyOld = AlarmHistoryLog(versions: [version(
            id: staleID,
            at: date(year: 2026, month: 10, day: 1, hour: 8, minute: 0),
            hour: 5,
            minute: 15,
            mass: false
        )])
        XCTAssertEqual(onlyOld.pruned(now: now, calendar: calendar).versions.map(\.id), [staleID])

        let hugeLabel = String(repeating: "a", count: 120_000)
        let oldestMass = version(id: massID, at: now.addingTimeInterval(-3_600), hour: 6, minute: 30, mass: true)
        let middle = version(id: UUID(), at: now.addingTimeInterval(-1_800), hour: 19, minute: 30, mass: false, label: hugeLabel)
        let newestID = UUID(uuidString: "00000000-0000-0000-0000-000000000012")!
        let newest = version(id: newestID, at: now, hour: 19, minute: 30, mass: false, label: hugeLabel)
        let fitted = AlarmHistoryLog(versions: [oldestMass, middle, newest]).pruned(now: now, calendar: calendar)
        XCTAssertEqual(Set(fitted.versions.map(\.id)), Set([massID, newestID]))
        XCTAssertEqual(fitted.versions.first?.id, newestID)
    }

    func testRestorePutsBackSavedFieldsAndLeavesNewerAlarmsInPlace() throws {
        let work = UUID()
        let missingGroup = UUID()
        let ringsOn = date(year: 2026, month: 12, day: 12, hour: 8, minute: 15)
        let oneShotAt = date(year: 2026, month: 12, day: 13, hour: 21, minute: 5)
        let workAlarm = alarm(
            hour: 6,
            minute: 30,
            days: [.friday, .monday],
            label: "Work",
            sound: "rise",
            group: work,
            enabled: true,
            snoozeMinutes: 9,
            note: "old note",
            song: "https://open.spotify.com/track/old"
        )
        let dated = alarm(hour: 8, minute: 15, label: "Once", enabled: false, firesOnceAt: ringsOn)
        let oneShot = alarm(hour: 21, minute: 5, label: "Trip", enabled: true, schedule: .oneShot(fireAt: oneShotAt))
        let gone = alarm(hour: 5, minute: 0, label: "Removed")
        let orphan = alarm(hour: 4, minute: 45, label: "Loose", group: missingGroup, enabled: true)
        let saved = AlarmHistoryVersion(
            id: UUID(),
            capturedAt: now.addingTimeInterval(-3_600),
            beforeMassChange: true,
            alarms: AlarmHistoryAlarm.capturing([workAlarm, dated, oneShot, gone, orphan], calendar: calendar)
        )

        var currentWork = workAlarm
        currentWork.schedule = .wallClock(hour: 19, minute: 30, repeatDays: [])
        currentWork.label = "Late"
        currentWork.soundID = "classic"
        currentWork.isEnabled = false
        currentWork.groupID = nil
        currentWork.snoozeMinutes = 4
        currentWork.note = "keep this note"
        currentWork.songLink = SongLink(url: URL(string: "https://open.spotify.com/track/keep")!, service: .spotify)
        currentWork.videoFileID = "clip"
        currentWork.countdownLead = 30

        var currentDated = dated
        currentDated.schedule = .wallClock(hour: 19, minute: 30, repeatDays: [.sunday])
        currentDated.firesOnceAt = nil
        currentDated.isEnabled = true
        currentDated.label = "Moved"

        var currentShot = oneShot
        currentShot.schedule = .wallClock(hour: 19, minute: 30, repeatDays: [])
        currentShot.label = "Moved shot"

        var currentOrphan = orphan
        currentOrphan.schedule = .wallClock(hour: 19, minute: 30, repeatDays: [])
        currentOrphan.groupID = missingGroup
        currentOrphan.label = "Still loose"

        let newer = alarm(hour: 10, minute: 0, label: "Added later", sound: "chime", enabled: true)
        let friend = alarm(
            hour: 11,
            minute: 0,
            label: "From Ola",
            origin: .remote(senderID: UUID(), senderName: "Ola", commandID: UUID())
        )
        let current = [currentWork, currentDated, currentShot, currentOrphan, newer, friend]
        var groups = AlarmLibrary()
        groups.addGroup(name: "Work")
        groups.groups[0].id = work
        let plan = AlarmHistoryRestore.plan(
            version: saved,
            alarms: current,
            groups: groups.groups,
            calendar: calendar
        )

        XCTAssertEqual(plan.alarms.map(\.id), current.map(\.id))
        XCTAssertEqual(plan.updatedCount, 4)
        XCTAssertEqual(plan.newerOwnCount, 1)
        XCTAssertEqual(plan.removedCount, 1)
        XCTAssertFalse(plan.alarms.contains { $0.id == gone.id })

        let restoredWork = try XCTUnwrap(plan.alarms.first { $0.id == workAlarm.id })
        XCTAssertEqual(restoredWork.schedule, .wallClock(hour: 6, minute: 30, repeatDays: [.monday, .friday]))
        XCTAssertTrue(restoredWork.isEnabled)
        XCTAssertEqual(restoredWork.soundID, "rise")
        XCTAssertEqual(restoredWork.label, "Work")
        XCTAssertEqual(restoredWork.groupID, work)
        XCTAssertEqual(restoredWork.snoozeMinutes, 4)
        XCTAssertEqual(restoredWork.note, "keep this note")
        XCTAssertEqual(restoredWork.songLink?.url.absoluteString, "https://open.spotify.com/track/keep")
        XCTAssertEqual(restoredWork.videoFileID, "clip")
        XCTAssertEqual(restoredWork.countdownLead, 30)

        let restoredDated = try XCTUnwrap(plan.alarms.first { $0.id == dated.id })
        XCTAssertEqual(restoredDated.schedule.hour, 8)
        XCTAssertEqual(restoredDated.schedule.minute, 15)
        XCTAssertEqual(restoredDated.firesOnceAt, ringsOn)
        XCTAssertFalse(restoredDated.isEnabled)
        XCTAssertEqual(restoredDated.label, "Once")

        let restoredShot = try XCTUnwrap(plan.alarms.first { $0.id == oneShot.id })
        XCTAssertEqual(restoredShot.schedule, .oneShot(fireAt: oneShotAt))
        XCTAssertEqual(restoredShot.label, "Trip")

        let restoredOrphan = try XCTUnwrap(plan.alarms.first { $0.id == orphan.id })
        XCTAssertNil(restoredOrphan.groupID)
        XCTAssertEqual(restoredOrphan.label, "Loose")
        XCTAssertTrue(restoredOrphan.isEnabled)

        let keptNewer = try XCTUnwrap(plan.alarms.first { $0.id == newer.id })
        XCTAssertEqual(keptNewer, newer)
        let keptFriend = try XCTUnwrap(plan.alarms.first { $0.id == friend.id })
        XCTAssertEqual(keptFriend, friend)

        groups.setGroupEnabled(false, groupID: work)
        let whileOff = AlarmHistoryRestore.applying(
            try XCTUnwrap(saved.alarms.first { $0.id == workAlarm.id }),
            to: currentWork,
            groups: groups.groups
        )
        XCTAssertFalse(whileOff.isEnabled)
        XCTAssertEqual(whileOff.resumeWhenGroupEnables, true)
        XCTAssertEqual(whileOff.groupID, work)
        XCTAssertEqual(whileOff.schedule.hour, 6)
    }

    func testHistoryRoundTripsAndUsesItsOwnCloudKitRecord() throws {
        XCTAssertEqual(PersonalCloudRecord.name, "personal-library")
        XCTAssertEqual(PersonalCloudRecord.field, "grantJSON")
        XCTAssertEqual(PersonalCloudRecord.type, "WMRoot")
        XCTAssertEqual(AlarmHistoryRecord.name, "personal-alarm-history")
        XCTAssertEqual(AlarmHistoryRecord.field, PersonalCloudRecord.field)
        XCTAssertEqual(AlarmHistoryRecord.type, PersonalCloudRecord.type)
        XCTAssertNotEqual(AlarmHistoryRecord.name, PersonalCloudRecord.name)
        XCTAssertFalse(AlarmHistoryRecord.name.hasPrefix("grant-"))

        let first = alarm(hour: 6, minute: 30, days: [.monday], label: "Work")
        var later = first
        later.schedule = .wallClock(hour: 19, minute: 30, repeatDays: [])
        let log = AlarmHistoryLog.recording(
            previous: [first],
            next: [later],
            into: AlarmHistoryLog(),
            at: now,
            calendar: calendar
        )
        let json = try XCTUnwrap(AlarmHistoryLog.json(log))
        let decoded = try XCTUnwrap(AlarmHistoryLog.decode(json))
        XCTAssertEqual(decoded, log)
        XCTAssertEqual(AlarmHistoryLog.json(decoded), json)
        XCTAssertFalse(json.contains("personal-library"))

        let name = "wakito.tests.alarm-history.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        log.save(to: defaults)
        let loaded = AlarmHistoryLog.load(from: defaults, now: now, calendar: calendar)
        XCTAssertEqual(loaded, log)
        defaults.removePersistentDomain(forName: name)
    }

    func testFirstManualSaveStoresTheCurrentOwnAlarms() throws {
        let manualID = UUID(uuidString: "00000000-0000-0000-0000-0000000000b1")!
        let morning = alarm(hour: 6, minute: 30, days: [.monday], label: "Work", sound: "rise")
        let friend = alarm(
            hour: 9,
            minute: 0,
            label: "From Ola",
            origin: .remote(senderID: UUID(), senderName: "Ola", commandID: UUID())
        )
        var later = morning
        later.schedule = .wallClock(hour: 19, minute: 30, repeatDays: [])
        let automatic = AlarmHistoryLog.recording(
            previous: [morning, friend],
            next: [later, friend],
            into: AlarmHistoryLog(),
            at: now,
            calendar: calendar,
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000b2")!
        )
        XCTAssertNil(automatic.manualCopy)

        let saved = AlarmHistoryLog.savingManual(
            alarms: [later, friend],
            into: automatic,
            at: now.addingTimeInterval(30),
            calendar: calendar,
            id: manualID
        )
        let manual = try XCTUnwrap(saved.manualCopy)
        XCTAssertEqual(manual.id, manualID)
        XCTAssertTrue(manual.manual)
        XCTAssertFalse(manual.beforeMassChange)
        XCTAssertEqual(manual.capturedAt, now.addingTimeInterval(30))
        XCTAssertEqual(manual.alarms.map(\.id), [morning.id])
        XCTAssertEqual(manual.alarms.first?.hour, 19)
        XCTAssertEqual(manual.alarms.first?.minute, 30)
        XCTAssertEqual(manual.alarms.first?.soundID, "rise")
        XCTAssertEqual(saved.versions.filter(\.manual).count, 1)
        let earlier = try XCTUnwrap(saved.versions.first { $0.id == automatic.versions[0].id })
        XCTAssertFalse(earlier.manual)
        XCTAssertEqual(earlier.alarms.first?.hour, 6)
        XCTAssertEqual(earlier.alarms.first?.minute, 30)

        let friendsOnly = AlarmHistoryLog.savingManual(
            alarms: [friend],
            into: AlarmHistoryLog(),
            at: now,
            calendar: calendar,
            id: manualID
        )
        XCTAssertEqual(friendsOnly.manualCopy?.alarms, [])
        XCTAssertEqual(friendsOnly.manualCopy?.id, manualID)

        let json = try XCTUnwrap(AlarmHistoryLog.json(saved))
        XCTAssertTrue(json.contains("\"manual\":true"))
        XCTAssertFalse(json.contains("personal-library"))
        XCTAssertEqual(AlarmHistoryRecord.name, "personal-alarm-history")
        XCTAssertEqual(AlarmHistoryRecord.field, "grantJSON")
        XCTAssertEqual(AlarmHistoryLog.decode(json), saved)
        var legacy = json.replacingOccurrences(of: ",\"manual\":true", with: "")
        legacy = legacy.replacingOccurrences(of: ",\"manual\":false", with: "")
        XCTAssertFalse(legacy.contains("\"manual\""))
        let decoded = try XCTUnwrap(AlarmHistoryLog.decode(legacy))
        XCTAssertTrue(decoded.versions.allSatisfy { !$0.manual })
        XCTAssertEqual(
            decoded.versions.map(\.id).sorted { $0.uuidString < $1.uuidString },
            saved.versions.map(\.id).sorted { $0.uuidString < $1.uuidString }
        )
        XCTAssertEqual(
            decoded.versions.first { $0.id == manualID }?.alarms,
            manual.alarms
        )
    }

    func testUpdatingTheManualCopyOverwritesOnlyThatCopy() throws {
        let manualID = UUID(uuidString: "00000000-0000-0000-0000-0000000000a1")!
        let automaticID = UUID(uuidString: "00000000-0000-0000-0000-0000000000a2")!
        let morning = alarm(hour: 6, minute: 30, days: [.monday], label: "Work")
        let school = alarm(hour: 7, minute: 0, days: [.friday], label: "School")
        var morningLater = morning
        morningLater.schedule = .wallClock(hour: 6, minute: 45, repeatDays: [.monday])
        let automatic = AlarmHistoryLog.recording(
            previous: [morning, school],
            next: [morningLater, school],
            into: AlarmHistoryLog(),
            at: now,
            calendar: calendar,
            id: automaticID
        )
        XCTAssertFalse(automatic.versions[0].beforeMassChange)
        let saved = AlarmHistoryLog.savingManual(
            alarms: [morning, school],
            into: automatic,
            at: now.addingTimeInterval(60),
            calendar: calendar,
            id: manualID
        )
        XCTAssertEqual(saved.manualCopy?.alarms, automatic.versions[0].alarms)

        let bad = [morning, school].map { alarm -> Alarm in
            var copy = alarm
            copy.schedule = .wallClock(hour: 19, minute: 30, repeatDays: [])
            return copy
        }
        let afterEdit = AlarmHistoryLog.recording(
            previous: [morning, school],
            next: bad,
            into: saved,
            at: now.addingTimeInterval(120),
            calendar: calendar,
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000a3")!
        )
        let untouched = try XCTUnwrap(afterEdit.manualCopy)
        XCTAssertEqual(untouched.id, manualID)
        XCTAssertFalse(untouched.beforeMassChange)
        XCTAssertEqual(untouched.alarms.first { $0.id == morning.id }?.minute, 30)
        XCTAssertEqual(untouched.alarms.first { $0.id == school.id }?.hour, 7)
        let flagged = try XCTUnwrap(afterEdit.versions.first { $0.id == automaticID })
        XCTAssertFalse(flagged.manual)
        XCTAssertTrue(flagged.beforeMassChange)
        XCTAssertEqual(flagged.alarms.first { $0.id == morning.id }?.minute, 30)
        XCTAssertEqual(afterEdit.versions.filter(\.manual).count, 1)
        XCTAssertFalse(afterEdit.versions.contains { $0.id == UUID(uuidString: "00000000-0000-0000-0000-0000000000a3") })

        let updated = AlarmHistoryLog.savingManual(
            alarms: bad,
            into: afterEdit,
            at: now.addingTimeInterval(180),
            calendar: calendar,
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000a4")!
        )
        XCTAssertEqual(updated.versions.filter(\.manual).map(\.id), [manualID])
        let replaced = try XCTUnwrap(updated.manualCopy)
        XCTAssertEqual(replaced.capturedAt, now.addingTimeInterval(180))
        XCTAssertEqual(replaced.alarms.first { $0.id == morning.id }?.hour, 19)
        XCTAssertEqual(replaced.alarms.first { $0.id == morning.id }?.minute, 30)
        XCTAssertEqual(replaced.alarms.first { $0.id == school.id }?.hour, 19)
        let stillThere = try XCTUnwrap(updated.versions.first { $0.id == automaticID })
        XCTAssertFalse(stillThere.manual)
        XCTAssertEqual(stillThere.alarms.first { $0.id == morning.id }?.minute, 30)
        XCTAssertTrue(stillThere.beforeMassChange)

        var remote = replaced
        remote.capturedAt = now.addingTimeInterval(300)
        remote.alarms = AlarmHistoryAlarm.capturing([morningLater, school], calendar: calendar)
        let merged = AlarmHistoryLog.merge(
            local: updated,
            remote: AlarmHistoryLog(versions: [remote]),
            now: now.addingTimeInterval(300),
            calendar: calendar
        )
        XCTAssertEqual(merged.manualCopy?.id, manualID)
        XCTAssertEqual(merged.manualCopy?.alarms.first { $0.id == morning.id }?.minute, 45)
        XCTAssertEqual(merged.versions.first { $0.id == automaticID }?.alarms.first { $0.id == morning.id }?.minute, 30)

        var stripped = try XCTUnwrap(merged.manualCopy)
        stripped.manual = false
        stripped.capturedAt = now.addingTimeInterval(400)
        stripped.alarms = AlarmHistoryAlarm.capturing(bad, calendar: calendar)
        let kept = AlarmHistoryLog.merge(
            local: merged,
            remote: AlarmHistoryLog(versions: [stripped]),
            now: now.addingTimeInterval(400),
            calendar: calendar
        )
        XCTAssertTrue(kept.manualCopy?.manual ?? false)
        XCTAssertEqual(kept.manualCopy?.alarms.first { $0.id == morning.id }?.minute, 45)

        let otherID = UUID(uuidString: "00000000-0000-0000-0000-0000000000a5")!
        let otherPhone = AlarmHistoryLog.savingManual(
            alarms: bad,
            into: AlarmHistoryLog(),
            at: now.addingTimeInterval(90),
            calendar: calendar,
            id: otherID
        )
        let collapsed = AlarmHistoryLog.merge(
            local: saved,
            remote: otherPhone,
            now: now.addingTimeInterval(90),
            calendar: calendar
        )
        XCTAssertEqual(collapsed.versions.filter(\.manual).map(\.id), [otherID])
        XCTAssertTrue(collapsed.versions.contains { $0.id == manualID && !$0.manual })
    }

    func testPruningDoesNotRemoveTheManualCopy() {
        let manualID = UUID(uuidString: "00000000-0000-0000-0000-0000000000c1")!
        let manual = version(
            id: manualID,
            at: now.addingTimeInterval(-40 * 24 * 60 * 60),
            hour: 6,
            minute: 30,
            mass: false,
            manual: true
        )
        var versions = [manual]
        var sameDayIDs: [UUID] = []
        for hour in 1...12 {
            let id = UUID()
            sameDayIDs.append(id)
            versions.append(version(
                id: id,
                at: date(year: 2026, month: 12, day: 10, hour: hour, minute: 0),
                hour: 19,
                minute: 30,
                mass: false
            ))
        }
        let staleID = UUID(uuidString: "00000000-0000-0000-0000-0000000000c2")!
        versions.append(version(
            id: staleID,
            at: date(year: 2026, month: 11, day: 1, hour: 8, minute: 0),
            hour: 5,
            minute: 0,
            mass: true
        ))
        for day in 1...20 {
            versions.append(version(
                id: UUID(),
                at: date(year: 2026, month: 11, day: 20, hour: 15, minute: 0).addingTimeInterval(TimeInterval(day) * 24 * 60 * 60),
                hour: 7,
                minute: day,
                mass: false
            ))
        }

        let onlyManual = AlarmHistoryLog(versions: [manual]).pruned(now: now, calendar: calendar)
        XCTAssertEqual(onlyManual.manualCopy?.id, manualID)
        XCTAssertEqual(onlyManual.versions.map(\.id), [manualID])

        let pruned = AlarmHistoryLog(versions: versions).pruned(now: now, calendar: calendar)
        XCTAssertEqual(pruned.versions.filter(\.manual).map(\.id), [manualID])
        XCTAssertEqual(pruned.manualCopy?.alarms.first?.hour, 6)
        XCTAssertEqual(pruned.manualCopy?.alarms.first?.minute, 30)
        XCTAssertFalse(pruned.versions.contains { $0.id == staleID })
        XCTAssertFalse(pruned.versions.contains { $0.id == sameDayIDs[0] })
        XCTAssertTrue(pruned.versions.contains { $0.id == sameDayIDs[11] })
        XCTAssertLessThanOrEqual(pruned.versions.filter { !$0.manual }.count, AlarmHistoryLimits.maxVersions)

        let hugeLabel = String(repeating: "a", count: 120_000)
        let ordinaryID = UUID(uuidString: "00000000-0000-0000-0000-0000000000c3")!
        let newestID = UUID(uuidString: "00000000-0000-0000-0000-0000000000c4")!
        let hugeManual = version(
            id: manualID,
            at: now.addingTimeInterval(-3_600),
            hour: 6,
            minute: 15,
            mass: false,
            label: hugeLabel,
            manual: true
        )
        let ordinary = version(
            id: ordinaryID,
            at: now.addingTimeInterval(-1_800),
            hour: 8,
            minute: 0,
            mass: false
        )
        let newest = version(
            id: newestID,
            at: now,
            hour: 19,
            minute: 30,
            mass: false,
            label: hugeLabel
        )
        let fitted = AlarmHistoryLog(versions: [hugeManual, ordinary, newest]).pruned(now: now, calendar: calendar)
        XCTAssertEqual(fitted.manualCopy?.id, manualID)
        XCTAssertEqual(fitted.manualCopy?.alarms.first?.minute, 15)
        XCTAssertTrue(fitted.versions.contains { $0.id == newestID })
        XCTAssertFalse(fitted.versions.contains { $0.id == ordinaryID })
    }

    func testRestorePutsBackTheManualCopy() throws {
        let manualID = UUID(uuidString: "00000000-0000-0000-0000-0000000000d1")!
        let morning = alarm(hour: 6, minute: 30, days: [.monday], label: "Work", sound: "rise", enabled: true)
        let evening = alarm(hour: 21, minute: 0, label: "Evening", enabled: false)
        let friend = alarm(
            hour: 9,
            minute: 0,
            label: "From Ola",
            origin: .remote(senderID: UUID(), senderName: "Ola", commandID: UUID())
        )
        let saved = AlarmHistoryLog.savingManual(
            alarms: [morning, evening, friend],
            into: AlarmHistoryLog(),
            at: now.addingTimeInterval(-3_600),
            calendar: calendar,
            id: manualID
        )
        let manual = try XCTUnwrap(saved.manualCopy)
        XCTAssertFalse(manual.alarms.contains { $0.id == friend.id })

        var changed = morning
        changed.schedule = .wallClock(hour: 19, minute: 30, repeatDays: [])
        changed.label = "Late"
        changed.soundID = "classic"
        changed.isEnabled = false
        let newer = alarm(hour: 10, minute: 0, label: "Added later", enabled: true)
        let plan = AlarmHistoryRestore.plan(
            version: manual,
            alarms: [changed, evening, newer, friend],
            groups: [],
            calendar: calendar
        )
        XCTAssertEqual(plan.updatedCount, 1)
        XCTAssertEqual(plan.newerOwnCount, 1)
        XCTAssertEqual(plan.removedCount, 0)
        XCTAssertEqual(plan.alarms.map(\.id), [changed.id, evening.id, newer.id, friend.id])

        let restored = try XCTUnwrap(plan.alarms.first { $0.id == morning.id })
        XCTAssertEqual(restored.schedule, .wallClock(hour: 6, minute: 30, repeatDays: [.monday]))
        XCTAssertEqual(restored.label, "Work")
        XCTAssertEqual(restored.soundID, "rise")
        XCTAssertTrue(restored.isEnabled)
        XCTAssertEqual(try XCTUnwrap(plan.alarms.first { $0.id == evening.id }), evening)
        XCTAssertEqual(try XCTUnwrap(plan.alarms.first { $0.id == newer.id }), newer)
        XCTAssertEqual(try XCTUnwrap(plan.alarms.first { $0.id == friend.id }), friend)
    }

    private func version(
        id: UUID,
        at date: Date,
        hour: Int,
        minute: Int,
        mass: Bool,
        label: String = "Alarm",
        manual: Bool = false
    ) -> AlarmHistoryVersion {
        AlarmHistoryVersion(
            id: id,
            capturedAt: date,
            beforeMassChange: mass,
            alarms: [AlarmHistoryAlarm(
                id: UUID(),
                hour: hour,
                minute: minute,
                repeatDays: [],
                ringsOn: nil,
                oneShotAt: nil,
                isEnabled: true,
                soundID: "classic",
                label: label,
                groupID: nil
            )],
            manual: manual
        )
    }

    private func date(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func alarm(
        hour: Int,
        minute: Int,
        days: [Weekday] = [],
        label: String,
        sound: String = "classic",
        group: UUID? = nil,
        enabled: Bool = true,
        firesOnceAt: Date? = nil,
        schedule: AlarmSchedule? = nil,
        snoozeMinutes: Int = 9,
        note: String? = nil,
        song: String? = nil,
        origin: AlarmOrigin = .local
    ) -> Alarm {
        Alarm(
            id: UUID(),
            schedule: schedule ?? .wallClock(hour: hour, minute: minute, repeatDays: days),
            label: label,
            soundID: sound,
            snoozeEnabled: true,
            snoozeMinutes: snoozeMinutes,
            isEnabled: enabled,
            groupID: group,
            songLink: song.flatMap { SongLink(url: URL(string: $0)!, service: .spotify) },
            note: note,
            firesOnceAt: firesOnceAt,
            origin: origin,
            resumeWhenGroupEnables: nil
        )
    }
}

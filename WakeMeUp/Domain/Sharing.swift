import Foundation

struct Participant: Codable, Equatable, Hashable, Identifiable {
    var id: UUID
    var displayName: String
}

enum GrantState: String, Codable, Equatable {
    case pending
    case active
    case revoked
}

struct ShareGrant: Codable, Equatable, Hashable, Identifiable {
    var id: UUID
    var inviteCode: String
    var secret: String
    var owner: Participant
    var grantee: Participant?
    var state: GrantState
    var createdAt: Date
    var cloudKitRootRecordName: String?
    var cloudKitZoneName: String?
    var cloudKitOwnerName: String?
    var cloudKitShareRecordName: String? = nil
    /// Name the inviter typed for the other person. This stays the inviter's label.
    var inviteeName: String? = nil
    /// Share URL the invitee publishes so the inviter can wake them too.
    var returnInviteURL: String? = nil
    /// True on the share created automatically after accepting someone else's invite.
    var reciprocal: Bool? = nil
    /// The accepted grant this reciprocal share answers.
    var reciprocalForGrantID: UUID? = nil
    /// Wake-up reports the invited person wrote back onto this phone's share.
    var wakeReports: [WakeReport]? = nil
    /// Either person can pause the contact. Stored inside grantJSON, so it needs no new CloudKit field.
    var collaborationPaused: Bool? = nil
    var collaborationPausedAt: Date? = nil
    var collaborationPausedBy: UUID? = nil
    /// One mark per person. Each side resumes only their own. Nil on grants saved before this list existed.
    var collaborationPauses: [CollaborationPauseMark]? = nil
    /// Command ids the other phone has applied. Stored in grantJSON, so it needs no new CloudKit field.
    var deliveredCommandIDs: [UUID]? = nil

    func allows(sender: UUID, recipient: UUID) -> Bool {
        state == .active && grantee?.id == sender && owner.id == recipient
    }

    /// A command can travel on the share they own, or on the share this phone owns that they accepted.
    func delivers(_ command: RemoteAlarmCommand) -> Bool {
        guard state == .active, command.grantID == id else { return false }
        if allows(sender: command.senderID, recipient: command.recipientID) { return true }
        return owner.id == command.senderID && grantee?.id == command.recipientID
    }
}

enum PermissionError: Error, Equatable {
    case inviteNotFound
    case notPending
    case cannotAcceptOwnInvite
    case notAllowed
    case grantNotFound
}

struct PermissionCenter: Codable, Equatable {
    var grants: [ShareGrant] = []

    func grant(id: UUID) -> ShareGrant? {
        grants.first { $0.id == id }
    }

    func grant(code: String) -> ShareGrant? {
        grants.first { $0.inviteCode == code }
    }

    @discardableResult
    mutating func createInvite(
        owner: Participant,
        now: Date,
        code: String,
        secret: String
    ) -> ShareGrant {
        let grant = ShareGrant(
            id: UUID(),
            inviteCode: code,
            secret: secret,
            owner: owner,
            grantee: nil,
            state: .pending,
            createdAt: now,
            cloudKitRootRecordName: nil,
            cloudKitZoneName: nil,
            cloudKitOwnerName: nil
        )
        grants.append(grant)
        return grant
    }

    @discardableResult
    mutating func accept(code: String, grantee: Participant, now: Date) throws -> ShareGrant {
        guard let index = grants.firstIndex(where: { $0.inviteCode == code }) else {
            throw PermissionError.inviteNotFound
        }
        guard grants[index].state == .pending else { throw PermissionError.notPending }
        guard grants[index].owner.id != grantee.id else { throw PermissionError.cannotAcceptOwnInvite }
        grants[index].grantee = grantee
        grants[index].state = .active
        return grants[index]
    }

    @discardableResult
    mutating func revoke(grantID: UUID, by actor: UUID) throws -> ShareGrant {
        guard let index = grants.firstIndex(where: { $0.id == grantID }) else {
            throw PermissionError.grantNotFound
        }
        let grant = grants[index]
        let allowed = grant.owner.id == actor || grant.grantee?.id == actor
        guard allowed else { throw PermissionError.notAllowed }
        guard grant.state != .revoked else { return grant }
        grants[index].state = .revoked
        return grants[index]
    }

    func authorize(sender: UUID, recipient: UUID) throws -> ShareGrant {
        guard let grant = grants.first(where: { $0.allows(sender: sender, recipient: recipient) }) else {
            throw PermissionError.notAllowed
        }
        return grant
    }

    mutating func replace(_ grant: ShareGrant) {
        if let index = grants.firstIndex(where: { $0.id == grant.id }) {
            grants[index] = grant
        } else {
            grants.append(grant)
        }
    }

    /// Drops invites that never received an iCloud share link.
    mutating func removeUnsharedInvites() {
        grants.removeAll { $0.state == .pending && $0.cloudKitRootRecordName == nil }
    }
}

enum InviteLinkPolicy {
    /// A pending invite can be opened by anyone who has the link. After the first
    /// person accepts, or after the owner revokes it, the link stops accepting new people.
    static func allowsAnyoneWithLink(grantState: GrantState) -> Bool {
        grantState == .pending
    }

    static func url(from inviteCode: String) -> URL? {
        let trimmed = inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    static func isCloudShare(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else { return false }
        let host = url.host?.lowercased() ?? ""
        return host == "icloud.com" || host.hasSuffix(".icloud.com")
    }

    /// Pulls an iCloud share link out of a message that also contains other words.
    static func cloudShareURL(from text: String) -> URL? {
        let pieces = text.split { $0.isWhitespace || $0 == "\n" || $0 == "\r" }
        for piece in pieces {
            let trimmed = piece.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'“”"))
            guard let url = URL(string: String(trimmed)), isCloudShare(url) else { continue }
            return url
        }
        return nil
    }
}

enum ShareRoster {
    /// People who accepted an invite to this phone. They can set alarms here.
    static func canSetAlarmsHere(profileID: UUID, grants: [ShareGrant]) -> [ShareGrant] {
        grants.filter { $0.owner.id == profileID && $0.state != .revoked }
    }

    /// Phones this person can set, because they accepted that phone's invite.
    static func phonesICanSet(profileID: UUID, grants: [ShareGrant]) -> [ShareGrant] {
        grants.filter { $0.grantee?.id == profileID && $0.state == .active }
    }
}

enum GroupButtonPolicy {
    /// A group can be started as soon as anyone is on the contact list.
    static func canAddGroup(contactCount: Int) -> Bool {
        contactCount > 0
    }
}

enum ContactWakeBlock: Equatable {
    /// Someone paused this contact.
    case paused
    /// The invite is still waiting for them.
    case waitingForAcceptance
    /// They are on the list, but neither share can carry an alarm yet.
    case connecting
    /// The share that would carry the alarm could not be reached.
    case unreachable
}

enum ContactWakeRoute: Equatable {
    /// Write into their zone. This phone accepted their share.
    case theirZone(UUID)
    /// Write into the share they accepted from this phone.
    case myZone(UUID)

    var grantID: UUID {
        switch self {
        case let .theirZone(id), let .myZone(id): id
        }
    }
}

enum ContactActionPolicy {
    static func canWake(_ contact: SharingContact) -> Bool {
        contact.wakeGrantID != nil
    }

    static func canAddToGroup(_ contact: SharingContact) -> Bool {
        contact.memberID != nil
    }

    /// An accepted share in either direction can carry Wake now and Set alarm.
    /// Their zone is preferred. The share they accepted is used when the return share is not on this phone yet.
    static func route(for contact: SharingContact, grants: [ShareGrant]) -> ContactWakeRoute? {
        if let id = contact.wakeGrantID,
           let grant = grants.first(where: { $0.id == id }),
           grant.state == .active,
           grant.grantee != nil {
            return .theirZone(id)
        }
        if let id = contact.hostedGrantID,
           let grant = grants.first(where: { $0.id == id }),
           grant.state == .active,
           grant.grantee != nil {
            return .myZone(id)
        }
        return nil
    }

    static func block(
        contact: SharingContact,
        grants: [ShareGrant],
        paused: Bool,
        unreachableGrantIDs: Set<UUID>
    ) -> ContactWakeBlock? {
        if paused { return .paused }
        guard let route = route(for: contact, grants: grants) else {
            return contact.isPending ? .waitingForAcceptance : .connecting
        }
        let grantID: UUID
        switch route {
        case let .theirZone(id), let .myZone(id):
            grantID = id
        }
        if unreachableGrantIDs.contains(grantID) { return .unreachable }
        return nil
    }

    static func message(_ block: ContactWakeBlock, name: String) -> String {
        switch block {
        case .paused:
            String(format: String(localized: "sharing.tile.paused"), name)
        case .waitingForAcceptance:
            String(localized: "sharing.tile.pending")
        case .connecting:
            String(format: String(localized: "sharing.tile.connecting"), name)
        case .unreachable:
            String(localized: "sharing.tile.offline")
        }
    }
}

/// Who can receive a ringtone from the Współpraca screen. Several people and groups can be ticked together.
enum RingtoneSendRoster {
    struct Person: Equatable, Identifiable {
        var id: String
        var name: String
        var grantID: UUID
    }

    struct Group: Equatable, Identifiable {
        var id: UUID
        var name: String
        var grantIDs: [UUID]
    }

    static func people(
        contacts: [SharingContact],
        grants: [ShareGrant],
        profileID: UUID,
        unreachableGrantIDs: Set<UUID>
    ) -> [Person] {
        contacts.compactMap { contact in
            let paused = CollaborationPause.isPaused(contact: contact, profileID: profileID, grants: grants)
            guard ContactActionPolicy.block(
                contact: contact,
                grants: grants,
                paused: paused,
                unreachableGrantIDs: unreachableGrantIDs
            ) == nil,
                  let grantID = ContactActionPolicy.route(for: contact, grants: grants)?.grantID else { return nil }
            return Person(id: contact.id, name: contact.name, grantID: grantID)
        }
    }

    static func groups(
        groups: [FriendGroup],
        contacts: [SharingContact],
        grants: [ShareGrant],
        profileID: UUID,
        unreachableGrantIDs: Set<UUID>
    ) -> [Group] {
        let reachable = Dictionary(uniqueKeysWithValues: people(
            contacts: contacts,
            grants: grants,
            profileID: profileID,
            unreachableGrantIDs: unreachableGrantIDs
        ).map { ($0.id, $0) })
        return groups.compactMap { group in
            var seen = Set<UUID>()
            let grantIDs = group.memberIDs.compactMap { member -> UUID? in
                guard let contact = contacts.first(where: { $0.memberID == member }),
                      let person = reachable[contact.id] else { return nil }
                return seen.insert(person.grantID).inserted ? person.grantID : nil
            }
            guard !grantIDs.isEmpty else { return nil }
            return Group(id: group.id, name: group.name, grantIDs: grantIDs)
        }
    }

    /// Grants for the ticked rows. A person who is also in a ticked group is included once, people first.
    static func grantIDs(
        people: [Person],
        groups: [Group],
        selectedPeople: Set<String>,
        selectedGroups: Set<UUID>
    ) -> [UUID] {
        var seen = Set<UUID>()
        var ids: [UUID] = []
        func add(_ id: UUID) {
            if seen.insert(id).inserted { ids.append(id) }
        }
        for person in people where selectedPeople.contains(person.id) {
            add(person.grantID)
        }
        for group in groups where selectedGroups.contains(group.id) {
            group.grantIDs.forEach(add)
        }
        return ids
    }
}

enum PersonName {
    static func nonempty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    static func formatted(_ components: PersonNameComponents?) -> String? {
        guard let components else { return nil }
        return nonempty(PersonNameComponentsFormatter().string(from: components))
    }

    /// Name typed in Twoje imię, or the iCloud name when that field is empty.
    static func ownName(entered: String?, cloud: String?) -> String? {
        nonempty(entered) ?? nonempty(cloud)
    }

    /// Inviter-side label. The name typed while inviting wins over the name they chose.
    static func inviterLabel(inviteeName: String?, theirName: String?, generic: String) -> String {
        nonempty(inviteeName) ?? nonempty(theirName) ?? generic
    }

    static func listLabel(for grant: ShareGrant, profileID: UUID, grants: [ShareGrant], generic: String) -> String {
        if grant.owner.id == profileID {
            if grant.reciprocal == true {
                // The other person did not get a name typed on this share. Prefer the name they chose.
                return inviterLabel(inviteeName: grant.grantee?.displayName, theirName: grant.inviteeName, generic: generic)
            }
            return inviterLabel(inviteeName: grant.inviteeName, theirName: grant.grantee?.displayName, generic: generic)
        }
        if let mine = grants.first(where: { owned in
            guard owned.owner.id == profileID, owned.reciprocal != true else { return false }
            if owned.grantee?.id == grant.owner.id { return true }
            if let url = owned.returnInviteURL, url == grant.inviteCode { return true }
            return false
        }), let label = nonempty(mine.inviteeName) {
            return label
        }
        return nonempty(grant.owner.displayName) ?? generic
    }

    /// The person who wrote the command, not the person who receives it.
    /// A stored name wins. Otherwise the id is matched to the owner or the participant on this share.
    static func senderName(command: RemoteAlarmCommand, grant: ShareGrant) -> String {
        if let written = nonempty(command.senderName) { return written }
        if grant.owner.id == command.senderID {
            return nonempty(grant.owner.displayName) ?? ""
        }
        if grant.grantee?.id == command.senderID {
            return nonempty(grant.grantee?.displayName) ?? nonempty(grant.inviteeName) ?? ""
        }
        return ""
    }
}

enum ShareLinkingStatus {
    /// "Connecting both ways" is only shown while that step runs. Success and failure both put the previous line back.
    static func afterStep(previous: String?) -> String? {
        previous
    }
}

enum HandshakeAction: Equatable {
    /// Invitee creates the share in their own zone so the inviter can ring them.
    case createReturnShare(acceptedID: UUID)
    /// Invitee writes that share's URL onto the inviter's root. The original link is not changed.
    case publishReturnURL(URL, on: UUID)
    /// Inviter accepts that URL in the background. Nobody has to open it.
    case acceptReturnURL(URL)
}

enum HandshakePlanner {
    /// One link from the inviter. The return direction is only these automatic steps.
    static func actions(profileID: UUID, grants: [ShareGrant]) -> [HandshakeAction] {
        var actions: [HandshakeAction] = []
        for grant in grants where MutualInvite.shouldCreateReturnShare(accepted: grant, profileID: profileID, existing: grants) {
            actions.append(.createReturnShare(acceptedID: grant.id))
        }
        for back in grants where back.reciprocal == true && back.owner.id == profileID && back.state != .revoked {
            guard let url = InviteLinkPolicy.url(from: back.inviteCode),
                  let originalID = back.reciprocalForGrantID,
                  let original = grants.first(where: { $0.id == originalID }),
                  InviteLinkPolicy.url(from: original.returnInviteURL ?? "") == nil else { continue }
            actions.append(.publishReturnURL(url, on: originalID))
        }
        if let url = MutualInvite.returnURLToAccept(in: grants, profileID: profileID) {
            actions.append(.acceptReturnURL(url))
        }
        return actions
    }
}

enum ShareLinkLifetime {
    /// The public link stays after someone accepts. It is closed only when the owner revokes the contact.
    static func mayClosePublicLink(revoking: Bool) -> Bool {
        revoking
    }
}

enum MutualInvite {
    static func shouldCreateReturnShare(accepted: ShareGrant, profileID: UUID, existing: [ShareGrant]) -> Bool {
        guard accepted.grantee?.id == profileID, accepted.reciprocal != true else { return false }
        if let url = accepted.returnInviteURL, InviteLinkPolicy.url(from: url) != nil { return false }
        if existing.contains(where: { $0.reciprocalForGrantID == accepted.id }) { return false }
        return true
    }

    static func returnURLToAccept(in grants: [ShareGrant], profileID: UUID) -> URL? {
        for grant in grants where grant.owner.id == profileID && grant.reciprocal != true && grant.state != .revoked {
            guard let raw = grant.returnInviteURL,
                  let url = InviteLinkPolicy.url(from: raw),
                  InviteLinkPolicy.isCloudShare(url) else { continue }
            if grants.contains(where: { $0.inviteCode == url.absoluteString }) { continue }
            return url
        }
        return nil
    }
}

enum ShareChangeNotice {
    /// The invite just became active. The name is the inviter's label, then the joiner's own name.
    static func joinedName(previous: ShareGrant, updated: ShareGrant) -> String? {
        guard previous.state != .active, updated.state == .active else { return nil }
        return PersonName.nonempty(updated.inviteeName) ?? PersonName.nonempty(updated.grantee?.displayName)
    }
}

enum GrantRefreshMerge {
    /// Keeps local labels when a CloudKit fetch omits them. An empty fetched name does not clear them.
    static func merging(_ updated: ShareGrant, with local: ShareGrant) -> ShareGrant {
        var merged = updated
        merged.inviteCode = local.inviteCode
        if merged.cloudKitRootRecordName == nil { merged.cloudKitRootRecordName = local.cloudKitRootRecordName }
        if merged.cloudKitZoneName == nil { merged.cloudKitZoneName = local.cloudKitZoneName }
        if merged.cloudKitOwnerName == nil { merged.cloudKitOwnerName = local.cloudKitOwnerName }
        merged.cloudKitShareRecordName = merged.cloudKitShareRecordName ?? local.cloudKitShareRecordName
        if PersonName.nonempty(merged.inviteeName) == nil { merged.inviteeName = local.inviteeName }
        if InviteLinkPolicy.url(from: merged.returnInviteURL ?? "") == nil,
           InviteLinkPolicy.url(from: local.returnInviteURL ?? "") != nil {
            merged.returnInviteURL = local.returnInviteURL
        }
        if merged.reciprocal == nil { merged.reciprocal = local.reciprocal }
        if merged.reciprocalForGrantID == nil { merged.reciprocalForGrantID = local.reciprocalForGrantID }
        if merged.wakeReports == nil { merged.wakeReports = local.wakeReports }
        CollaborationPauseLedger.write(
            CollaborationPauseLedger.merging(
                CollaborationPauseLedger.marks(on: updated),
                CollaborationPauseLedger.marks(on: local)
            ),
            to: &merged
        )
        return merged
    }

    /// Applies the saved own name. An empty value leaves the grant unchanged.
    static func applyingOwnName(_ name: String?, to grant: ShareGrant, profileID: UUID) -> ShareGrant {
        guard let name = PersonName.nonempty(name) else { return grant }
        var copy = grant
        if copy.owner.id == profileID { copy.owner.displayName = name }
        if copy.grantee?.id == profileID { copy.grantee?.displayName = name }
        return copy
    }
}

enum InviteCode {
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    static func make(length: Int = 8, randomByte: () -> UInt8 = { UInt8.random(in: 0...255) }) -> String {
        String((0..<length).map { _ in alphabet[Int(randomByte()) % alphabet.count] })
    }
}

enum WakeStatusKind: String, Codable, Equatable {
    case up
    case asleep
}

struct WakeReport: Codable, Equatable, Hashable, Identifiable {
    var id: UUID
    var commandID: UUID
    var alarmID: UUID
    var reporterID: UUID
    var reporterName: String
    var status: WakeStatusKind
    var at: Date
}

enum WakeReportPolicy {
    static let asleepDelay: TimeInterval = 10 * 60
    /// A second snooze, without a dismissal, counts as still asleep.
    static let repeatedSnoozes = 2

    enum Outcome: Equatable {
        case up(Date)
        case asleep
        case pending
    }

    static func outcome(firedAt: Date, now: Date, snoozeCount: Int, dismissedAt: Date?) -> Outcome {
        if let dismissedAt { return .up(dismissedAt) }
        if snoozeCount >= repeatedSnoozes { return .asleep }
        if now.timeIntervalSince(firedAt) >= asleepDelay { return .asleep }
        return .pending
    }
}

enum WakeStatusNotice {
    static func text(name: String, status: WakeStatusKind, at: Date, calendar: Calendar = .current) -> String {
        let who = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let person = who.isEmpty ? String(localized: "sharing.someone") : who
        switch status {
        case .up:
            let parts = ClockFormat.parts(
                hour: calendar.component(.hour, from: at),
                minute: calendar.component(.minute, from: at),
                locale: .current,
                timeZone: calendar.timeZone
            )
            let time = parts.period.isEmpty ? parts.time : "\(parts.time) \(parts.period)"
            return String(format: String(localized: "sharing.wake.up"), person, time)
        case .asleep:
            return String(format: String(localized: "sharing.wake.asleep"), person)
        }
    }
}

enum WakeStatusApply {
    struct Change: Equatable {
        var commandID: UUID
        var status: WakeStatusKind
        var at: Date
        var notice: String
    }

    /// An "up" report replaces "asleep". A later "asleep" does not replace "up".
    static func changes(
        reports: [WakeReport],
        sent: [SentAlarm],
        name: (WakeReport) -> String,
        calendar: Calendar = .current
    ) -> [Change] {
        var current: [UUID: WakeStatusKind] = [:]
        for alarm in sent {
            if let status = alarm.wakeStatus { current[alarm.commandID] = status }
        }
        var changes: [Change] = []
        for report in reports {
            guard let alarm = sent.first(where: { row in
                report.commandID == row.commandID || report.commandID == row.latestCommandID
            }) else { continue }
            // A report for the previous revision must not bring back "still asleep" after a resend.
            if let latest = alarm.latestCommandID, report.commandID != latest { continue }
            let existing = current[alarm.commandID]
            if existing == .up { continue }
            if existing == report.status { continue }
            current[alarm.commandID] = report.status
            changes.append(Change(
                commandID: alarm.commandID,
                status: report.status,
                at: report.at,
                notice: WakeStatusNotice.text(name: name(report), status: report.status, at: report.at, calendar: calendar)
            ))
        }
        return changes
    }
}

enum FriendGroupMembership {
    static func names(memberIDs: [UUID], contacts: [SharingContact]) -> [String] {
        memberIDs.compactMap { id in
            contacts.first { $0.memberID == id }?.name
        }
    }

    /// Returns nil when the group does not exist. An id already stored is left as it is.
    static func inserted(_ memberID: UUID, into groups: [FriendGroup], groupID: UUID) -> [FriendGroup]? {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return nil }
        var copy = groups
        if !copy[index].memberIDs.contains(memberID) {
            copy[index].memberIDs.append(memberID)
        }
        return copy
    }

    struct Removal: Equatable {
        var groups: [FriendGroup]
        /// True when the group was deleted because no members remained.
        var deletedGroup: Bool
    }

    /// Drops the chosen people from one group. Returns nil when that group does not exist.
    /// An empty selection changes nothing. Other groups stay as they are.
    /// When nobody remains, the group is deleted: a group is created with members, and an empty one cannot be woken.
    /// This only edits group membership. Contacts and alarms are not part of the value.
    static func removed(_ memberIDs: Set<UUID>, from groups: [FriendGroup], groupID: UUID) -> Removal? {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return nil }
        if memberIDs.isEmpty {
            return Removal(groups: groups, deletedGroup: false)
        }
        var copy = groups
        copy[index].memberIDs.removeAll { memberIDs.contains($0) }
        if copy[index].memberIDs.isEmpty {
            copy.remove(at: index)
            return Removal(groups: copy, deletedGroup: true)
        }
        return Removal(groups: copy, deletedGroup: false)
    }
}

/// Who in a friend group can receive Wake now. Each person uses the same block as their contact tile.
enum FriendGroupWake {
    struct Target: Equatable {
        var memberID: UUID
        var name: String
        var grantID: UUID
    }

    struct Skip: Equatable {
        var name: String
        var block: ContactWakeBlock
        var detail: String
    }

    struct Plan: Equatable {
        var targets: [Target]
        var skipped: [Skip]
    }

    struct Notice: Equatable {
        var title: String
        var message: String
    }

    static func plan(
        memberIDs: [UUID],
        contacts: [SharingContact],
        grants: [ShareGrant],
        profileID: UUID,
        unreachableGrantIDs: Set<UUID>
    ) -> Plan {
        var targets: [Target] = []
        var skipped: [Skip] = []
        var seenMembers = Set<UUID>()
        var seenGrants = Set<UUID>()
        for memberID in memberIDs {
            guard seenMembers.insert(memberID).inserted else { continue }
            guard let contact = contacts.first(where: { $0.memberID == memberID }) else {
                let name = String(localized: "sharing.someone")
                skipped.append(Skip(
                    name: name,
                    block: .connecting,
                    detail: ContactActionPolicy.message(.connecting, name: name)
                ))
                continue
            }
            if let blocked = skip(
                contact: contact,
                grants: grants,
                profileID: profileID,
                unreachableGrantIDs: unreachableGrantIDs
            ) {
                skipped.append(blocked)
                continue
            }
            guard let grantID = ContactActionPolicy.route(for: contact, grants: grants)?.grantID else { continue }
            guard seenGrants.insert(grantID).inserted else { continue }
            targets.append(Target(memberID: memberID, name: contact.name, grantID: grantID))
        }
        return Plan(targets: targets, skipped: skipped)
    }

    /// Nil when this person can be woken. The detail matches the contact tile.
    static func skip(
        contact: SharingContact,
        grants: [ShareGrant],
        profileID: UUID,
        unreachableGrantIDs: Set<UUID>
    ) -> Skip? {
        let side = CollaborationPause.side(for: contact, profileID: profileID, grants: grants)
        guard let block = ContactActionPolicy.block(
            contact: contact,
            grants: grants,
            paused: side != .none,
            unreachableGrantIDs: unreachableGrantIDs
        ) else { return nil }
        let detail: String
        if block == .paused, let pauseText = CollaborationPause.footer(side: side, theirName: contact.name) {
            detail = pauseText
        } else {
            detail = ContactActionPolicy.message(block, name: contact.name)
        }
        return Skip(name: contact.name, block: block, detail: detail)
    }

    /// A send that failed after the person had looked reachable.
    static func failed(name: String) -> Skip {
        Skip(
            name: name,
            block: .unreachable,
            detail: ContactActionPolicy.message(.unreachable, name: name)
        )
    }

    /// One notice for the whole group. A single blocked person keeps that person's own message.
    static func notice(woken: Int, skipped: [Skip]) -> Notice {
        if woken <= 0 {
            let title = String(localized: "sharing.tile.blockedTitle")
            if skipped.count == 1, let only = skipped.first {
                return Notice(title: title, message: only.detail)
            }
            let names = skipped.map(\.name).filter { !$0.isEmpty }
            if names.isEmpty {
                return Notice(title: title, message: String(localized: "sharing.friendGroups.wakeNone"))
            }
            return Notice(
                title: title,
                message: String(format: String(localized: "sharing.friendGroups.wakeSkipped"), names.joined(separator: ", "))
            )
        }
        let title = String(localized: "sharing.wakeNow")
        if skipped.isEmpty {
            return Notice(title: title, message: String(localized: "sharing.wakeNow.soon"))
        }
        let extra: String
        if skipped.count == 1, let only = skipped.first {
            extra = only.detail
        } else {
            let names = skipped.map(\.name).filter { !$0.isEmpty }.joined(separator: ", ")
            extra = String(format: String(localized: "sharing.friendGroups.wakeSkipped"), names)
        }
        return Notice(
            title: title,
            message: String(format: String(localized: "sharing.friendGroups.wakePartial"), extra)
        )
    }
}

enum FriendGroupRoster {
    struct Row: Equatable, Identifiable {
        var id: UUID { commandID }
        var commandID: UUID
        var name: String
        var status: WakeStatusKind?
        var statusAt: Date?
    }

    struct Section: Equatable, Identifiable {
        var id: String
        var title: String?
        var rows: [Row]
    }

    /// Groups sent alarms that share a friend group. Ungrouped alarms stay as their own rows.
    static func sections(from sent: [SentAlarm]) -> [Section] {
        let sorted = sent.sorted { $0.sentAt > $1.sentAt }
        var sections: [Section] = []
        var seenGroups: [UUID] = []
        for alarm in sorted {
            guard let groupID = alarm.friendGroupID else {
                sections.append(Section(id: alarm.commandID.uuidString, title: nil, rows: [row(alarm)]))
                continue
            }
            if let index = sections.firstIndex(where: { $0.id == groupID.uuidString }) {
                sections[index].rows.append(row(alarm))
            } else if !seenGroups.contains(groupID) {
                seenGroups.append(groupID)
                sections.append(Section(
                    id: groupID.uuidString,
                    title: alarm.friendGroupName ?? "",
                    rows: [row(alarm)]
                ))
            }
        }
        return sections
    }

    private static func row(_ alarm: SentAlarm) -> Row {
        Row(commandID: alarm.commandID, name: alarm.recipientName, status: alarm.wakeStatus, statusAt: alarm.wakeStatusAt)
    }
}

struct SharingContact: Identifiable, Equatable {
    var id: String
    var name: String
    /// The other person, once CloudKit has a participant id.
    var memberID: UUID?
    /// Grant where I can set alarms on their phone.
    var wakeGrantID: UUID?
    /// Grant I own: their invite, or the share they accepted.
    var hostedGrantID: UUID?
    var isPending: Bool
}

enum ContactRoster {
    static func contacts(profileID: UUID, grants: [ShareGrant]) -> [SharingContact] {
        var order: [String] = []
        var byKey: [String: SharingContact] = [:]
        for grant in grants where grant.state != .revoked {
            let key: String
            let memberID: UUID?
            if grant.owner.id == profileID {
                if let grantee = grant.grantee?.id {
                    memberID = grantee
                    key = grantee.uuidString
                } else if let originalID = grant.reciprocalForGrantID,
                          let original = grants.first(where: { $0.id == originalID }) {
                    // The return share has no grantee until the inviter accepts it.
                    // It is the same person as the invite we already accepted.
                    memberID = original.owner.id
                    key = original.owner.id.uuidString
                } else {
                    memberID = nil
                    key = "invite-\(grant.id.uuidString)"
                }
            } else if grant.grantee?.id == profileID {
                memberID = grant.owner.id
                key = memberID?.uuidString ?? grant.id.uuidString
            } else {
                continue
            }
            let name = PersonName.listLabel(
                for: grant,
                profileID: profileID,
                grants: grants,
                generic: String(localized: "sharing.someone")
            )
            var contact = byKey[key] ?? SharingContact(
                id: key,
                name: name,
                memberID: memberID,
                wakeGrantID: nil,
                hostedGrantID: nil,
                isPending: false
            )
            if grant.owner.id == profileID {
                contact.hostedGrantID = grant.id
                if PersonName.nonempty(grant.inviteeName) != nil {
                    contact.name = name
                }
            } else {
                contact.wakeGrantID = grant.id
                if contact.hostedGrantID == nil {
                    contact.name = name
                }
            }
            contact.memberID = contact.memberID ?? memberID
            contact.isPending = contact.wakeGrantID == nil && grants.first { $0.id == contact.hostedGrantID }?.state == .pending
            if byKey[key] == nil { order.append(key) }
            byKey[key] = contact
        }
        return order.compactMap { byKey[$0] }
    }
}

struct CollaborationPauseMark: Codable, Equatable, Hashable {
    var by: UUID
    var paused: Bool
    var at: Date
}

enum CollaborationPauseLedger {
    /// Marks already stored, or the single older pause field when the list is absent.
    static func marks(on grant: ShareGrant) -> [CollaborationPauseMark] {
        if let stored = grant.collaborationPauses { return stored }
        guard let by = grant.collaborationPausedBy else { return [] }
        return [CollaborationPauseMark(by: by, paused: grant.collaborationPaused == true, at: grant.collaborationPausedAt ?? .distantPast)]
    }

    /// Changes only this person's mark. The other person's pause stays.
    static func applying(paused: Bool, at: Date, by actor: UUID, to marks: [CollaborationPauseMark]) -> [CollaborationPauseMark] {
        var next = marks.filter { $0.by != actor }
        next.append(CollaborationPauseMark(by: actor, paused: paused, at: at))
        return next.sorted { $0.at < $1.at }
    }

    /// The later mark for each person wins. One person's resume does not erase the other's pause.
    static func merging(_ left: [CollaborationPauseMark], _ right: [CollaborationPauseMark]) -> [CollaborationPauseMark] {
        var best: [UUID: CollaborationPauseMark] = [:]
        for mark in left + right {
            if let existing = best[mark.by], existing.at > mark.at { continue }
            best[mark.by] = mark
        }
        return best.values.sorted { $0.at < $1.at }
    }

    static func write(_ marks: [CollaborationPauseMark], to grant: inout ShareGrant) {
        grant.collaborationPauses = marks
        let active = marks.filter(\.paused)
        if let latest = (active.isEmpty ? marks : active).max(by: { $0.at < $1.at }) {
            grant.collaborationPaused = !active.isEmpty
            grant.collaborationPausedBy = latest.by
            grant.collaborationPausedAt = latest.at
        } else {
            grant.collaborationPaused = false
            grant.collaborationPausedBy = nil
            grant.collaborationPausedAt = nil
        }
    }

    static func recording(paused: Bool, at: Date, by actor: UUID, on grant: ShareGrant) -> ShareGrant {
        var copy = grant
        write(applying(paused: paused, at: at, by: actor, to: marks(on: grant)), to: &copy)
        return copy
    }
}

enum PauseSide: Equatable {
    case none
    case mine
    case theirs
    case both
}

enum CollaborationPause {
    static func side(profileID: UUID, otherID: UUID, grants: [ShareGrant]) -> PauseSide {
        var mine = false
        var theirs = false
        for grant in grants {
            guard grant.state != .revoked else { continue }
            let people = [grant.owner.id, grant.grantee?.id].compactMap { $0 }
            guard people.contains(profileID), people.contains(otherID) else { continue }
            for mark in CollaborationPauseLedger.marks(on: grant) where mark.paused {
                if mark.by == profileID { mine = true }
                else if mark.by == otherID { theirs = true }
            }
        }
        switch (mine, theirs) {
        case (true, true): return .both
        case (true, false): return .mine
        case (false, true): return .theirs
        case (false, false): return .none
        }
    }

    static func side(for contact: SharingContact, profileID: UUID, grants: [ShareGrant]) -> PauseSide {
        if let memberID = contact.memberID {
            return side(profileID: profileID, otherID: memberID, grants: grants)
        }
        guard let hosted = contact.hostedGrantID,
              let grant = grants.first(where: { $0.id == hosted }) else { return .none }
        let mine = CollaborationPauseLedger.marks(on: grant).contains { $0.paused && $0.by == profileID }
        let theirs = CollaborationPauseLedger.marks(on: grant).contains { $0.paused && $0.by != profileID }
        switch (mine, theirs) {
        case (true, true): return .both
        case (true, false): return .mine
        case (false, true): return .theirs
        case (false, false): return .none
        }
    }

    static func isPaused(profileID: UUID, otherID: UUID, grants: [ShareGrant]) -> Bool {
        side(profileID: profileID, otherID: otherID, grants: grants) != .none
    }

    static func isPaused(contact: SharingContact, profileID: UUID, grants: [ShareGrant]) -> Bool {
        side(for: contact, profileID: profileID, grants: grants) != .none
    }

    /// Pause and resume are available for your own pause. The other person's pause cannot be cleared here.
    static func canChange(_ side: PauseSide) -> Bool {
        side != .theirs
    }

    static func footer(side: PauseSide, theirName: String) -> String? {
        switch side {
        case .none:
            return nil
        case .mine:
            return String(localized: "sharing.pause.byMe")
        case .theirs:
            return String(format: String(localized: "sharing.pause.byThem"), theirName)
        case .both:
            return String(format: String(localized: "sharing.pause.byBoth"), theirName)
        }
    }

    /// A pause blocks a brand-new alarm. An edit or a cancel of an alarm already on the phone still applies.
    static func shouldApply(
        action: RemoteAction,
        alarmID: UUID?,
        paused: Bool,
        alreadyOnPhone: Set<UUID>
    ) -> Bool {
        if !paused { return true }
        switch action {
        case .cancel, .setEnabled:
            return true
        case .triggerNow:
            return false
        case .upsert:
            guard let alarmID else { return false }
            return alreadyOnPhone.contains(alarmID)
        case .offerSound:
            return true
        }
    }

    /// A friend's alarm stays in the list, but AlarmKit does not ring it while the contact is paused.
    static func suppressesRinging(_ alarm: Alarm, profileID: UUID, grants: [ShareGrant]) -> Bool {
        guard case let .remote(senderID, _, _) = alarm.origin else { return false }
        return isPaused(profileID: profileID, otherID: senderID, grants: grants)
    }

    static func alarmsForSync(_ alarms: [Alarm], profileID: UUID, grants: [ShareGrant]) -> [Alarm] {
        alarms.map { alarm in
            guard suppressesRinging(alarm, profileID: profileID, grants: grants) else { return alarm }
            var copy = alarm
            copy.isEnabled = false
            return copy
        }
    }
}

enum RemoteCommandGate {
    struct Decision: Equatable {
        var apply: [RemoteAlarmCommand]
        var seal: [UUID]
    }

    /// Commands already stored when the connection becomes active are history.
    /// They are marked processed and never turned into alarms.
    static func partition(
        commands: [RemoteAlarmCommand],
        applied: Set<UUID>,
        sealExisting: Bool
    ) -> Decision {
        let fresh = commands.filter { !applied.contains($0.id) }
        if sealExisting {
            return Decision(apply: [], seal: fresh.map(\.id))
        }
        return Decision(apply: fresh, seal: [])
    }
}

enum WakeNowSchedule {
    /// AlarmKit does not present a full-screen alarm for a time that is already past.
    /// CloudKit delivery is slower than a few seconds, so the receiver picks the fire time.
    static let leadTime: TimeInterval = 120

    static func fireDate(processedAt: Date) -> Date {
        processedAt.addingTimeInterval(leadTime)
    }

    static func applying(to alarm: Alarm, processedAt: Date) -> Alarm {
        var copy = alarm
        copy.schedule = .oneShot(fireAt: fireDate(processedAt: processedAt))
        copy.isEnabled = true
        return copy
    }
}

enum SharedAlarmTone {
    struct Payload: Equatable {
        var soundID: String
        var recordName: String?
        var warn: Bool
    }

    /// An imported ringtone. Voice clips and bundled catalog sounds are not included.
    static func isImported(_ soundID: String, customSounds: [CustomSound]) -> Bool {
        guard let id = DefaultAlarmSound.libraryID(soundID, availableCustomIDs: Set(customSounds.map(\.id))) else {
            return false
        }
        return !id.hasPrefix("voice-")
    }

    /// The file AlarmKit plays. An imported tone is stored as `{id}.caf`.
    static func ringingFilename(soundID: String, customSounds: [CustomSound]) -> String? {
        let ids = Set(customSounds.map(\.id))
        let match = DefaultAlarmSound.libraryID(soundID, availableCustomIDs: ids) ?? soundID
        guard let custom = customSounds.first(where: { $0.id == match }) else { return nil }
        return VoiceFiles.ringingFilename(stored: custom.filename)
    }

    /// A failed upload keeps the alarm and uses the built-in sound.
    static func payload(soundID: String, uploaded: Bool) -> Payload {
        if uploaded {
            return Payload(soundID: soundID, recordName: soundID, warn: false)
        }
        return Payload(soundID: SoundCatalog.defaultID, recordName: nil, warn: true)
    }

    static func received(soundID: String, displayName: String, filename: String) -> CustomSound {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return CustomSound(id: soundID, displayName: name.isEmpty ? soundID : name, filename: filename)
    }
}

enum OutgoingVoice {
    struct Payload: Equatable {
        var soundID: String
        var voiceRecordName: String?
        var warn: Bool
    }

    /// A failed voice upload must not cancel the alarm. The command goes out with the default sound.
    static func payload(soundID: String, voiceName: String?, uploaded: Bool) -> Payload {
        if let voiceName, uploaded {
            return Payload(soundID: voiceName, voiceRecordName: voiceName, warn: false)
        }
        let sound = soundID.hasPrefix("voice-") ? SoundCatalog.defaultID : soundID
        return Payload(soundID: sound, voiceRecordName: nil, warn: voiceName != nil)
    }
}

enum RemoteAction: String, Codable, Equatable {
    case upsert
    case cancel
    case setEnabled
    case triggerNow
    /// A ringtone for the other person to download. It is not an alarm.
    case offerSound
}

struct SharedRingtoneOffer: Codable, Equatable, Identifiable {
    var id: UUID
    var grantID: UUID
    var senderName: String
    var soundID: String
    var displayName: String
    /// CloudKit `WMVoice` record for the audio. Nil for a built-in sound, which both phones already have.
    var recordName: String?
}

enum SharedRingtone {
    static func isShareable(_ soundID: String, customSounds: [CustomSound]) -> Bool {
        if SoundLibraryEdit.isVoiceRecording(soundID) || SoundCatalog.isBundled(soundID) { return false }
        return customSounds.contains { $0.id == soundID }
    }

    /// Imported ringtones this phone can offer. Built-in tones are already on every phone.
    static func soundsToSend(_ customSounds: [CustomSound]) -> [CustomSound] {
        customSounds.filter { isShareable($0.id, customSounds: customSounds) }
    }

    static func uploadRecordName(soundID: String, customSounds: [CustomSound]) -> String? {
        guard SharedAlarmTone.isImported(soundID, customSounds: customSounds) else { return nil }
        return soundID
    }

    static func displayName(
        soundID: String,
        customSounds: [CustomSound],
        bundledName: (String) -> String
    ) -> String {
        if let custom = customSounds.first(where: { $0.id == soundID }) {
            let trimmed = custom.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let bundled = SoundCatalog.bundled.first(where: { $0.id == soundID }) {
            let name = bundledName(bundled.localizationKey).trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, name != bundled.localizationKey { return name }
        }
        return soundID
    }

    static func makeCommand(
        id: UUID = UUID(),
        grantID: UUID,
        senderID: UUID,
        recipientID: UUID,
        senderName: String,
        soundID: String,
        displayName: String,
        recordName: String?,
        now: Date
    ) -> RemoteAlarmCommand {
        let label = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let alarm = Alarm(
            id: id,
            schedule: .wallClock(hour: 0, minute: 0, repeatDays: []),
            label: label.isEmpty ? soundID : label,
            soundID: soundID,
            snoozeEnabled: false,
            snoozeMinutes: 9,
            isEnabled: false,
            groupID: nil,
            songLink: nil,
            origin: .local,
            resumeWhenGroupEnables: nil
        )
        var command = RemoteAlarmCommand(
            id: id,
            grantID: grantID,
            senderID: senderID,
            recipientID: recipientID,
            action: .offerSound,
            createdAt: now,
            alarm: alarm,
            alarmID: nil,
            enabled: nil
        )
        command.soundRecordName = recordName
        command.senderName = senderName
        return command
    }

    static func offer(from command: RemoteAlarmCommand, senderName: String) -> SharedRingtoneOffer? {
        guard command.action == .offerSound, let alarm = command.alarm else { return nil }
        guard !SoundLibraryEdit.isVoiceRecording(alarm.soundID) else { return nil }
        let label = alarm.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let who = senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        return SharedRingtoneOffer(
            id: command.id,
            grantID: command.grantID,
            senderName: who,
            soundID: alarm.soundID,
            displayName: label.isEmpty ? alarm.soundID : label,
            recordName: command.soundRecordName
        )
    }

    static func incoming(
        commands: [RemoteAlarmCommand],
        profileID: UUID,
        grant: ShareGrant,
        existingIDs: Set<UUID>,
        applied: Set<UUID>
    ) -> [SharedRingtoneOffer] {
        commands.compactMap { command in
            guard command.action == .offerSound else { return nil }
            guard IncomingCommandPolicy.shouldApply(command: command, profileID: profileID) else { return nil }
            guard !existingIDs.contains(command.id), !applied.contains(command.id) else { return nil }
            return offer(from: command, senderName: PersonName.senderName(command: command, grant: grant))
        }
    }

    static func notice(sender: String, soundName: String) -> String {
        let who = sender.isEmpty ? String(localized: "sharing.someone") : sender
        return String(format: String(localized: "sharing.ringtone.arrived"), who, soundName)
    }

    /// A built-in sound is already in the catalog, so accepting it adds nothing.
    /// An imported file is added once, under the sender's sound id.
    static func afterAccept(sounds: [CustomSound], installed: CustomSound?) -> [CustomSound] {
        guard let installed else { return sounds }
        if sounds.contains(where: { $0.id == installed.id }) { return sounds }
        return sounds + [installed]
    }
}

struct RemoteAlarmCommand: Codable, Equatable, Identifiable {
    var id: UUID
    var grantID: UUID
    var senderID: UUID
    var recipientID: UUID
    var action: RemoteAction
    var createdAt: Date
    var alarm: Alarm?
    var alarmID: UUID?
    var enabled: Bool?
    /// Record name of the WMVoice asset in the same zone, when this alarm has a voice message.
    var voiceRecordName: String? = nil
    /// Record name of the WMVoice `Audio` asset for an imported ringtone. The alarm's `soundID` stays the original id.
    var soundRecordName: String? = nil
    /// Record name of the WMVoice record whose `Video` asset is this alarm's video message.
    var videoRecordName: String? = nil
    /// Display name of the person who wrote this command. The receiver must not substitute their own name.
    var senderName: String? = nil
    /// CloudKit user record name of the sender, when the phone knew it at send time.
    var senderUserRecordName: String? = nil
}

enum SentDelivery: Equatable {
    case waiting
    case delivered

    static func status(latest: UUID?, acknowledged: UUID?) -> SentDelivery? {
        guard let latest else { return nil }
        return latest == acknowledged ? .delivered : .waiting
    }
}

enum PendingDelivery {
    static func enqueue(_ command: RemoteAlarmCommand, into outbox: [RemoteAlarmCommand]) -> [RemoteAlarmCommand] {
        outbox.contains(where: { $0.id == command.id }) ? outbox : outbox + [command]
    }

    static func removing(_ id: UUID, from outbox: [RemoteAlarmCommand]) -> [RemoteAlarmCommand] {
        outbox.filter { $0.id != id }
    }
}

enum CommandJournal {
    /// Union by command id. A stale save must not drop a command the other side already stored.
    static func merging(_ base: [RemoteAlarmCommand], with incoming: [RemoteAlarmCommand]) -> [RemoteAlarmCommand] {
        var order: [UUID] = []
        var byID: [UUID: RemoteAlarmCommand] = [:]
        func take(_ command: RemoteAlarmCommand) {
            if let current = byID[command.id] {
                if command.createdAt >= current.createdAt {
                    byID[command.id] = command
                }
                return
            }
            order.append(command.id)
            byID[command.id] = command
        }
        for command in base { take(command) }
        for command in incoming { take(command) }
        return order.compactMap { byID[$0] }
    }
}

enum GrantWriteMerge {
    /// Two phones can save the same grant at once. Delivery acks, wake reports, and pauses from either side stay.
    static func merging(client: ShareGrant, server: ShareGrant) -> ShareGrant {
        var merged = client
        if server.state == .active, client.state != .active {
            merged.state = server.state
            merged.grantee = server.grantee ?? client.grantee
        }
        let ids = Set(client.deliveredCommandIDs ?? []).union(server.deliveredCommandIDs ?? [])
        merged.deliveredCommandIDs = ids.isEmpty ? nil : Array(ids)
        merged.wakeReports = mergingReports(client.wakeReports ?? [], server.wakeReports ?? [])
        CollaborationPauseLedger.write(
            CollaborationPauseLedger.merging(
                CollaborationPauseLedger.marks(on: client),
                CollaborationPauseLedger.marks(on: server)
            ),
            to: &merged
        )
        return merged
    }

    static func mergingReports(_ left: [WakeReport], _ right: [WakeReport]) -> [WakeReport]? {
        var best: [UUID: WakeReport] = [:]
        for report in left + right {
            guard let existing = best[report.commandID] else {
                best[report.commandID] = report
                continue
            }
            if existing.status == .up, report.status != .up { continue }
            if report.status == existing.status, report.at < existing.at { continue }
            best[report.commandID] = report
        }
        let values = best.values.sorted { $0.at < $1.at }
        return values.isEmpty ? nil : values
    }
}

enum SentRevision {
    /// A resend is a new command. The previous wake line does not belong to it.
    /// A switch updates the enabled flag and leaves an unsent edit on this phone.
    static func applying(_ command: RemoteAlarmCommand, alarm: Alarm, to item: SentAlarm) -> SentAlarm {
        var row: SentAlarm
        if command.action == .setEnabled {
            row = SentAlarmToggle.adopting(alarm, on: item)
        } else {
            row = SentAlarmEdit.replacing(item, with: alarm)
            row.deliveredAlarm = nil
        }
        row.latestCommandID = command.id
        row.acknowledgedCommandID = nil
        row.wakeStatus = nil
        row.wakeStatusAt = nil
        return row
    }
}

enum WakeTrackingReset {
    /// A newer command for the same alarm must be allowed to ring and report again.
    static func removingSuperseded(alarmID: UUID, commandID: UUID, from tracking: [WakeTracking]) -> [WakeTracking] {
        tracking.filter { !($0.alarmID == alarmID && $0.commandID != commandID) }
    }
}

enum SilentPushSubscription {
    static let privateID = "wakemeup-private-db"
    static let sharedID = "wakemeup-shared-db"
    static let sendsContentAvailable = true
}

enum SentAlarmToggle {
    /// A switch on a sent alarm. Off leaves it in the other person's list, switched off. On schedules it again.
    static func command(
        sent: SentAlarm,
        enabled: Bool,
        senderID: UUID,
        senderName: String?,
        grantID: UUID,
        now: Date,
        calendar: Calendar
    ) -> RemoteAlarmCommand {
        var alarm = sent.deliveredAlarm ?? sent.alarm
        alarm.isEnabled = enabled
        if enabled {
            alarm = OneTimeAlarmExpiry.armed(alarm, now: now, calendar: calendar)
        }
        var command = RemoteAlarmCommand(
            id: UUID(),
            grantID: grantID,
            senderID: senderID,
            recipientID: sent.recipientID,
            action: .setEnabled,
            createdAt: now,
            alarm: alarm,
            alarmID: alarm.id,
            enabled: enabled
        )
        command.senderName = senderName
        return command
    }

    /// Applies a switch locally. The friend's copy of an unsent edit stays unchanged.
    static func adopting(_ alarm: Alarm, on item: SentAlarm) -> SentAlarm {
        guard SentAlarmEdit.hasUnsentEdit(item) else {
            return SentAlarmEdit.replacing(item, with: alarm)
        }
        var row = item
        row.alarm.isEnabled = alarm.isEnabled
        var delivered = alarm
        delivered.id = item.alarm.id
        delivered.origin = item.deliveredAlarm?.origin ?? item.alarm.origin
        row.deliveredAlarm = delivered
        return row
    }
}

enum SentAlarmEdit {
    /// A group send is several rows. Editing one of them changes every row in that group.
    static func targets(in sent: [SentAlarm], commandID: UUID) -> [SentAlarm] {
        guard let item = sent.first(where: { $0.commandID == commandID }) else { return [] }
        guard let groupID = item.friendGroupID else { return [item] }
        return sent.filter { $0.friendGroupID == groupID }
    }

    static func replacing(_ item: SentAlarm, with updated: Alarm) -> SentAlarm {
        var copy = item
        var alarm = updated
        alarm.id = item.alarm.id
        alarm.origin = item.alarm.origin
        copy.alarm = alarm
        return copy
    }

    /// Saves an edit on this phone. The friend keeps `deliveredAlarm` until send again.
    static func holding(_ item: SentAlarm, edited: Alarm) -> SentAlarm {
        let revised = replacing(item, with: edited)
        let baseline = item.deliveredAlarm ?? item.alarm
        if revised.alarm == baseline {
            var synced = revised
            synced.deliveredAlarm = nil
            return synced
        }
        var held = revised
        if held.deliveredAlarm == nil {
            held.deliveredAlarm = item.alarm
        }
        return held
    }

    static func hasUnsentEdit(_ item: SentAlarm) -> Bool {
        guard let delivered = item.deliveredAlarm else { return false }
        return delivered != item.alarm
    }
}

enum RemoteAlarmNotice {
    /// Visible text after a remote alarm is stored, for example "Ola ustawił Ci budzik na 6:30".
    static func text(sender: String, schedule: AlarmSchedule) -> String {
        let parts = ClockFormat.parts(
            hour: schedule.hour,
            minute: schedule.minute,
            locale: .current,
            timeZone: .current
        )
        let time = parts.period.isEmpty ? parts.time : "\(parts.time) \(parts.period)"
        let name = sender.isEmpty ? String(localized: "sharing.someone") : sender
        return String(format: String(localized: "sharing.push.scheduled"), name, time)
    }
}

enum ApplyError: Error, Equatable {
    case notAuthorized
    case missingAlarm
    case notOwnedBySender
    case invalidPayload
}

enum RemoteCommandApplier {
    static func apply(
        command: RemoteAlarmCommand,
        grant: ShareGrant,
        library: inout AlarmLibrary
    ) throws {
        guard grant.delivers(command) else {
            throw ApplyError.notAuthorized
        }
        let senderName = PersonName.senderName(command: command, grant: grant)
        switch command.action {
        case .upsert, .triggerNow:
            guard var alarm = command.alarm else { throw ApplyError.invalidPayload }
            if let existing = library.alarm(alarm.id), !existing.origin.isOwned(by: command.senderID) {
                throw ApplyError.notOwnedBySender
            }
            alarm.origin = .remote(
                senderID: command.senderID,
                senderName: senderName,
                commandID: command.id
            )
            if command.action == .triggerNow {
                alarm.isEnabled = true
            }
            library.upsert(alarm)
        case .cancel:
            guard let alarmID = command.alarmID else { throw ApplyError.invalidPayload }
            guard let existing = library.alarm(alarmID) else { return }
            guard existing.origin.isOwned(by: command.senderID) else { throw ApplyError.notOwnedBySender }
            library.delete(id: alarmID)
        case .setEnabled:
            guard let alarmID = command.alarmID ?? command.alarm?.id, let enabled = command.enabled else {
                throw ApplyError.invalidPayload
            }
            if library.alarm(alarmID) == nil {
                guard enabled, var alarm = command.alarm else { return }
                alarm.id = alarmID
                alarm.isEnabled = true
                alarm.origin = .remote(
                    senderID: command.senderID,
                    senderName: senderName,
                    commandID: command.id
                )
                library.upsert(OneTimeAlarmExpiry.armed(alarm, now: .now, calendar: .current))
                return
            }
            guard let existing = library.alarm(alarmID) else { return }
            guard existing.origin.isOwned(by: command.senderID) else { throw ApplyError.notOwnedBySender }
            library.setEnabled(enabled, alarmID: alarmID)
            if enabled, let current = library.alarm(alarmID) {
                library.upsert(OneTimeAlarmExpiry.armed(current, now: .now, calendar: .current))
            }
        case .offerSound:
            return
        }
    }
}

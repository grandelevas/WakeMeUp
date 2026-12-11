import SwiftUI

struct SharingView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSearchRouter.self) private var router
    @State private var remoteTime = Date()
    @State private var inviting = false
    @State private var inviteeDraft = ""
    @State private var editingOwnName = false
    @State private var ownNameDraft = ""
    @State private var renamingGrantID: UUID?
    @State private var renameDraft = ""
    @State private var voiceGrantID: UUID?
    @State private var addingFriendGroup = false
    @State private var expandedContactID: String?
    @State private var contactPendingDelete: SharingContact?
    @State private var groupingMemberID: UUID?
    @State private var removingFromGroupID: UUID?
    @State private var groupPendingDelete: UUID?
    @State private var sendingRingtone = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            Form {
                if !model.suppressPermissionBanner {
                    Section {
                        Text(model.usesCloudKit ? "sharing.cloudBanner" : "sharing.previewBanner")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                ownNameSection
                    .id(SharingSearchAction.ownName.scrollID)
                if model.showsSimulatedPreview && !model.suppressPermissionBanner {
                    previewSection
                        .id("sharing-preview")
                } else if !model.showsSimulatedPreview {
                    cloudSection
                        .id(SharingSearchAction.invite.scrollID)
                }
                if !model.showsSimulatedPreview {
                    friendGroupSection
                        .id(SharingSearchAction.friendGroups.scrollID)
                }
                if !model.soundOffers.isEmpty {
                    ringtoneOfferSection
                        .id(SharingSearchAction.incomingRingtones.scrollID)
                }
                if !model.showsSimulatedPreview {
                    sendRingtoneSection
                        .id(SharingSearchAction.sendRingtone.scrollID)
                }
                contactSection
                    .id(SharingSearchAction.contacts.scrollID)
            }
            .refreshable {
                await model.refreshRemote()
            }
            .navigationTitle("sharing.title")
            .onAppear {
                if model.suppressPermissionBanner, expandedContactID == nil {
                    expandedContactID = contacts.first?.id
                }
                guard model.selectedTab == .sharing else { return }
                Task { await model.refreshRemote() }
            }
            .onChange(of: model.selectedTab) { _, tab in
                guard tab == .sharing else { return }
                Task { await model.refreshRemote() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    OpenSettingsLink()
                }
            }
            .appSearch(tab: .sharing)
            .onChange(of: router.sharingAction) { _, _ in consumeSharingSearch(proxy) }
            .onChange(of: model.selectedTab) { _, tab in
                guard tab == .sharing else { return }
                consumeSharingSearch(proxy)
            }
            .sheet(isPresented: $inviting) { inviteSheet }
            .sheet(isPresented: $addingFriendGroup) { friendGroupSheet }
            .sheet(isPresented: groupMemberPresented) { addToGroupSheet }
            .sheet(isPresented: removeMembersPresented) { removeMembersSheet }
            .confirmationDialog(
                "sharing.friendGroups.delete",
                isPresented: groupDeletePresented,
                titleVisibility: .visible
            ) {
                Button("sharing.friendGroups.delete", role: .destructive) {
                    if let groupPendingDelete {
                        model.deleteFriendGroup(id: groupPendingDelete)
                    }
                    groupPendingDelete = nil
                }
                Button("sharing.cancel", role: .cancel) { groupPendingDelete = nil }
            } message: {
                Text("sharing.friendGroups.delete.message")
            }
            .confirmationDialog(
                "sharing.delete.title",
                isPresented: deletePresented,
                titleVisibility: .visible
            ) {
                Button("sharing.delete.confirm", role: .destructive) {
                    guard let contact = contactPendingDelete else { return }
                    if let id = contact.hostedGrantID {
                        Task { await model.revoke(grantID: id) }
                    }
                    if let id = contact.wakeGrantID {
                        Task { await model.revoke(grantID: id) }
                    }
                    contactPendingDelete = nil
                }
                Button("sharing.cancel", role: .cancel) { contactPendingDelete = nil }
            } message: {
                Text("sharing.delete.message")
            }
            .sheet(isPresented: $editingOwnName, onDismiss: {
                Task { await model.commitOwnName() }
            }) { ownNameSheet }
            .sheet(isPresented: renamePresented) { renameSheet }
            .sheet(isPresented: $sendingRingtone) {
                SendRingtoneSheet(
                    people: ringtonePeople,
                    groups: ringtoneGroups,
                    custom: SharedRingtone.soundsToSend(model.customSounds)
                ) { soundID, grantIDs in
                    sendingRingtone = false
                    Task { await model.sendRingtone(soundID: soundID, to: grantIDs) }
                }
            }
            .sheet(isPresented: voicePresented) {
                if let voiceGrantID {
                    VoiceMessageSheet { url in
                        let id = voiceGrantID
                        self.voiceGrantID = nil
                        Task { await model.sendToPhone(grantID: id, immediately: false, voiceFile: url) }
                    } onCancel: {
                        self.voiceGrantID = nil
                    }
                }
            }
            }
        }
        .accessibilityIdentifier("sharing-screen")
    }

    private func consumeSharingSearch(_ proxy: ScrollViewProxy) {
        guard model.selectedTab == .sharing, let action = router.sharingAction else { return }
        router.sharingAction = nil
        switch action {
        case .ownName:
            ownNameDraft = model.ownName
            editingOwnName = true
        case .invite:
            if model.showsSimulatedPreview {
                scrollSharing(proxy, "sharing-preview")
            } else {
                inviteeDraft = ""
                inviting = true
            }
        case .sendRingtone:
            if model.showsSimulatedPreview {
                scrollSharing(proxy, SharingSearchAction.contacts.scrollID)
            } else {
                sendingRingtone = true
            }
        case .addFriendGroup:
            if model.showsSimulatedPreview {
                scrollSharing(proxy, "sharing-preview")
            } else if GroupButtonPolicy.canAddGroup(contactCount: contacts.count) {
                addingFriendGroup = true
            } else {
                scrollSharing(proxy, action.scrollID)
            }
        case .incomingRingtones:
            if model.soundOffers.isEmpty {
                scrollSharing(proxy, SharingSearchAction.contacts.scrollID)
            } else {
                scrollSharing(proxy, action.scrollID)
            }
        case .contacts:
            scrollSharing(proxy, action.scrollID)
        case .friendGroups:
            if model.showsSimulatedPreview {
                scrollSharing(proxy, "sharing-preview")
            } else {
                scrollSharing(proxy, action.scrollID)
            }
        }
    }

    private func scrollSharing(_ proxy: ScrollViewProxy, _ id: String) {
        DispatchQueue.main.async {
            proxy.scrollTo(id, anchor: .top)
        }
    }

    private var sendRingtoneSection: some View {
        Section {
            Button {
                sendingRingtone = true
            } label: {
                Label("sharing.sendRingtone", systemImage: "music.note")
            }
            .accessibilityIdentifier("sharing-send-ringtone")
        }
    }

    private var ringtonePeople: [RingtoneSendRoster.Person] {
        RingtoneSendRoster.people(
            contacts: contacts,
            grants: model.grants,
            profileID: model.profile.id,
            unreachableGrantIDs: model.unreachableGrantIDs
        )
    }

    private var ringtoneGroups: [RingtoneSendRoster.Group] {
        RingtoneSendRoster.groups(
            groups: model.snapshot.friendGroups,
            contacts: contacts,
            grants: model.grants,
            profileID: model.profile.id,
            unreachableGrantIDs: model.unreachableGrantIDs
        )
    }

    private var ringtoneOfferSection: some View {
        Section("sharing.ringtone.incoming") {
            ForEach(model.soundOffers) { offer in
                VStack(alignment: .leading, spacing: 6) {
                    Text(offer.displayName)
                    Text(String(format: String(localized: "sharing.ringtone.from"), offer.senderName.isEmpty ? String(localized: "sharing.someone") : offer.senderName))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("sharing.ringtone.download") {
                            Task { await model.acceptRingtone(offer.id) }
                        }
                        .accessibilityIdentifier("ringtone-download")
                        Button("sharing.ringtone.decline") {
                            model.declineRingtone(offer.id)
                        }
                    }
                }
            }
        }
    }

    private var voicePresented: Binding<Bool> {
        Binding(get: { voiceGrantID != nil }, set: { if !$0 { voiceGrantID = nil } })
    }

    private var renamePresented: Binding<Bool> {
        Binding(
            get: { renamingGrantID != nil },
            set: { if !$0 { renamingGrantID = nil } }
        )
    }

    private var ownNameSection: some View {
        Section("sharing.yourName") {
            if model.ownName.isEmpty {
                Button("sharing.addOwnName") {
                    ownNameDraft = ""
                    editingOwnName = true
                }
                .accessibilityIdentifier("sharing-own-name")
            } else {
                HStack {
                    Text(model.ownName)
                        .accessibilityIdentifier("sharing-own-name")
                    Spacer()
                    Button("sharing.edit") {
                        ownNameDraft = model.ownName
                        editingOwnName = true
                    }
                }
            }
            Text("sharing.ownName.help")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if model.needsOwnName {
                Text("sharing.needOwnName")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private var ownNameSheet: some View {
        NavigationStack {
            Form {
                TextField("sharing.yourName", text: $ownNameDraft)
                    .textInputAutocapitalization(.words)
                    .onChange(of: ownNameDraft) { _, newValue in
                        model.rename(newValue)
                    }
            }
            .navigationTitle("sharing.yourName")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("sharing.done") { editingOwnName = false }
                }
            }
        }
    }

    private var inviteSheet: some View {
        NavigationStack {
            Form {
                TextField("sharing.inviteeName", text: $inviteeDraft)
                    .textInputAutocapitalization(.words)
            }
            .navigationTitle("sharing.whoTitle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("sharing.cancel") { inviting = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("sharing.continue") {
                        let typed = inviteeDraft
                        Task {
                            if await model.createCloudInvite(inviteeName: typed) {
                                inviteeDraft = ""
                                inviting = false
                            } else if model.needsOwnName {
                                inviting = false
                            }
                        }
                    }
                    .disabled(PersonName.nonempty(inviteeDraft) == nil)
                }
            }
        }
    }

    private var renameSheet: some View {
        NavigationStack {
            Form {
                TextField("sharing.inviteeName", text: $renameDraft)
                    .textInputAutocapitalization(.words)
            }
            .navigationTitle("sharing.rename")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("sharing.cancel") { renamingGrantID = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("sharing.done") {
                        guard let grantID = renamingGrantID else { return }
                        let typed = renameDraft
                        renamingGrantID = nil
                        Task { await model.renamePerson(grantID: grantID, to: typed) }
                    }
                    .disabled(PersonName.nonempty(renameDraft) == nil)
                }
            }
        }
    }

    private var friendGroupSection: some View {
        Section("sharing.friendGroups") {
            if model.snapshot.friendGroups.isEmpty {
                Text("sharing.friendGroups.empty").foregroundStyle(.secondary)
            }
            ForEach(model.snapshot.friendGroups) { group in
                let wakePlan = FriendGroupWake.plan(
                    memberIDs: group.memberIDs,
                    contacts: contacts,
                    grants: model.grants,
                    profileID: model.profile.id,
                    unreachableGrantIDs: model.unreachableGrantIDs
                )
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.name).font(.body)
                    Text(memberNames(group))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ContactActionRow {
                        ContactActionTile(
                            title: "sharing.wakeNow",
                            systemImage: "sun.max.fill",
                            unavailable: wakePlan.targets.isEmpty
                        ) {
                            Task { await model.wakeFriendGroup(id: group.id) }
                        }
                        .accessibilityIdentifier("group-wake-now-\(group.id.uuidString)")
                        ContactActionTile(
                            title: "sharing.setAlarm",
                            systemImage: "alarm.fill",
                            unavailable: false
                        ) {
                            model.editAlarm(forFriendGroup: group.id)
                        }
                        ContactActionTile(
                            title: "sharing.friendGroups.remove",
                            systemImage: "person.badge.minus",
                            unavailable: group.memberIDs.isEmpty
                        ) {
                            guard !group.memberIDs.isEmpty else { return }
                            removingFromGroupID = group.id
                        }
                        .accessibilityIdentifier("group-remove-members-\(group.id.uuidString)")
                    }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        groupPendingDelete = group.id
                    } label: {
                        Label("sharing.friendGroups.delete", systemImage: "trash")
                    }
                }
            }
            Button("sharing.friendGroups.add") { addingFriendGroup = true }
                .buttonStyle(.borderless)
                .disabled(!GroupButtonPolicy.canAddGroup(contactCount: contacts.count))
        }
    }

    private func memberNames(_ group: FriendGroup) -> String {
        if group.memberIDs.isEmpty {
            return String(localized: "sharing.friendGroups.noMembers")
        }
        return FriendGroupMembership.names(memberIDs: group.memberIDs, contacts: contacts).joined(separator: ", ")
    }

    private var groupDeletePresented: Binding<Bool> {
        Binding(get: { groupPendingDelete != nil }, set: { if !$0 { groupPendingDelete = nil } })
    }

    private var removeMembersPresented: Binding<Bool> {
        Binding(get: { removingFromGroupID != nil }, set: { if !$0 { removingFromGroupID = nil } })
    }

    private var removeMembersSheet: some View {
        let group = model.snapshot.friendGroups.first { $0.id == removingFromGroupID }
        var seen = Set<UUID>()
        let members = (group?.memberIDs ?? []).compactMap { id -> RemoveGroupMember? in
            guard seen.insert(id).inserted else { return nil }
            let name = contacts.first { $0.memberID == id }?.name ?? String(localized: "sharing.someone")
            return RemoveGroupMember(id: id, name: name)
        }
        return RemoveGroupMembersSheet(members: members) { ids in
            if let removingFromGroupID {
                model.removeMembers(ids, fromGroup: removingFromGroupID)
            }
            removingFromGroupID = nil
        } onCancel: {
            removingFromGroupID = nil
        }
    }

    private var friendGroupSheet: some View {
        FriendGroupEditor(people: contacts.filter { $0.memberID != nil }) { name, ids in
            model.createFriendGroup(name: name, memberIDs: ids)
            addingFriendGroup = false
        } onCancel: {
            addingFriendGroup = false
        }
    }

    private var outgoing: [ShareGrant] {
        ShareRoster.phonesICanSet(profileID: model.profile.id, grants: model.grants)
    }

    private var previewSection: some View {
        Section("sharing.simulatedFriend") {
            if let friend = model.simulatedFriend {
                Text(String(format: String(localized: "sharing.actAs"), friend.displayName))
                    .font(.headline)
                Text("sharing.actAs.help")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                TextField("sharing.label", text: Binding(
                    get: { model.remoteLabel },
                    set: { model.remoteLabel = $0 }
                ))
                DatePicker("alarm.label", selection: $remoteTime, displayedComponents: .hourAndMinute)
                    .onChange(of: remoteTime) { _, newValue in
                        let calendar = Calendar.current
                        model.remoteHour = calendar.component(.hour, from: newValue)
                        model.remoteMinute = calendar.component(.minute, from: newValue)
                    }
                Button("sharing.schedule") { model.ringFromSimulatedFriend(immediately: false) }
                Button("sharing.ringNow") { model.ringFromSimulatedFriend(immediately: true) }
            } else {
                TextField("sharing.friendName", text: Binding(
                    get: { model.friendDraftName },
                    set: { model.friendDraftName = $0 }
                ))
                Button("sharing.addFriend") { model.addSimulatedFriend() }
            }
        }
    }

    private var cloudSection: some View {
        Section("sharing.invite") {
            Text("sharing.cloudSteps")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("sharing.invite") {
                inviteeDraft = ""
                inviting = true
            }
            if let status = model.shareStatus {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(status)
                        .font(.subheadline)
                }
                .accessibilityIdentifier("sharing-status")
            }
        }
    }

    private var contacts: [SharingContact] {
        ContactRoster.contacts(profileID: model.profile.id, grants: model.grants)
    }

    private var deletePresented: Binding<Bool> {
        Binding(get: { contactPendingDelete != nil }, set: { if !$0 { contactPendingDelete = nil } })
    }

    private var groupMemberPresented: Binding<Bool> {
        Binding(get: { groupingMemberID != nil }, set: { if !$0 { groupingMemberID = nil } })
    }

    private var contactSection: some View {
        Section("sharing.contacts") {
            if contacts.isEmpty {
                Text("sharing.empty.hint")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !model.showsSimulatedPreview {
                    Button("sharing.empty.action") {
                        inviteeDraft = ""
                        inviting = true
                    }
                    .accessibilityIdentifier("empty-invite")
                }
            }
            ForEach(contacts) { contact in
                let pauseSide = CollaborationPause.side(for: contact, profileID: model.profile.id, grants: model.grants)
                let paused = pauseSide != .none
                let pauseText = CollaborationPause.footer(side: pauseSide, theirName: contact.name)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        Button {
                            expandedContactID = expandedContactID == contact.id ? nil : contact.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(contact.name)
                                    if let pauseText {
                                        Text(pauseText)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else if contact.isPending {
                                        Text("sharing.pending")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: expandedContactID == contact.id ? "chevron.up" : "chevron.down")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.borderless)
                        ContactPauseTile(
                            showsResume: pauseSide == .mine || pauseSide == .both,
                            enabled: CollaborationPause.canChange(pauseSide)
                        ) {
                            let resume = pauseSide == .mine || pauseSide == .both
                            Task { await model.setCollaborationPaused(!resume, for: contact) }
                        }
                    }
                    if expandedContactID == contact.id {
                        let block = ContactActionPolicy.block(
                            contact: contact,
                            grants: model.grants,
                            paused: paused,
                            unreachableGrantIDs: model.unreachableGrantIDs
                        )
                        ContactActionRow {
                            ContactActionTile(
                                title: "sharing.wakeNow",
                                systemImage: "sun.max.fill",
                                unavailable: block != nil
                            ) {
                                if let block {
                                    presentBlock(block, contact: contact, pauseText: pauseText)
                                    return
                                }
                                guard let id = ContactActionPolicy.route(for: contact, grants: model.grants)?.grantID else { return }
                                Task { await model.sendToPhone(grantID: id, immediately: true) }
                            }
                            ContactActionTile(
                                title: "sharing.setAlarm",
                                systemImage: "alarm.fill",
                                unavailable: block != nil
                            ) {
                                if let block {
                                    presentBlock(block, contact: contact, pauseText: pauseText)
                                    return
                                }
                                guard let id = ContactActionPolicy.route(for: contact, grants: model.grants)?.grantID else { return }
                                model.editAlarm(forContactGrant: id)
                            }
                            ContactActionTile(
                                title: "sharing.addToGroup",
                                systemImage: "person.badge.plus",
                                unavailable: !ContactActionPolicy.canAddToGroup(contact)
                            ) {
                                guard let memberID = contact.memberID else { return }
                                groupingMemberID = memberID
                            }
                        }
                        if let block {
                            Text(block == .paused ? (pauseText ?? "") : ContactActionPolicy.message(block, name: contact.name))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("contact-action-reason")
                        }
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("sharing.delete.confirm", role: .destructive) {
                        contactPendingDelete = contact
                    }
                }
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    Button("sharing.rename") { beginRename(contact) }
                        .tint(.indigo)
                }
            }
        }
    }

    private func beginRename(_ contact: SharingContact) {
        let grantID = contact.hostedGrantID ?? contact.wakeGrantID
        guard let grantID else { return }
        renameDraft = contact.name == String(localized: "sharing.someone") ? "" : contact.name
        renamingGrantID = grantID
    }

    private var addToGroupSheet: some View {
        NavigationStack {
            Form {
                if model.snapshot.friendGroups.isEmpty {
                    Text("sharing.friendGroups.empty")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.snapshot.friendGroups) { group in
                    Button(group.name) {
                        guard let groupingMemberID else {
                            model.report(summary: String(localized: "sharing.friendGroups.addFailed"))
                            self.groupingMemberID = nil
                            return
                        }
                        _ = model.addMember(groupingMemberID, toGroup: group.id)
                        self.groupingMemberID = nil
                    }
                }
            }
            .navigationTitle("sharing.addToGroup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("sharing.cancel") { groupingMemberID = nil }
                }
            }
        }
    }

    private func presentBlock(_ block: ContactWakeBlock, contact: SharingContact, pauseText: String?) {
        if block == .paused, let pauseText {
            model.statusNoticeTitle = String(localized: "sharing.tile.blockedTitle")
            model.statusNotice = pauseText
            return
        }
        model.presentContactBlock(block, name: contact.name)
    }

    private func otherName(in grant: ShareGrant) -> String {
        PersonName.listLabel(
            for: grant,
            profileID: model.profile.id,
            grants: model.grants,
            generic: String(localized: "sharing.someone")
        )
    }

    private func stateName(_ state: GrantState) -> String {
        switch state {
        case .pending: String(localized: "sharing.pending")
        case .active: String(localized: "sharing.active")
        case .revoked: String(localized: "sharing.revoked")
        }
    }
}

private struct ContactPauseTile: View {
    @Environment(\.appAccent) private var appAccent
    let showsResume: Bool
    var enabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: showsResume ? "play.fill" : "pause.fill")
                    .font(.body.weight(.semibold))
                Group {
                    if showsResume {
                        Text("sharing.resume")
                    } else {
                        Text("sharing.pause")
                    }
                }
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            .foregroundStyle(enabled ? appAccent : Color.secondary)
            .frame(minWidth: 64, minHeight: 52)
            .padding(.horizontal, 6)
            .background(
                (enabled ? appAccent : Color.secondary).opacity(showsResume ? 0.28 : 0.16),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .accessibilityLabel(Text(showsResume ? LocalizedStringKey("sharing.resume") : LocalizedStringKey("sharing.pause")))
        .accessibilityIdentifier(showsResume ? "contact-resume" : "contact-pause")
    }
}

enum ContactActionMetrics {
    static let spacing: CGFloat = 8
    static let minHeight: CGFloat = 80
}

struct ContactActionRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: ContactActionMetrics.spacing) {
            content()
        }
    }
}

struct ContactActionTile: View {
    @Environment(\.appAccent) private var appAccent
    let title: LocalizedStringKey
    let systemImage: String
    var unavailable: Bool
    /// Fixed square side. Nil keeps the tile as one flexible column in a row of actions.
    var side: CGFloat? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: side == nil ? 8 : 4) {
                Image(systemName: systemImage)
                    .font(side == nil ? .title2 : .body.weight(.semibold))
                Text(title)
                    .font(side == nil ? .caption.weight(.semibold) : .caption2.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(unavailable ? Color.secondary : appAccent)
            .padding(.horizontal, side == nil ? 6 : 4)
            .padding(.vertical, side == nil ? 8 : 4)
            .frame(maxWidth: side == nil ? .infinity : side, minHeight: side ?? ContactActionMetrics.minHeight)
            .frame(width: side, height: side)
            .background(
                (unavailable ? Color.secondary.opacity(0.12) : appAccent.opacity(0.16)),
                in: RoundedRectangle(cornerRadius: side == nil ? 14 : 12, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: side == nil ? 14 : 12, style: .continuous))
        }
        .buttonStyle(.borderless)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

private struct SendRingtoneSheet: View {
    let people: [RingtoneSendRoster.Person]
    let groups: [RingtoneSendRoster.Group]
    let custom: [CustomSound]
    var onSend: (String, [UUID]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedPeople: Set<String> = []
    @State private var selectedGroups: Set<UUID> = []
    @State private var grantIDs: [UUID]?

    var body: some View {
        NavigationStack {
            if let grantIDs {
                Form {
                    if custom.isEmpty {
                        Section {
                            Text("sharing.ringtone.none")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Section {
                            Text("sharing.ringtone.help")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Section("sound.mine") {
                            ForEach(custom) { sound in
                                Button(sound.displayName) {
                                    onSend(sound.id, grantIDs)
                                    dismiss()
                                }
                            }
                        }
                    }
                }
                .navigationTitle("sharing.ringtone.title")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("sharing.ringtone.back") { self.grantIDs = nil }
                    }
                }
            } else {
                Form {
                    Section {
                        Text("sharing.ringtone.whoHelp")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if people.isEmpty && groups.isEmpty {
                        Section {
                            Text("sharing.ringtone.nobody")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !people.isEmpty {
                        Section("sharing.ringtone.people") {
                            ForEach(people) { person in
                                recipientRow(person.name, ticked: selectedPeople.contains(person.id)) {
                                    if selectedPeople.contains(person.id) {
                                        selectedPeople.remove(person.id)
                                    } else {
                                        selectedPeople.insert(person.id)
                                    }
                                }
                                .accessibilityIdentifier("ringtone-person-\(person.id)")
                            }
                        }
                    }
                    if !groups.isEmpty {
                        Section("sharing.ringtone.groups") {
                            ForEach(groups) { group in
                                recipientRow(group.name, ticked: selectedGroups.contains(group.id)) {
                                    if selectedGroups.contains(group.id) {
                                        selectedGroups.remove(group.id)
                                    } else {
                                        selectedGroups.insert(group.id)
                                    }
                                }
                                .accessibilityIdentifier("ringtone-group-\(group.id.uuidString)")
                            }
                        }
                    }
                }
                .navigationTitle("sharing.ringtone.who")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("sharing.cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("sharing.ringtone.next") {
                            let ids = RingtoneSendRoster.grantIDs(
                                people: people,
                                groups: groups,
                                selectedPeople: selectedPeople,
                                selectedGroups: selectedGroups
                            )
                            guard !ids.isEmpty else { return }
                            grantIDs = ids
                        }
                        .disabled(selectedPeople.isEmpty && selectedGroups.isEmpty)
                        .accessibilityIdentifier("ringtone-recipients-next")
                    }
                }
            }
        }
    }

    private func recipientRow(_ name: String, ticked: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(ticked ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                Text(name)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(ticked ? .isSelected : [])
    }
}

private struct VoiceMessageSheet: View {
    var onSend: (URL?) -> Void
    var onCancel: () -> Void
    @State private var recorder = VoiceClipRecorder()
    @State private var preview = SoundPreviewPlayer()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VoiceRecorderPanel(
                        recorder: recorder,
                        preview: preview,
                        help: "sharing.voice.help",
                        onUse: { _ in },
                        onClear: { recorder.discard() }
                    )
                }
            }
            .navigationTitle("sharing.voice.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("sharing.cancel") {
                        preview.stop()
                        recorder.discard()
                        onCancel()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("sharing.voice.send") {
                        preview.stop()
                        recorder.stop()
                        onSend(recorder.fileURL)
                    }
                    .disabled(recorder.isRecording)
                }
            }
        }
        .onDisappear { recorder.stop() }
    }
}

private struct RemoveGroupMember: Identifiable, Equatable {
    var id: UUID
    var name: String
}

private struct RemoveGroupMembersSheet: View {
    let members: [RemoveGroupMember]
    var onRemove: (Set<UUID>) -> Void
    var onCancel: () -> Void
    @State private var selected: Set<UUID> = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("sharing.friendGroups.removeHelp")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("sharing.friendGroups.members") {
                    if members.isEmpty {
                        Text("sharing.friendGroups.nobody")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(members) { member in
                        let ticked = selected.contains(member.id)
                        Button {
                            if ticked {
                                selected.remove(member.id)
                            } else {
                                selected.insert(member.id)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(ticked ? Color.accentColor : Color.secondary)
                                    .accessibilityHidden(true)
                                Text(member.name)
                            }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityAddTraits(ticked ? .isSelected : [])
                        .accessibilityIdentifier("remove-member-\(member.id.uuidString)")
                    }
                }
            }
            .navigationTitle("sharing.friendGroups.remove")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("sharing.cancel") { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("sharing.friendGroups.removeConfirm") { onRemove(selected) }
                        .disabled(selected.isEmpty)
                        .accessibilityIdentifier("remove-members-confirm")
                }
            }
        }
    }
}

private struct FriendGroupEditor: View {
    let people: [SharingContact]
    var onSave: (String, [UUID]) -> Void
    var onCancel: () -> Void
    @State private var name = ""
    @State private var selected: Set<UUID> = []

    var body: some View {
        NavigationStack {
            Form {
                TextField("sharing.friendGroups.name", text: $name)
                Section("sharing.friendGroups.members") {
                    if people.isEmpty {
                        Text("sharing.friendGroups.nobody")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(people) { contact in
                        if let person = contact.memberID {
                            Button {
                                if selected.contains(person) { selected.remove(person) } else { selected.insert(person) }
                            } label: {
                                HStack {
                                    Text(contact.name)
                                    Spacer()
                                    if selected.contains(person) {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .navigationTitle("sharing.friendGroups.add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("sharing.cancel") { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("sharing.done") { onSave(name, Array(selected)) }
                        .disabled(PersonName.nonempty(name) == nil || selected.isEmpty)
                }
            }
        }
    }
}

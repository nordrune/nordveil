// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct NewGroupSheet: View {
        let model: ShellModel
        @State private var name = ""
        @State private var picked: Set<Conversation.ID> = []
        @State private var incognito: Bool

        init(model: ShellModel) {
            self.model = model
            _incognito = State(initialValue: model.incognitoByDefault)
        }

        var body: some View {
            NavigationStack {
                ScreenList(title: "New group") {
                    TextField("Group name", text: $name)
                        .font(.title3)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("group.name")
                    Section {
                        Toggle("Join as incognito", isOn: $incognito)
                            .accessibilityIdentifier("group.incognito")
                    } footer: {
                        Text(
                            IdentityAudience.group.caption(
                                profile: model.profile?.displayName ?? "", incognito: incognito))
                    }
                    if incognito {
                        Text("People join an incognito group through its link, not by invitation.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Section {
                            ContactPicker(
                                model: model, contacts: model.contacts, picked: $picked)
                        } header: {
                            Text(model.contacts.isEmpty ? "No contacts to invite yet" : "Invite")
                        }
                    }
                }
                .toolbar {
                    SheetCloseButton()
                    ToolbarItem(placement: .confirmationAction) {
                        if model.isWorking {
                            ProgressView()
                        } else {
                            Button("Create", systemImage: "checkmark") {
                                Task {
                                    await model.createGroup(
                                        name: trimmed, inviting: picked, incognito: incognito)
                                }
                            }
                            .disabled(trimmed.isEmpty)
                            .accessibilityIdentifier("group.create")
                        }
                    }
                }
            }
            .presentationBackground(.black)
        }

        private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    struct GroupSheet: View {
        private enum Question {
            case clear
            case leave
        }

        let model: ShellModel
        let groupID: Int64
        @State private var picked: Set<Conversation.ID> = []
        @State private var question: Question?

        var body: some View {
            NavigationStack {
                ScreenList(title: chat?.name ?? "Group") {
                    if let details = model.content.group {
                        if let chat {
                            InfoHeader(model: model, chat: chat, settings: details.settings)
                        }
                        profile(details)
                        IdentitySection(identity: details.identity, title: "Members know you as")
                        thisGroup(details)
                        if !model.content.relays.isEmpty {
                            Section {
                                RelayRows(relays: model.content.relays)
                            } header: {
                                Text("Relays")
                            }
                        }
                        members(details)
                        if details.access.canInvite, !candidates.isEmpty { invite }
                        leaving
                        DatabaseIDSection(model: model, title: "Group ID", id: groupID)
                    }
                }
                .toolbar { SheetCloseButton() }
                .loading("Could not read the group", isReady: model.content.group != nil) {
                    await model.loadGroup(groupID)
                }
                .question(
                    question == .leave
                        ? "You stop getting messages from this group."
                        : "All messages are deleted from this device. Members keep their copy.",
                    isPresented: isAsking, model: model
                ) { answers }
            }
            .presentationBackground(.black)
        }

        private func profile(_ details: GroupDetails) -> some View {
            Section {
                LabeledContent("Name", value: details.names.displayName)
                if !details.names.bio.isEmpty {
                    Text(details.names.bio).foregroundStyle(.secondary)
                }
                if details.access.canEdit {
                    NavigationLink("Edit picture, name, and description") {
                        NamesForm(
                            title: details.access.usesRelays ? "Edit channel" : "Edit group",
                            picture: PictureEditor(model: model, subject: .group(groupID)),
                            nameLabel: "Name", bioLabel: "Description",
                            hasFullName: false, original: details.names
                        ) { try await model.rename(group: groupID, $0) }
                    }
                    .accessibilityIdentifier("group.edit")
                }
            }
            .privacySensitive()
        }

        private func thisGroup(_ details: GroupDetails) -> some View {
            Section {
                Picker("Alerts", selection: alerts(details.settings)) {
                    Text("All messages").tag(ChatSettings.Alerts.all)
                    Text("Mentions only").tag(ChatSettings.Alerts.mentions)
                    Text("Muted").tag(ChatSettings.Alerts.none)
                }
                .disabled(model.isWorking)
                .accessibilityIdentifier("chat.mute")
                NavigationLink("Preferences") {
                    GroupPreferencesScreen(model: model, groupID: groupID, details: details)
                }
                .accessibilityIdentifier("group.preferences")
                if let chat {
                    RetentionPicker(model: model, current: details.retention, isForChat: true) {
                        await model.setRetention($0, for: chat)
                    }
                }
                if details.access.canManageLink || details.access.ownsChannel {
                    NavigationLink {
                        GroupLinkScreen(
                            model: model, groupID: groupID,
                            isFixed: details.access.ownsChannel)
                    } label: {
                        LabeledContent(
                            "Invite link", value: model.content.groupLink == nil ? "None" : "On")
                    }
                    .accessibilityIdentifier("group.link")
                }
            } header: {
                Text(details.access.usesRelays ? "This channel" : "This group")
            }
        }

        private func members(_ details: GroupDetails) -> some View {
            let shown = model.content.members.filter { $0.isCurrent || $0.isInvited }
            return Section {
                if shown.isEmpty { Text("Nobody else yet").foregroundStyle(.secondary) }
                ForEach(shown) { member in
                    MemberRow(model: model, groupID: groupID, details: details, member: member)
                }
            } header: {
                Text("Members")
            }
        }

        private var invite: some View {
            Section {
                ContactPicker(model: model, contacts: candidates, picked: $picked)
                Button("Invite \(picked.count)") {
                    let chosen = picked
                    picked = []
                    Task { await model.invite(chosen, to: groupID) }
                }
                .disabled(picked.isEmpty || model.isWorking)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("group.invite")
            } header: {
                Text("Add contacts")
            }
        }

        private var leaving: some View {
            Section {
                Button("Clear messages", role: .destructive) { question = .clear }
                    .accessibilityIdentifier("chat.clear")
                if chat?.group?.mustLeaveBeforeDelete == true {
                    Button("Leave group", role: .destructive) { question = .leave }
                        .accessibilityIdentifier("group.leave")
                }
            }
            .disabled(model.isWorking)
        }

        @ViewBuilder
        private var answers: some View {
            switch question {
            case .leave:
                Button("Leave", role: .destructive) {
                    guard let chat else { return }
                    model.sheet = nil
                    model.leave(chat)
                }
            case .clear:
                Button("Clear messages", role: .destructive) {
                    guard let chat else { return }
                    Task { await model.clear(chat) }
                }
            case nil: EmptyView()
            }
        }

        private var isAsking: Binding<Bool> {
            Binding {
                question != nil
            } set: { shown in
                if !shown { question = nil }
            }
        }

        private func alerts(_ settings: ChatSettings) -> Binding<ChatSettings.Alerts> {
            Binding {
                settings.alerts
            } set: { alerts in
                guard let chat else { return }
                var changed = settings
                changed.alerts = alerts
                Task { await model.set(changed, for: chat) }
            }
        }

        private var chat: Conversation? {
            model.conversations.first { $0.ref == .group(groupID) }
        }

        private var candidates: [Conversation] {
            let present = Set(
                model.content.members.filter { $0.isCurrent || $0.isInvited }
                    .compactMap(\.contactID))
            return model.contacts.filter { contact in
                if case .contact(let id) = contact.ref { !present.contains(id) } else { false }
            }
        }
    }

    private struct MemberRow: View {
        let model: ShellModel
        let groupID: Int64
        let details: GroupDetails
        let member: GroupMember
        @State private var isRemoving = false

        var body: some View {
            HStack(spacing: Space.md) {
                Avatar(model: model, name: member.name, image: member.image)
                LabeledContent(member.name, value: status)
                if hasActions {
                    Menu("Actions for \(member.name)", systemImage: "ellipsis") { actions }
                        .labelStyle(.iconOnly)
                        .disabled(model.isWorking)
                        .accessibilityIdentifier("member.\(member.id)")
                }
            }
            .privacySensitive()
            .question(
                "\(member.name) can no longer read or write in this group.",
                isPresented: $isRemoving, model: model
            ) {
                Button("Remove", role: .destructive) {
                    Task { await model.remove(member, group: groupID) }
                }
            }
        }

        private var status: String {
            if member.isInvited { return "Invited" }
            return member.isBlocked ? "Blocked" : member.role.rawValue.capitalized
        }

        private var opensChat: Bool {
            member.contactID.map { id in
                model.conversations.contains { $0.ref == .contact(id) }
            } ?? details.canMessage(member)
        }

        private var hasActions: Bool {
            opensChat || details.access.canRemove(member) || details.access.canBlock(member)
        }

        @ViewBuilder
        private var actions: some View {
            if opensChat {
                Button("Message", systemImage: "bubble") {
                    Task { await model.message(member, group: groupID) }
                }
            }
            let roles = details.access.assignableRoles(for: member)
            if !roles.isEmpty {
                Picker("Role", systemImage: "person.badge.key", selection: role) {
                    ForEach(roles, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.menu)
            }
            if details.access.canBlock(member) {
                Button(
                    member.isBlocked ? "Unblock for all" : "Block for all",
                    systemImage: member.isBlocked ? "hand.raised.slash" : "hand.raised"
                ) {
                    Task { await model.block(!member.isBlocked, member: member, group: groupID) }
                }
            }
            if details.access.canRemove(member) {
                Button("Remove", systemImage: "person.badge.minus", role: .destructive) {
                    isRemoving = true
                }
            }
        }

        private var role: Binding<GroupRole> {
            Binding {
                member.role
            } set: { role in
                guard role != member.role else { return }
                Task { await model.setRole(role, member: member, group: groupID) }
            }
        }
    }

    private struct GroupLinkScreen: View {
        let model: ShellModel
        let groupID: Int64
        /// The link of a channel cannot be changed or taken back.
        let isFixed: Bool
        @State private var isDeleting = false

        var body: some View {
            ScrollView {
                VStack(spacing: Space.lg) {
                    if let link = model.content.groupLink {
                        LinkCard(link: link.link, caption: "Anyone with this link can join.")
                        if !isFixed { settings(link) }
                    } else if !isFixed {
                        Text("A link lets people join without an invitation from you.")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Create link") { Task { await model.createLink(for: groupID) } }
                            .controlSize(.large)
                            .shellGlassButton(prominent: true)
                            .accessibilityIdentifier("groupLink.create")
                    }
                    if model.isWorking { ProgressView() }
                }
                .disabled(model.isWorking)
                .padding(Space.lg)
            }
            .background(.black)
            .shellSoftTopEdge()
            .inlineTitle("Invite link")
            .question(
                "The link stops working. People who joined stay.", isPresented: $isDeleting,
                model: model
            ) {
                Button("Delete link", role: .destructive) {
                    Task { await model.deleteLink(of: groupID) }
                }
            }
        }

        @ViewBuilder
        private func settings(_ link: GroupLink) -> some View {
            Picker("New members join as", selection: role(link.role)) {
                ForEach(GroupRole.forLink, id: \.self) {
                    Text($0.rawValue.capitalized).tag($0)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("groupLink.role")
            Text(
                link.role == .observer
                    ? "New members can read but not write." : "New members can read and write."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            Button("Delete link", role: .destructive) { isDeleting = true }
                .shellGlassButton()
                .accessibilityIdentifier("groupLink.delete")
        }

        private func role(_ current: GroupRole) -> Binding<GroupRole> {
            Binding {
                current
            } set: { role in
                Task { await model.setLinkRole(role, group: groupID) }
            }
        }
    }
#endif

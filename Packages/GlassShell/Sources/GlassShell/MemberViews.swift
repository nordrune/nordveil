// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct MemberRow: View {
        let model: ShellModel
        let groupID: Int64
        let details: GroupDetails
        let member: GroupMember
        @State private var removal: MemberRemoval?

        var body: some View {
            let actions = model.actions(for: member, in: details)
            HStack(spacing: Space.md) {
                MemberAvatar(
                    model: model, name: member.name, image: member.image, memberID: member.memberID)
                LabeledContent(member.name, value: status)
                if !actions.isEmpty {
                    Menu {
                        MemberButtons(
                            model: model, groupID: groupID, member: member, actions: actions,
                            removal: $removal)
                    } label: {
                        MoreLabel(title: "Actions for \(member.name)")
                    }
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("member.\(member.id)")
                }
            }
            .privacySensitive()
            .memberRemoval($removal, of: member, groupID: groupID, model: model)
        }

        private var status: String {
            if member.isInvited { return "Invited" }
            return member.isBlocked ? "Blocked" : member.role.rawValue.capitalized
        }
    }

    /// Whoever wrote a message, opened from the thread.
    struct MemberSheet: View {
        let model: ShellModel
        let groupID: Int64
        let memberID: GroupMember.ID
        @State private var removal: MemberRemoval?

        var body: some View {
            NavigationStack {
                ScreenList(title: "Member") {
                    if let details = model.content.group, let member { sections(member, details) }
                }
                .toolbar { SheetCloseButton() }
                .loading("Could not find this member", isReady: member != nil) {
                    await model.loadMembers(of: groupID)
                }
                .memberRemoval($removal, of: member, groupID: groupID, model: model)
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(.canvas)
        }

        @ViewBuilder
        private func sections(_ member: GroupMember, _ details: GroupDetails) -> some View {
            let actions = model.actions(for: member, in: details)
            Section {
                HStack(spacing: Space.md) {
                    MemberAvatar(
                        model: model, name: member.name, image: member.image,
                        memberID: member.memberID)
                    Text(member.name).font(.headline)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("member.name")
                if actions.roles.isEmpty {
                    LabeledContent("Role", value: member.role.rawValue.capitalized)
                }
                LabeledContent("Status", value: member.state)
            }
            .privacySensitive()
            if !actions.isEmpty {
                Section {
                    MemberButtons(
                        model: model, groupID: groupID, member: member, actions: actions,
                        removal: $removal)
                }
                .disabled(model.isWorking)
            }
            DatabaseIDSection(model: model, title: "Member ID", id: member.id)
        }

        private var member: GroupMember? { model.content.members.first { $0.id == memberID } }
    }

    private enum MemberRemoval {
        case only
        case withMessages
    }

    /// The same actions for a menu and for a list.
    private struct MemberButtons: View {
        let model: ShellModel
        let groupID: Int64
        let member: GroupMember
        let actions: MemberActions
        @Binding var removal: MemberRemoval?

        var body: some View {
            if actions.canMessage {
                Button("Message", systemImage: "bubble") {
                    Task { await model.message(member, group: groupID) }
                }
                .accessibilityIdentifier("member.message")
            }
            if !actions.roles.isEmpty {
                Picker("Role", systemImage: "person.badge.key", selection: role) {
                    ForEach(actions.roles, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("member.role")
            }
            if actions.canBlock {
                Button(
                    member.isBlocked ? "Unblock for all" : "Block for all",
                    systemImage: member.isBlocked ? "hand.raised.slash" : "hand.raised"
                ) {
                    Task { await model.block(!member.isBlocked, member: member, group: groupID) }
                }
                .accessibilityIdentifier("member.block")
            }
            if actions.canRemove {
                Button("Remove", systemImage: "person.badge.minus", role: .destructive) {
                    removal = .only
                }
                .listItemTint(.red)
                .accessibilityIdentifier("member.remove")
            }
            if actions.canRemoveMessages {
                Button("Remove and delete messages", systemImage: "trash", role: .destructive) {
                    removal = .withMessages
                }
                .listItemTint(.red)
                .accessibilityIdentifier("member.removeWithMessages")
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

    extension View {
        /// Belongs on a whole row or screen. A list would repeat it for every row of a section.
        fileprivate func memberRemoval(
            _ removal: Binding<MemberRemoval?>, of member: GroupMember?, groupID: Int64,
            model: ShellModel
        ) -> some View {
            let name = member?.name ?? ""
            return question(
                "\(name) can no longer read or write in this group. Their messages stay.",
                isPresented: removal.isShowing(.only), model: model
            ) {
                Button("Remove", role: .destructive) {
                    guard let member else { return }
                    Task { await model.remove(member, group: groupID) }
                }
            }
            .twoStepQuestion(
                TwoStepQuestion(
                    warning: "\(name) can no longer read or write in this group, and everything "
                        + "they wrote is deleted for all members.",
                    action: "Remove and delete messages",
                    confirmation: "Delete all messages from \(name)?",
                    finalAction: "Remove and delete"),
                isPresented: removal.isShowing(.withMessages), model: model
            ) {
                guard let member else { return }
                Task { await model.remove(member, group: groupID, withMessages: true) }
            }
        }
    }

    extension Binding<MemberRemoval?> {
        @MainActor
        fileprivate func isShowing(_ removal: MemberRemoval) -> Binding<Bool> {
            Binding<Bool> {
                wrappedValue == removal
            } set: { shown in
                if !shown, wrappedValue == removal { wrappedValue = nil }
            }
        }
    }
#endif

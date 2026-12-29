// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct NewGroupSheet: View {
        let model: ShellModel
        @State private var name = ""
        @State private var picked: Set<Conversation.ID> = []

        var body: some View {
            NavigationStack {
                List {
                    TextField("Group name", text: $name)
                        .font(.title3)
                        .autocorrectionDisabled()
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("group.name")
                    Section {
                        ContactPicker(contacts: model.contacts, picked: $picked)
                    } header: {
                        Text(model.contacts.isEmpty ? "No contacts to invite yet" : "Invite")
                    }
                }
                .oledList()
                .inlineTitle("New group")
                .toolbar {
                    SheetCloseButton()
                    ToolbarItem(placement: .confirmationAction) {
                        if model.isWorking {
                            ProgressView()
                        } else {
                            Button("Create", systemImage: "checkmark") {
                                Task { await model.createGroup(name: trimmed, inviting: picked) }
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
        let model: ShellModel
        let groupID: Int64
        @State private var picked: Set<Conversation.ID> = []
        @State private var isLeaving = false

        var body: some View {
            NavigationStack {
                List {
                    Section {
                        ForEach(model.members.filter { $0.isCurrent || $0.isInvited }) { member in
                            LabeledContent(
                                member.name,
                                value: member.isInvited ? "Invited" : member.role.capitalized
                            )
                            .listRowBackground(Color.clear)
                        }
                    } header: {
                        Text("Members")
                    }
                    if group?.group?.canInvite == true, !candidates.isEmpty {
                        Section {
                            ContactPicker(contacts: candidates, picked: $picked)
                            Button("Invite \(picked.count)") {
                                let chosen = picked
                                picked = []
                                Task { await model.invite(chosen, to: groupID) }
                            }
                            .disabled(picked.isEmpty || model.isWorking)
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("group.invite")
                        } header: {
                            Text("Add contacts")
                        }
                    }
                    if let group, group.group?.mustLeaveBeforeDelete == true {
                        Button("Leave group", role: .destructive) { isLeaving = true }
                            .listRowBackground(Color.clear)
                            .confirmationDialog(
                                "You stop getting messages from this group.",
                                isPresented: isConfirming, titleVisibility: .visible
                            ) {
                                Button("Leave", role: .destructive) {
                                    model.sheet = nil
                                    model.leave(group)
                                }
                            }
                            .accessibilityIdentifier("group.leave")
                    }
                }
                .oledList()
                .overlay { if model.isWorking { ProgressView() } }
                .inlineTitle(group?.name ?? "Group")
                .toolbar { SheetCloseButton() }
                .task { await model.loadMembers(of: groupID) }
                .onChange(of: model.gate.showsContent) { _, shown in
                    if !shown { isLeaving = false }
                }
            }
            .presentationBackground(.black)
        }

        private var isConfirming: Binding<Bool> {
            Binding {
                isLeaving && model.gate.showsContent
            } set: { shown in
                isLeaving = shown
            }
        }

        private var group: Conversation? {
            model.conversations.first { $0.ref == .group(groupID) }
        }

        private var candidates: [Conversation] {
            let present = Set(
                model.members.filter { $0.isCurrent || $0.isInvited }.compactMap(\.contactID))
            return model.contacts.filter { contact in
                if case .contact(let id) = contact.ref { !present.contains(id) } else { false }
            }
        }
    }
#endif

// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    extension ChatFeature.Allowed {
        var label: String {
            switch self {
            case .always: "Always"
            case .yes: "If both allow"
            case .no: "Off"
            }
        }
    }

    /// Rows for each chat feature. With `defaults`, a feature can also follow the profile.
    struct ChatPreferenceRows: View {
        @Binding var preferences: ChatPreferences
        var defaults: ChatPreferences?

        var body: some View {
            ForEach(ChatFeature.allCases) { feature in
                Picker(feature.title, selection: $preferences[feature]) {
                    if let defaults {
                        Text("Default (\(defaults[feature]?.label ?? "Off"))")
                            .tag(ChatFeature.Allowed?.none)
                    }
                    ForEach(feature.choices, id: \.self) { choice in
                        Text(choice.label).tag(Optional(choice))
                    }
                }
                .accessibilityIdentifier("preference.\(feature.rawValue)")
                if feature == .timedMessages, showsTimer {
                    Picker("Disappear after", selection: $preferences.timer) {
                        Text("Not set").tag(Int?.none)
                        ForEach(MessageTimer.choices(including: preferences.timer), id: \.self) {
                            Text(MessageTimer.label($0)).tag(Optional($0))
                        }
                    }
                    .accessibilityIdentifier("preference.timer")
                }
            }
        }

        private var showsTimer: Bool {
            guard let allowed = preferences[.timedMessages] else { return false }
            return allowed != .no
        }
    }

    /// Defaults of the active profile.
    struct ChatPreferencesScreen: View {
        @Bindable var model: ShellModel
        @State private var preferences: ChatPreferences

        init(model: ShellModel) {
            self.model = model
            _preferences = State(initialValue: model.profile?.preferences ?? ChatPreferences())
        }

        var body: some View {
            ScreenList(title: "Chat preferences") {
                Section {
                    ChatPreferenceRows(preferences: $preferences)
                    Button("Save and notify contacts") {
                        Task { await model.set(preferences) }
                    }
                    .disabled(preferences == model.profile?.preferences || model.isWorking)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("preferences.save")
                } header: {
                    Text("You allow")
                } footer: {
                    Text("Contacts with their own settings keep them. The others are told.")
                }
                Section {
                    option("Contacts", .contactReceipts)
                    option("Small groups", .groupReceipts)
                } header: {
                    Text("Send delivery receipts to")
                } footer: {
                    Text("Chats with their own setting keep it.")
                }
                Section {
                    option("Chats from group members", .memberContacts)
                    option("Group invitations", .groupInvitations)
                } header: {
                    Text("Accept automatically")
                }
                quickReaction
            }
            .task { await model.loadProfiles() }
        }

        private var quickReaction: some View {
            Section {
                Picker("Quick reaction", selection: $model.reactionOptions.quick) {
                    Text("Off").tag(String?.none)
                    ForEach(Reaction.choices, id: \.self) { emoji in
                        Text(Reaction.label(emoji)).tag(Optional(emoji))
                    }
                }
                .accessibilityIdentifier("preference.quickReaction")
            } header: {
                Text("On this device")
            } footer: {
                Text(
                    "Swipe a message \(swipe) to react with it, and again to take it back. "
                        + "Nobody is told about this setting.")
            }
        }

        private var swipe: String {
            model.appearance.replySwipeDirection.opposite.label.lowercased()
        }

        private func option(_ title: String, _ option: ChatProfile.Option) -> some View {
            Toggle(
                title,
                isOn: Binding {
                    model.profile?.options.contains(option) ?? false
                } set: { isOn in
                    Task { await model.set(option, isOn) }
                }
            )
            .disabled(model.isWorking)
            .accessibilityIdentifier("option.\(option.rawValue)")
        }
    }

    struct ContactPreferencesScreen: View {
        @Environment(\.dismiss) private var dismiss
        let model: ShellModel
        let contactID: Int64
        let details: ContactDetails
        @State private var preferences: ChatPreferences

        init(model: ShellModel, contactID: Int64, details: ContactDetails) {
            self.model = model
            self.contactID = contactID
            self.details = details
            _preferences = State(initialValue: details.preferences)
        }

        var body: some View {
            ScreenList(title: "Preferences") {
                Section {
                    ChatPreferenceRows(preferences: $preferences, defaults: details.defaults)
                } footer: {
                    Text("\(details.name) is told when you save.")
                }
            }
            .toolbar {
                SaveButton(model: model, isEnabled: preferences != details.preferences) {
                    Task {
                        if await model.set(preferences, contact: contactID) { dismiss() }
                    }
                }
            }
        }
    }

    struct GroupPreferencesScreen: View {
        @Environment(\.dismiss) private var dismiss
        let model: ShellModel
        let groupID: Int64
        let details: GroupDetails
        @State private var preferences: GroupPreferences

        init(model: ShellModel, groupID: Int64, details: GroupDetails) {
            self.model = model
            self.groupID = groupID
            self.details = details
            _preferences = State(initialValue: details.preferences)
        }

        var body: some View {
            ScreenList(title: "Group preferences") {
                Section {
                    ForEach(GroupFeature.shown(inChannel: details.access.usesRelays)) { feature in
                        Toggle(feature.title, isOn: $preferences[feature])
                            .accessibilityIdentifier("groupPreference.\(feature.rawValue)")
                        if feature.hasRole, preferences[feature] {
                            Picker("Allowed for", selection: $preferences[roleFor: feature]) {
                                ForEach(
                                    GroupPreferences.roles(
                                        including: preferences[roleFor: feature]),
                                    id: \.self
                                ) {
                                    Text(GroupPreferences.roleLabel($0)).tag($0)
                                }
                            }
                            .accessibilityIdentifier("groupPreference.role.\(feature.rawValue)")
                        }
                        if feature == .timedMessages, preferences[feature] {
                            Picker("Disappear after", selection: $preferences.timer) {
                                ForEach(
                                    MessageTimer.choices(including: preferences.timer), id: \.self
                                ) {
                                    Text(MessageTimer.label($0)).tag($0)
                                }
                            }
                            .accessibilityIdentifier("groupPreference.timer")
                        }
                    }
                    .disabled(!details.access.canEdit)
                } footer: {
                    Text(
                        details.access.canEdit
                            ? "Higher roles are always included. Members are told when you save."
                            : "Only owners can change these.")
                }
            }
            .toolbar {
                if details.access.canEdit {
                    SaveButton(model: model, isEnabled: preferences != details.preferences) {
                        Task {
                            if await model.set(preferences, group: groupID) { dismiss() }
                        }
                    }
                }
            }
        }
    }
#endif

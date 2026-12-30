// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct SettingsSheet: View {
        let model: ShellModel
        @State private var coreVersion: String?

        private static let sourceRepository = URL(
            string: "https://github.com/nordrune/nordveil")

        var body: some View {
            NavigationStack {
                ScreenList(title: "Settings") {
                    if let profile = model.profile {
                        Section {
                            NavigationLink {
                                NamesForm(
                                    title: "Edit profile",
                                    picture: PictureEditor(model: model, subject: .profile),
                                    original: profile.names
                                ) { try await model.rename($0) }
                            } label: {
                                ProfileCard(model: model, profile: profile)
                            }
                            .accessibilityIdentifier("settings.editProfile")
                            NavigationLink("Profiles") { ProfilesScreen(model: model) }
                                .accessibilityIdentifier("settings.profiles")
                            NavigationLink("My address") { AddressScreen(model: model) }
                                .accessibilityIdentifier("settings.address")
                        } header: {
                            Text("Profile")
                        }
                        Section {
                            NavigationLink("Chat preferences") {
                                ChatPreferencesScreen(model: model)
                            }
                            .accessibilityIdentifier("settings.preferences")
                            NavigationLink("Privacy and security") { PrivacyScreen(model: model) }
                                .accessibilityIdentifier("settings.privacy")
                            NavigationLink("Notifications") { NotificationScreen(model: model) }
                                .accessibilityIdentifier("settings.notifications")
                            NavigationLink("Chat data") { ChatDataScreen(model: model) }
                                .accessibilityIdentifier("settings.data")
                            NavigationLink("Network and servers") { NetworkScreen(model: model) }
                                .accessibilityIdentifier("settings.network")
                        }
                    }
                    Section {
                        LabeledContent("Version", value: appVersion)
                        LabeledContent(
                            "Core", value: model.isCoreLinked ? coreVersion ?? "" : "Not linked")
                        LabeledContent("License", value: "AGPL-3.0-only")
                        if let sourceRepository = Self.sourceRepository {
                            Link("Source code", destination: sourceRepository)
                        }
                    } header: {
                        Text("About")
                    } footer: {
                        Text(
                            "Unofficial third-party iOS client compatible with the SimpleX network. "
                                + "Not affiliated with SimpleX Chat Ltd. "
                                + "The core is upstream release v7.1.10, unchanged.")
                    }
                }
                .toolbar { SheetCloseButton() }
                .task { coreVersion = await model.version() }
            }
            .presentationBackground(.black)
        }

        private var appVersion: String {
            let info = Bundle.main.infoDictionary
            let version = info?["CFBundleShortVersionString"] as? String ?? ""
            let build = info?["CFBundleVersion"] as? String ?? ""
            return "\(version) (\(build))"
        }
    }

    private struct ProfileCard: View {
        let model: ShellModel
        let profile: ChatProfile

        var body: some View {
            HStack(spacing: Space.md) {
                Avatar(model: model, name: profile.displayName, image: profile.image)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(profile.displayName).font(.headline)
                    if !detail.isEmpty {
                        Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            .privacySensitive()
        }

        private var detail: String { profile.bio.isEmpty ? profile.fullName : profile.bio }
    }

    /// All profiles on this device. Tapping one makes it the active one.
    private struct ProfilesScreen: View {
        let model: ShellModel
        /// Only the ID, so no name outlives a purge.
        @State private var deletionID: Int64?

        var body: some View {
            ScreenList(title: "Profiles") {
                Section {
                    ForEach(model.content.profiles) { row($0) }
                } footer: {
                    Text(
                        "Every profile has its own chats and connections, and all of them receive.")
                }
                .disabled(model.isWorking)
                NavigationLink("New profile") {
                    NamesForm(title: "New profile", bioLabel: nil) {
                        try await model.createProfile(
                            displayName: $0.displayName, fullName: $0.fullName)
                    }
                }
                .accessibilityIdentifier("profiles.new")
            }
            .overlay { if model.isWorking { ProgressView() } }
            .task { await model.loadProfiles() }
            .question(deletionTitle, isPresented: isDeleting, model: model) {
                Button("Delete profile", role: .destructive) {
                    guard let id = deletionID else { return }
                    Task { await model.deleteProfile(id) }
                }
            }
        }

        private func row(_ profile: ChatProfile) -> some View {
            HStack(spacing: Space.md) {
                Button {
                    Task { await model.switchProfile(to: profile.userID) }
                } label: {
                    HStack(spacing: Space.md) {
                        ProfileCard(model: model, profile: profile)
                        if profile.isMuted {
                            Image(systemName: "bell.slash")
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Muted")
                        }
                        Spacer(minLength: Space.sm)
                        if profile.isActive {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        } else if profile.unread > 0 {
                            Text(profile.unread, format: .number)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("\(profile.unread) unread")
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(profile.isActive ? .isSelected : [])
                .accessibilityIdentifier("profile.\(profile.userID)")
                Menu("Actions for \(profile.displayName)", systemImage: "ellipsis") {
                    Button(
                        profile.isMuted ? "Unmute" : "Mute",
                        systemImage: profile.isMuted ? "bell" : "bell.slash"
                    ) {
                        Task { await model.muteProfile(profile.userID, !profile.isMuted) }
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        deletionID = profile.userID
                    }
                }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("profile.actions.\(profile.userID)")
            }
        }

        private var deletionTitle: String {
            guard let profile = model.content.profiles.first(where: { $0.userID == deletionID })
            else { return "" }
            let loss = "Delete \(profile.displayName) with all its chats, contacts, and address?"
            return model.content.profiles.count == 1
                ? loss + " It is your last profile, so you start over with a new one." : loss
        }

        private var isDeleting: Binding<Bool> {
            Binding {
                deletionID != nil
            } set: { shown in
                if !shown { deletionID = nil }
            }
        }
    }
#endif

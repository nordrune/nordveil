// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    enum Symbols {
        static let incognito = "theatermasks"
        static let channel = "megaphone.fill"
        static let group = "person.2.fill"
    }

    /// Which name the other side gets, chosen before anything is sent.
    struct IdentityPicker: View {
        let model: ShellModel
        let audience: IdentityAudience
        @Binding var incognito: Bool

        var body: some View {
            VStack(spacing: Space.sm) {
                Picker("Name to share", selection: $incognito) {
                    Text("Your profile").tag(false)
                    Text("Incognito").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("identity.picker")
                Text(
                    audience.caption(
                        profile: model.profile?.displayName ?? "", incognito: incognito)
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .privacySensitive()
                .accessibilityIdentifier("identity.caption")
            }
        }
    }

    /// The name this chat knows us by.
    struct IdentitySection: View {
        let identity: ChatIdentity
        let title: String

        var body: some View {
            Section {
                Label(
                    identity.name,
                    systemImage: identity.isIncognito ? Symbols.incognito : "person.crop.circle"
                )
                .accessibilityIdentifier("info.identity")
            } header: {
                Text(title)
            } footer: {
                Text(
                    identity.isIncognito
                        ? "Incognito: a random name made for this chat. Your profile is not shared."
                        : "Your profile.")
            }
            .privacySensitive()
        }
    }
#endif

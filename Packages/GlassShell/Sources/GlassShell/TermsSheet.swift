// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// The short form of `PRIVACY.md` and `NOTICE.md`, readable without a connection.
    struct TermsSheet: View {
        var body: some View {
            NavigationStack {
                ScreenList(title: "Terms & Privacy") {
                    Section {
                        Text("Share only what is lawful where you are.")
                        Text("Respect other people. No threats, harassment, or abuse.")
                        Text("No spam, and no unwanted bulk messages.")
                    } header: {
                        Text("Using public groups")
                    } footer: {
                        Text(
                            "Groups are run by their own members. Their admins can block and remove "
                                + "people, and you can leave at any time. Nordveil hosts no content."
                        )
                    }
                    Section {
                        Text("No account, no analytics, and no telemetry.")
                        Text("Chats, contacts, drafts, and keys stay encrypted on this device.")
                        Text(
                            "Messages pass through relay servers that cannot read them. Third parties "
                                + "run the preset ones under their own terms, and you can use your own."
                        )
                    } header: {
                        Text("Privacy")
                    }
                    Section {
                        Link("Privacy policy", destination: ProjectLink.privacy.url)
                            .accessibilityIdentifier("terms.privacy")
                        Link("Legal notice", destination: ProjectLink.notice.url)
                            .accessibilityIdentifier("terms.notice")
                    } footer: {
                        Text(
                            "Unofficial third-party client. Not affiliated with SimpleX Chat Ltd.")
                    }
                }
                .toolbar { SheetCloseButton() }
            }
            .presentationBackground(.canvas)
        }
    }
#endif

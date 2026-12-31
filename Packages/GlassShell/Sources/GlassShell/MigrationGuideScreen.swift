// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// How to bring the chats over from the official app. The names are the ones on its screens.
    struct MigrationGuideScreen: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        /// Off when the restore screen is the one below, so the two never stack up.
        var offersRestore = true

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("Moving from SimpleX Chat?").font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text("Bring your profiles, chats, and media with you in one backup file.")
                            .foregroundStyle(.secondary)
                    }
                    step(
                        1, "Set a passphrase",
                        """
                        In SimpleX Chat, open **Settings > Chat data > Database passphrase & export > \
                        Database passphrase**. Enter a new one and update it. The random passphrase it \
                        starts with cannot be exported.
                        """)
                    step(
                        2, "Export the database",
                        """
                        Go back one screen, tap **Export database**, and save the ZIP file to \
                        **Files > On My iPhone**. This stops the chat. Keep **Run chat** off from now \
                        on, because two apps on one database lose messages and break encryption.
                        """)
                    step(
                        3, "Restore it here",
                        """
                        In Nordveil, open **Restore a backup**, choose the ZIP file, and enter that \
                        passphrase. Keep the app open until it is done. Every page is checked before \
                        anything is replaced, and the database then gets a random key of its own in \
                        the Keychain.
                        """)
                    step(
                        4, "Check, then clean up",
                        """
                        Look through your chats and media here first. Then uninstall SimpleX Chat \
                        straight from the Home Screen. Do not open it again, because it can start the \
                        chat by itself. Only if it is still open on the export screen with the chat \
                        stopped can you tap **Delete database** there instead. Last, delete the ZIP \
                        file from **Files** and from **Recently Deleted**.
                        """)
                    if offersRestore {
                        NavigationLink {
                            RestoreScreen(model: model, offersGuide: false)
                        } label: {
                            Text("Restore a backup").frame(maxWidth: .infinity)
                        }
                        .controlSize(.large)
                        .shellGlassButton(prominent: true)
                        .accessibilityIdentifier("migration.restore")
                    }
                }
                .frame(maxWidth: metrics.readableWidth)
                .frame(maxWidth: .infinity)
                .padding(metrics.gutter)
            }
            .background(.canvas)
            .shellSoftTopEdge()
            .inlineTitle("")
        }

        private func step(
            _ number: Int, _ title: LocalizedStringKey, _ detail: LocalizedStringKey
        ) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: Space.md) {
                Image(systemName: "\(number).circle.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Step \(number)")
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(title).font(.headline)
                    Text(detail).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("migration.step\(number)")
        }
    }
#endif

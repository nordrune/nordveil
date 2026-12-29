// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct PrivacyScreen: View {
        @Bindable var model: ShellModel

        var body: some View {
            ScreenList(title: "Privacy and security") {
                Section {
                    Toggle("Incognito by default", isOn: $model.incognitoByDefault)
                        .accessibilityIdentifier("privacy.incognito")
                } footer: {
                    Text(
                        "New chats start with a random name. You can still choose for each one. "
                            + "Chats you already have do not change.")
                }
                Section {
                    Toggle("Require unlock", isOn: requiresAuthentication)
                        .accessibilityIdentifier("shell.requireUnlock")
                    if model.gate.requiresAuthentication {
                        Picker("Lock after leaving", selection: lockDelay) {
                            ForEach(LockDelay.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .accessibilityIdentifier("privacy.lockDelay")
                        Button("Lock now", systemImage: "lock.fill") { model.send(.lockTapped) }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("shell.lockNow")
                    }
                } header: {
                    Text("App lock")
                } footer: {
                    Text("Uses Face ID or your passcode.")
                }
                Section {
                    LabeledContent("Chats", value: model.isCoreLinked ? "Encrypted" : "Sample data")
                    LabeledContent("Files", value: model.isCoreLinked ? "Encrypted" : "Sample data")
                    NavigationLink("Export a backup") { BackupScreen(model: model) }
                        .accessibilityIdentifier("privacy.export")
                } header: {
                    Text("Database")
                } footer: {
                    Text("The passphrase is random and stays in the Keychain of this device.")
                }
            }
        }

        private var requiresAuthentication: Binding<Bool> {
            Binding {
                model.gate.requiresAuthentication
            } set: { required in
                model.setRequiresAuthentication(required)
            }
        }

        private var lockDelay: Binding<LockDelay> {
            Binding {
                model.gate.lockDelay
            } set: { delay in
                model.send(.lockDelayChanged(delay))
            }
        }
    }

    private struct BackupScreen: View {
        let model: ShellModel
        @State private var isRevealed = false

        var body: some View {
            ScreenList(title: "Export a backup") {
                if let archive = model.content.archive {
                    Section {
                        ShareLink("Save or share the backup", item: archive.file)
                            .accessibilityIdentifier("backup.share")
                    } footer: {
                        Text(
                            archive.skippedFiles == 0
                                ? "The copy in this app is deleted when you leave this screen."
                                : "\(archive.skippedFiles) attachments could not be added. "
                                    + "The copy in this app is deleted when you leave this screen.")
                    }
                    Section {
                        if isRevealed {
                            Text(archive.passphrase)
                                .font(.callout.monospaced())
                                .accessibilityIdentifier("backup.passphrase")
                        } else {
                            Button("Show") { isRevealed = true }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("backup.reveal")
                        }
                        Button("Copy for one minute", systemImage: "doc.on.doc") {
                            Clipboard.copySecret(archive.passphrase)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("backup.copy")
                    } header: {
                        Text("Passphrase")
                    } footer: {
                        Text(
                            "Nobody can open the backup without it. Keep it apart from the file, "
                                + "for example in a password manager.")
                    }
                    .privacySensitive()
                } else {
                    Section {
                        Button("Export") { Task { await model.exportArchive() } }
                            .disabled(model.isWorking)
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("backup.export")
                    } footer: {
                        Text(
                            "Makes an encrypted file with all profiles, chats, and attachments. "
                                + "Nothing is received until it is done. This app cannot restore a "
                                + "backup yet. Never use one on two devices at once, because that "
                                + "breaks the encryption of your chats.")
                    }
                }
            }
            .overlay { if model.isWorking { ProgressView() } }
            .onDisappear { Task { await model.discardArchive() } }
        }
    }
#endif

// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// What this device keeps: messages, files, and a backup of both.
    struct ChatDataScreen: View {
        let model: ShellModel
        @State private var isDeletingFiles = false

        var body: some View {
            ScreenList(title: "Chat data") {
                if let retention = model.content.retention {
                    Section {
                        RetentionPicker(model: model, current: retention, isForChat: false) {
                            await model.setRetention($0 ?? Retention.never)
                        }
                    } header: {
                        Text("Messages")
                    } footer: {
                        Text(
                            "For the active profile, on this device only. Contacts and groups can "
                                + "have their own setting in their info.")
                    }
                }
                if let usage = model.content.usage {
                    Section {
                        LabeledContent("On this device", value: usage.detail)
                            .accessibilityIdentifier("data.usage")
                        Button("Delete all files", role: .destructive) { isDeletingFiles = true }
                            .disabled(usage.count == 0 || model.isWorking)
                            .accessibilityIdentifier("data.deleteFiles")
                    } header: {
                        Text("Files and media")
                    } footer: {
                        Text("Photos and files of all profiles. They are encrypted.")
                    }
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
            .overlay { if model.isWorking { ProgressView() } }
            .task { await model.loadLocalData() }
            .question(
                "The photos and files of all profiles are deleted from this device, also ones that "
                    + "are still being sent. The messages stay. This cannot be undone.",
                isPresented: $isDeletingFiles, model: model
            ) {
                Button("Delete all files", role: .destructive) {
                    Task { await model.removeAllFiles() }
                }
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

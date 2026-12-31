// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI
    import UniformTypeIdentifiers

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
                    NavigationLink("Restore a backup") { RestoreScreen(model: model) }
                        .accessibilityIdentifier("data.restore")
                } header: {
                    Text("Database")
                } footer: {
                    Text("The passphrase is random and stays in the Keychain of this device.")
                }
                if model.canMove {
                    Section {
                        NavigationLink("Move to a new iPhone") { MoveSendScreen(model: model) }
                            .accessibilityIdentifier("data.moveOut")
                        NavigationLink("Move from another iPhone") {
                            MoveReceiveScreen(model: model)
                        }
                        .accessibilityIdentifier("data.moveIn")
                    } header: {
                        Text("New iPhone")
                    } footer: {
                        Text("Straight from one iPhone to the other, without a file or a server.")
                    }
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
                                : "\(archive.skippedFiles.formatted()) attachments could not be added. "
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
                                + "Nothing is received until it is done. Never use one on two "
                                + "devices at once, because that breaks the encryption of your "
                                + "chats.")
                    }
                }
            }
            .overlay { if model.isWorking { ProgressView() } }
            .onDisappear { Task { await model.discardArchive() } }
        }
    }

    /// Replaces the store with a backup, from the settings or before there is a profile.
    struct RestoreScreen: View {
        let model: ShellModel
        /// Off when the guide is the screen below.
        var offersGuide = true
        @State private var file: URL?
        @State private var passphrase = ""
        @State private var isPicking = false
        @State private var isAsking = false

        var body: some View {
            ScreenList(title: "Restore a backup") {
                Section {
                    Button(file == nil ? "Choose a backup" : "Choose another backup") {
                        isPicking = true
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("restore.choose")
                    if let file {
                        Text(file.lastPathComponent)
                            .growingLineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("restore.file")
                    }
                    SecureField("Passphrase", text: $passphrase)
                        .verbatimInput()
                        .submitLabel(.done)
                        .accessibilityIdentifier("restore.passphrase")
                    if offersGuide {
                        NavigationLink("How to export from SimpleX Chat") {
                            MigrationGuideScreen(model: model, offersRestore: false)
                        }
                        .accessibilityIdentifier("restore.guide")
                    }
                } footer: {
                    Text(
                        "A ZIP file from this app or another SimpleX client, with the passphrase it "
                            + "was made with. The backup is checked before anything is replaced.")
                }
                Section {
                    Button("Restore", role: hasProfile ? .destructive : nil) {
                        if hasProfile { isAsking = true } else { restore() }
                    }
                    .buttonStyle(.borderless)
                    .disabled(file == nil || phrase.isEmpty)
                    .accessibilityIdentifier("restore.start")
                } footer: {
                    Text(
                        "Keep the app open until it is done. Then stop using the device the backup is "
                            + "from, because two at once break the encryption of your chats. The "
                            + "network settings come from the backup as well.")
                }
            }
            .disabled(model.isWorking)
            .overlay { if model.isImporting { ProgressView("Checking the backup") } }
            .interactiveDismissDisabled(model.isImporting)
            .navigationBarBackButtonHidden(model.isImporting)
            .fileImporter(isPresented: $isPicking, allowedContentTypes: [.zip]) { result in
                if case .success(let url) = result { file = url }
            }
            .question(
                "All profiles, chats, and files on this device are deleted and replaced with the "
                    + "backup. This cannot be undone.",
                isPresented: $isAsking, model: model
            ) {
                Button("Replace everything", role: .destructive, action: restore)
            }
        }

        private var hasProfile: Bool { model.profile != nil }
        private var phrase: String {
            passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private func restore() {
            guard let file else { return }
            Task { await model.importArchive(from: file, passphrase: phrase) }
        }
    }
#endif

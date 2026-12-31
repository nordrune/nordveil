// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct ContactSheet: View {
        private enum Question {
            case switchServer
            case sync
            case clear
        }

        let model: ShellModel
        let contactID: Int64
        @State private var alias = ""
        @State private var question: Question?

        var body: some View {
            NavigationStack {
                ScreenList(title: chat?.name ?? "Contact") {
                    if let details = model.content.contact {
                        if let chat {
                            InfoHeader(model: model, chat: chat, settings: details.settings)
                        }
                        profile(details)
                        IdentitySection(identity: details.identity, title: "They know you as")
                        if details.isConnected { security(details) }
                        servers(details)
                        thisChat(details)
                        maintenance(details)
                        DatabaseIDSection(model: model, title: "Contact ID", id: contactID)
                    }
                }
                .toolbar { SheetCloseButton() }
                .loading("Could not read the contact", isReady: model.content.contact != nil) {
                    await model.loadContact(contactID)
                    alias = model.content.contact?.alias ?? ""
                }
                .question(questionTitle, isPresented: isAsking, model: model) { answers }
            }
            .presentationBackground(.canvas)
        }

        private var chat: Conversation? {
            model.conversations.first { $0.ref == .contact(contactID) }
        }

        private func profile(_ details: ContactDetails) -> some View {
            Section {
                LabeledContent("Name", value: details.name)
                if !details.fullName.isEmpty, details.fullName != details.name {
                    LabeledContent("Full name", value: details.fullName)
                }
                if !details.bio.isEmpty { Text(details.bio).foregroundStyle(.secondary) }
                TextField("Your own name for them", text: $alias)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { Task { await model.setAlias(alias, contact: contactID) } }
                    .accessibilityIdentifier("contact.alias")
            } footer: {
                Text("Only you see your own name for them.")
            }
            .privacySensitive()
        }

        private func security(_ details: ContactDetails) -> some View {
            Section {
                NavigationLink {
                    SecurityCodeScreen(model: model, contactID: contactID)
                } label: {
                    LabeledContent(
                        "Security code", value: details.isVerified ? "Verified" : "Not verified")
                }
                .accessibilityIdentifier("contact.code")
                LabeledContent(
                    "End-to-end encryption",
                    value: details.isQuantumResistant ? "Quantum resistant" : "Standard"
                )
                .accessibilityIdentifier("contact.encryption")
            }
        }

        @ViewBuilder
        private func servers(_ details: ContactDetails) -> some View {
            if let route = details.route {
                Section {
                    LabeledContent("Network status") {
                        HStack(spacing: Space.sm) {
                            StatusSymbol(mark: route.state.mark)
                            Text(route.state.label)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .accessibilityIdentifier("contact.network")
                    hosts("Receiving via", route.receiving)
                    hosts("Sending via", route.sending)
                } header: {
                    Text("Servers")
                }
            }
        }

        @ViewBuilder
        private func hosts(_ title: String, _ hosts: [String]) -> some View {
            if !hosts.isEmpty {
                LabeledContent(title) {
                    Text(hosts.joined(separator: "\n")).textSelection(.enabled).privacySensitive()
                }
            }
        }

        private func thisChat(_ details: ContactDetails) -> some View {
            Section {
                Picker(
                    "Delivery receipts",
                    selection: change(details.settings) {
                        $0.sendsReceipts
                    } set: {
                        $0.sendsReceipts = $1
                    }
                ) {
                    Text("Default").tag(Bool?.none)
                    Text("On").tag(Bool?.some(true))
                    Text("Off").tag(Bool?.some(false))
                }
                .accessibilityIdentifier("chat.receipts")
                if details.isConnected {
                    NavigationLink("Preferences") {
                        ContactPreferencesScreen(
                            model: model, contactID: contactID, details: details)
                    }
                    .accessibilityIdentifier("contact.preferences")
                }
                if let chat {
                    RetentionPicker(model: model, current: details.retention, isForChat: true) {
                        await model.setRetention($0, for: chat)
                    }
                }
            } header: {
                Text("This chat")
            }
            .disabled(model.isWorking)
        }

        private func maintenance(_ details: ContactDetails) -> some View {
            Section {
                if details.isConnected {
                    Button("Switch receiving server") { question = .switchServer }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("contact.switch")
                    switch details.encryption {
                    case .needsSync, .fine:
                        Button {
                            question = .sync
                        } label: {
                            HStack(spacing: Space.sm) {
                                Text("Renew encryption")
                                if details.encryption == .needsSync {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .accessibilityLabel("Needed")
                                }
                            }
                        }
                        .accessibilityIdentifier("contact.sync")
                    case .syncing:
                        LabeledContent("Encryption", value: "Renewing")
                    case .unavailable:
                        EmptyView()
                    }
                }
                Button("Clear messages", role: .destructive) { question = .clear }
                    .accessibilityIdentifier("chat.clear")
            } header: {
                Text("Maintenance")
            } footer: {
                if details.encryption == .needsSync {
                    Text("The encryption is out of step. Renew it to read new messages.")
                }
            }
            .disabled(model.isWorking)
        }

        private func change<Value>(
            _ settings: ChatSettings, get: @escaping (ChatSettings) -> Value,
            set: @escaping (inout ChatSettings, Value) -> Void
        ) -> Binding<Value> {
            Binding {
                get(settings)
            } set: { value in
                guard let chat else { return }
                var changed = settings
                set(&changed, value)
                Task { await model.set(changed, for: chat) }
            }
        }

        private var isAsking: Binding<Bool> {
            Binding {
                question != nil
            } set: { shown in
                if !shown { question = nil }
            }
        }

        private var questionTitle: String {
            switch question {
            case .switchServer:
                "You receive messages from this contact through another server. This finishes when "
                    + "they are online."
            case .sync:
                "Both sides agree on new keys. Compare the security code again afterwards."
            case .clear: "All messages are deleted from this device. They keep their copy."
            case nil: ""
            }
        }

        @ViewBuilder
        private var answers: some View {
            switch question {
            case .switchServer:
                Button("Switch server") { Task { await model.switchServer(contact: contactID) } }
            case .sync:
                Button("Renew encryption") {
                    let isNeeded = model.content.contact?.encryption == .needsSync
                    Task { await model.syncEncryption(contact: contactID, force: !isNeeded) }
                }
            case .clear:
                Button("Clear messages", role: .destructive) {
                    guard let chat else { return }
                    Task { await model.clear(chat) }
                }
            case nil: EmptyView()
            }
        }
    }

    extension ContactDetails.Route.State {
        fileprivate var label: String {
            switch self {
            case .connected: "Connected"
            case .connecting: "Connecting"
            case .failed: "Failed"
            case .unknown: "Unknown"
            }
        }
    }

    private struct SecurityCodeScreen: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        let contactID: Int64

        var body: some View {
            ScrollView {
                VStack(spacing: Space.lg) {
                    if let code = model.content.securityCode, let details = model.content.contact {
                        if let image = QRCode.image(for: code.text) {
                            image
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .padding(Space.lg)
                                .background(.white, in: .rect(cornerRadius: Radius.card))
                                .frame(width: metrics.codeSide, height: metrics.codeSide)
                                .accessibilityLabel("QR code of the security code")
                        }
                        Text(code.lines.joined(separator: "\n"))
                            .font(.body.monospaced())
                            .accessibilityIdentifier("code.text")
                        Label(
                            details.isVerified ? "Verified" : "Not verified",
                            systemImage: details.isVerified ? "checkmark.shield" : "shield")
                        Text(
                            "Compare the code with your contact, in person or on a call. If it is "
                                + "the same on both devices, nobody is in between."
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        FittingStack {
                            Button("Copy", systemImage: "doc.on.doc") { Clipboard.copy(code.text) }
                                .shellGlassButton()
                                .accessibilityIdentifier("code.copy")
                            Button(details.isVerified ? "Clear verification" : "Mark verified") {
                                Task {
                                    await model.setVerified(
                                        !details.isVerified, contact: contactID)
                                }
                            }
                            .shellGlassButton(prominent: !details.isVerified)
                            .accessibilityIdentifier("code.verify")
                        }
                        .disabled(model.isWorking)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(Space.lg)
                .privacySensitive()
            }
            .background(.canvas)
            .shellSoftTopEdge()
            .inlineTitle("Security code")
            .loading(
                "Could not read the code",
                isReady: model.content.securityCode != nil && model.content.contact != nil
            ) { await model.loadSecurityCode(contactID) }
        }
    }
#endif

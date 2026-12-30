// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import CoreImage.CIFilterBuiltins
    import GlassCore
    import SwiftUI

    struct ConnectSheet: View {
        private enum Tab: String, CaseIterable {
            case link = "Use a link"
            case invite = "Invite"
            case address = "My address"
        }

        let model: ShellModel
        @State private var tab = Tab.link

        var body: some View {
            NavigationStack {
                ScrollView {
                    VStack(spacing: Space.xl) {
                        Picker("Way to connect", selection: $tab) {
                            ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("connect.tab")
                        switch tab {
                        case .link: UseLinkView(model: model)
                        case .invite: InviteView(model: model)
                        case .address: AddressView(model: model)
                        }
                    }
                    .padding(Space.lg)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(.black)
                .inlineTitle("Connect")
                .toolbar { SheetCloseButton() }
            }
            .presentationBackground(.black)
        }
    }

    private struct UseLinkView: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        @State private var text = ""
        @State private var isScanning = false

        var body: some View {
            VStack(spacing: Space.lg) {
                if let offer = model.content.offer {
                    OfferCard(model: model, offer: offer)
                } else {
                    TextField("Search contacts or paste a link", text: $text, axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.plain)
                        .verbatimInput()
                        .padding(Space.md)
                        .background(.quaternary, in: .rect(cornerRadius: Radius.field))
                        .accessibilityIdentifier("connect.link")
                    HStack(spacing: Space.md) {
                        PasteButton(payloadType: String.self) { strings in
                            guard let first = strings.first else { return }
                            Task { @MainActor in
                                text = first
                                await model.lookUp(first)
                            }
                        }
                        .buttonBorderShape(.capsule)
                        .accessibilityIdentifier("connect.paste")
                        Button("Continue") { Task { await model.lookUp(text) } }
                            .shellGlassButton(prominent: true)
                            .disabled(ConnectLink(text) == nil || model.isWorking)
                            .accessibilityIdentifier("connect.continue")
                    }
                    if model.isWorking { ProgressView() }
                    #if os(iOS)
                        if isScanning {
                            CodeScanner { value in
                                isScanning = false
                                text = value
                                Task { await model.lookUp(value) }
                            }
                            .frame(width: metrics.codeSide, height: metrics.codeSide)
                            .clipShape(.rect(cornerRadius: Radius.card))
                        } else {
                            Button("Scan a QR code", systemImage: "qrcode.viewfinder") {
                                isScanning = true
                            }
                            .shellGlassButton()
                            .accessibilityIdentifier("connect.scan")
                        }
                    #endif
                    ContactBook(model: model, contacts: model.contacts(matching: text))
                }
            }
        }
    }

    /// People the user already knows, one tap away from their chat.
    private struct ContactBook: View {
        let model: ShellModel
        let contacts: [Conversation]

        var body: some View {
            if !contacts.isEmpty {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text("Your contacts")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, Space.sm)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(contacts) { row($0) }
                }
                .privacySensitive()
            }
        }

        private func row(_ contact: Conversation) -> some View {
            Button {
                model.sheet = nil
                model.select(contact.id)
            } label: {
                HStack(spacing: Space.md) {
                    Avatar(model: model, conversation: contact)
                    Text(contact.name).lineLimit(1)
                    Spacer(minLength: Space.sm)
                    if contact.isIncognito {
                        Image(systemName: Symbols.incognito)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Incognito")
                    }
                    if contact.isVerified {
                        Image(systemName: "checkmark.shield")
                            .foregroundStyle(.tint)
                            .accessibilityLabel("Verified")
                    }
                }
                .padding(.vertical, Space.sm)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("connect.contact.\(contact.id)")
        }
    }

    private struct OfferCard: View {
        let model: ShellModel
        let offer: ConnectOffer
        @State private var incognito: Bool

        init(model: ShellModel, offer: ConnectOffer) {
            self.model = model
            self.offer = offer
            _incognito = State(initialValue: model.incognitoByDefault)
        }

        var body: some View {
            VStack(spacing: Space.lg) {
                VStack(spacing: Space.xs) {
                    Text(offer.title).font(.title2.bold()).multilineTextAlignment(.center)
                    if let detail = offer.detail {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(Space.xl)
                .background(.quaternary, in: .rect(cornerRadius: Radius.card))
                .privacySensitive()
                if let audience = offer.audience {
                    IdentityPicker(model: model, audience: audience, incognito: $incognito)
                }
                HStack(spacing: Space.md) {
                    Button("Cancel") { model.discardOffer() }
                        .shellGlassButton()
                        .accessibilityIdentifier("connect.cancel")
                    Button(opensChat ? "Open chat" : "Connect") {
                        Task { await model.connect(incognito: incognito) }
                    }
                    .shellGlassButton(prominent: true)
                    .accessibilityIdentifier("connect.confirm")
                }
                .disabled(model.isWorking)
                if model.isWorking { ProgressView() }
            }
        }

        private var opensChat: Bool {
            if case .open = offer.step { true } else { false }
        }
    }

    private struct InviteView: View {
        let model: ShellModel
        @State private var incognito: Bool

        init(model: ShellModel) {
            self.model = model
            _incognito = State(initialValue: model.incognitoByDefault)
        }

        var body: some View {
            if let invitation = model.invitation {
                InviteLinkView(model: model, conversation: invitation)
            } else {
                VStack(spacing: Space.lg) {
                    Text("A one-time link connects one person to you.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    IdentityPicker(model: model, audience: .invitation, incognito: $incognito)
                    Button("Create link") {
                        Task { await model.createInvitation(incognito: incognito) }
                    }
                    .controlSize(.large)
                    .shellGlassButton(prominent: true)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("connect.createInvitation")
                    if model.isWorking { ProgressView() }
                }
            }
        }
    }

    /// Our own one-time link while nobody has used it.
    struct InviteLinkView: View {
        let model: ShellModel
        let conversation: Conversation

        var body: some View {
            if case .invite(let link) = conversation.status {
                VStack(spacing: Space.lg) {
                    LinkCard(link: link, caption: "Works once. Share it with one person.")
                    IdentityPicker(model: model, audience: .invitation, incognito: incognito)
                        .disabled(model.busy.contains(conversation.id))
                }
            }
        }

        private var incognito: Binding<Bool> {
            Binding {
                conversation.isIncognito
            } set: { next in
                model.setIncognito(next, for: conversation)
            }
        }
    }

    struct AddressScreen: View {
        let model: ShellModel

        var body: some View {
            ScrollView {
                AddressView(model: model).padding(Space.lg)
            }
            .background(.black)
            .shellSoftTopEdge()
            .inlineTitle("My address")
        }
    }

    private struct AddressView: View {
        private enum Removal: Identifiable {
            case replace
            case delete
            var id: Self { self }
        }

        let model: ShellModel
        @State private var isLoaded = false
        @State private var isRotating = false
        @State private var removal: Removal?

        var body: some View {
            VStack(spacing: Space.lg) {
                if let address = model.content.address {
                    LinkCard(link: address.link, caption: caption(address.settings))
                    settings(address)
                    HStack(spacing: Space.md) {
                        Button("Replace") { removal = .replace }
                            .shellGlassButton()
                            .accessibilityIdentifier("address.replace")
                        Button("Delete", role: .destructive) { removal = .delete }
                            .shellGlassButton()
                            .accessibilityIdentifier("address.delete")
                    }
                    .disabled(model.isWorking)
                } else if isLoaded, !model.isWorking {
                    Text("A permanent address that you can give to many people.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Create address") { Task { await model.createAddress() } }
                        .controlSize(.large)
                        .shellGlassButton(prominent: true)
                        .accessibilityIdentifier("address.create")
                }
                if model.isWorking || !isLoaded { ProgressView() }
            }
            .task {
                await model.loadAddress()
                isLoaded = true
            }
            .question(
                "New requests get fresh encryption keys. The address and your contacts stay.",
                isPresented: $isRotating, model: model
            ) {
                Button("Rotate keys") { Task { await model.rotateAddressKeys() } }
            }
            .onChange(of: model.gate.showsContent) { _, shown in
                if !shown { removal = nil }
            }
            .confirmationDialog(
                "The current address stops working. Your contacts stay.",
                isPresented: isConfirming, titleVisibility: .visible, presenting: removal
            ) { removal in
                switch removal {
                case .replace:
                    Button("Replace address", role: .destructive) {
                        Task { await model.replaceAddress() }
                    }
                case .delete:
                    Button("Delete address", role: .destructive) {
                        Task { await model.deleteAddress() }
                    }
                }
            }
        }

        private func caption(_ settings: AddressSettings) -> String {
            settings.acceptsAutomatically
                ? "Anyone with this address is connected to you at once."
                : "Anyone with this address can ask to connect. You decide who does."
        }

        private func settings(_ address: ContactAddress) -> some View {
            VStack(alignment: .leading, spacing: Space.md) {
                Toggle("Accept automatically", isOn: setting(\.acceptsAutomatically, of: address))
                    .accessibilityIdentifier("address.autoAccept")
                if address.settings.acceptsAutomatically {
                    Toggle("Accept incognito", isOn: setting(\.acceptsIncognito, of: address))
                        .disabled(!address.allowsIncognito)
                        .accessibilityIdentifier("address.autoAcceptIncognito")
                    if !address.allowsIncognito {
                        Text(
                            "This address already shows your profile, so it cannot answer incognito."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
                Button("Rotate encryption keys", systemImage: "key") { isRotating = true }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("address.rotate")
            }
            .padding(Space.lg)
            .background(.quaternary, in: .rect(cornerRadius: Radius.card))
            .disabled(model.isWorking)
        }

        private func setting(
            _ path: WritableKeyPath<AddressSettings, Bool>, of address: ContactAddress
        ) -> Binding<Bool> {
            Binding {
                address.settings[keyPath: path]
            } set: { isOn in
                var settings = address.settings
                settings[keyPath: path] = isOn
                Task { await model.set(settings) }
            }
        }

        private var isConfirming: Binding<Bool> {
            Binding {
                removal != nil && model.gate.showsContent
            } set: { shown in
                if !shown { removal = nil }
            }
        }
    }

    /// A link as a QR code, with copy and share.
    struct LinkCard: View {
        @Environment(\.layoutMetrics) private var metrics
        let link: InviteLink
        let caption: String

        var body: some View {
            VStack(spacing: Space.lg) {
                if let code = QRCode.image(for: link.shareable) {
                    code
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(Space.lg)
                        .background(.white, in: .rect(cornerRadius: Radius.card))
                        .frame(width: metrics.codeSide, height: metrics.codeSide)
                        .accessibilityLabel("QR code of your link")
                }
                Text(caption)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: Space.md) {
                    Button("Copy", systemImage: "doc.on.doc") { Clipboard.copy(link.shareable) }
                        .shellGlassButton()
                        .accessibilityIdentifier("link.copy")
                    ShareLink(item: link.shareable)
                        .shellGlassButton()
                        .accessibilityIdentifier("link.share")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.lg)
            .privacySensitive()
        }
    }

    enum QRCode {
        static func image(for text: String) -> Image? {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(text.utf8)
            filter.correctionLevel = "M"
            guard let output = filter.outputImage,
                let image = CIContext().createCGImage(output, from: output.extent)
            else { return nil }
            return Image(decorative: image, scale: 1)
        }
    }
#endif

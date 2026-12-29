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
                if let offer = model.offer {
                    OfferCard(model: model, offer: offer)
                } else {
                    TextField("Paste a link", text: $text, axis: .vertical)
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
                }
            }
        }
    }

    private struct OfferCard: View {
        let model: ShellModel
        let offer: ConnectOffer

        var body: some View {
            VStack(spacing: Space.lg) {
                VStack(spacing: Space.xs) {
                    Text(offer.title).font(.title2.bold()).multilineTextAlignment(.center)
                    Text(offer.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(Space.xl)
                .background(.quaternary, in: .rect(cornerRadius: Radius.card))
                .privacySensitive()
                HStack(spacing: Space.md) {
                    Button("Cancel") { model.discardOffer() }
                        .shellGlassButton()
                        .accessibilityIdentifier("connect.cancel")
                    Button(opensChat ? "Open chat" : "Connect") { Task { await model.connect() } }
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

        var body: some View {
            if let link = model.invitation {
                LinkCard(link: link, caption: "Works once. Share it with one person.")
            } else {
                VStack(spacing: Space.lg) {
                    Text("A one-time link connects one person to you.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Create link") { Task { await model.createInvitation() } }
                        .controlSize(.large)
                        .shellGlassButton(prominent: true)
                        .disabled(model.isWorking)
                        .accessibilityIdentifier("connect.createInvitation")
                    if model.isWorking { ProgressView() }
                }
            }
        }
    }

    private struct AddressView: View {
        private enum Removal: Identifiable {
            case replace
            case delete
            var id: Self { self }
        }

        let model: ShellModel
        @State private var removal: Removal?

        var body: some View {
            VStack(spacing: Space.lg) {
                if let address = model.address {
                    LinkCard(
                        link: address,
                        caption: "Anyone with this address can ask to connect. You decide who does."
                    )
                    HStack(spacing: Space.md) {
                        Button("Replace") { removal = .replace }
                            .shellGlassButton()
                            .accessibilityIdentifier("address.replace")
                        Button("Delete", role: .destructive) { removal = .delete }
                            .shellGlassButton()
                            .accessibilityIdentifier("address.delete")
                    }
                    .disabled(model.isWorking)
                } else if !model.isWorking {
                    Text("A permanent address that you can give to many people.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Create address") { Task { await model.createAddress() } }
                        .controlSize(.large)
                        .shellGlassButton(prominent: true)
                        .accessibilityIdentifier("address.create")
                }
                if model.isWorking { ProgressView() }
            }
            .task { await model.loadAddress() }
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

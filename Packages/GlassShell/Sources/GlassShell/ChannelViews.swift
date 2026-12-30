// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct NewChannelSheet: View {
        let model: ShellModel
        @State private var name = ""

        var body: some View {
            NavigationStack {
                ZStack {
                    if let channel = model.content.channel { ready(channel) } else { form }
                }
                .background(.black)
                .inlineTitle(model.content.channel?.conversation.name ?? "New public channel")
                .toolbar { SheetCloseButton() }
            }
            .presentationBackground(.black)
        }

        private var form: some View {
            ScreenList(title: "New public channel") {
                Section {
                    TextField("Channel name", text: $name)
                        .font(.title3)
                        .autocorrectionDisabled()
                        .privacySensitive()
                        .accessibilityIdentifier("channel.name")
                } footer: {
                    Text(
                        "Only you can post, and anyone with the link can read. Relays pass the posts "
                            + "on and can read them. They and your subscribers see "
                            + "“\(model.profile?.displayName ?? "")”.")
                }
            }
            .toolbar {
                SaveButton(model: model, title: "Create", isEnabled: !trimmed.isEmpty) {
                    Task { await model.createChannel(name: trimmed) }
                }
            }
        }

        private func ready(_ channel: NewChannel) -> some View {
            ScrollView {
                VStack(spacing: Space.xl) {
                    LinkCard(link: channel.link.link, caption: "Anyone with this link can read.")
                    VStack(alignment: .leading, spacing: Space.md) {
                        Text("Relays").font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                        RelayRows(relays: channel.relays)
                        if !channel.relays.contains(where: { $0.state == .active }) {
                            Text("People can join as soon as one relay is ready.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Open channel") { model.openChannel() }
                        .controlSize(.large)
                        .shellGlassButton(prominent: true)
                        .accessibilityIdentifier("channel.open")
                }
                .padding(Space.lg)
            }
            .shellSoftTopEdge()
            .task { await model.followRelays() }
        }

        private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    struct RelayRows: View {
        let relays: [ChannelRelay]

        var body: some View {
            ForEach(relays) { relay in
                LabeledContent(relay.name) {
                    HStack(spacing: Space.sm) {
                        StatusDot(style: relay.state.style)
                        Text(relay.state.label)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    extension ChannelRelay.State {
        fileprivate var label: String {
            switch self {
            case .connecting: "Connecting"
            case .active: "Ready"
            case .failed: "Failed"
            }
        }

        fileprivate var style: AnyShapeStyle {
            switch self {
            case .connecting: AnyShapeStyle(.orange)
            case .active: AnyShapeStyle(.green)
            case .failed: AnyShapeStyle(.red)
            }
        }
    }
#endif

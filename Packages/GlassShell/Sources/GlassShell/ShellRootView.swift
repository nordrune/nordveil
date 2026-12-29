// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    public struct ShellRootView: View {
        private let model: ShellModel
        @State private var metrics = LayoutMetrics.initial

        public init(model: ShellModel) {
            self.model = model
        }

        public var body: some View {
            AdaptiveSplitView {
                NavigationStack {
                    ConversationListView(model: model)
                        .navigationDestination(item: pushedSelection) { _ in
                            ThreadView(conversation: model.selected)
                        }
                }
            } detail: {
                NavigationStack {
                    ThreadView(conversation: model.selected)
                }
            }
            .environment(\.layoutMetrics, metrics)
            .onLayoutMetricsChange { metrics = $0 }
            .background(.black)
            .overlay {
                if !model.gate.showsContent {
                    PrivacyShield(isLocked: model.gate.isLocked && !model.gate.isCovered) {
                        model.send(.unlockTapped)
                    }
                }
            }
        }

        /// The split posture shows the thread in its own pane, so nothing is pushed there and
        /// folding turns the open thread into a push.
        private var pushedSelection: Binding<Conversation.ID?> {
            Binding {
                metrics.allowsSplit ? nil : model.selection
            } set: { next in
                if !metrics.allowsSplit { model.selection = next }
            }
        }
    }

    struct PrivacyShield: View {
        let isLocked: Bool
        let unlock: () -> Void

        var body: some View {
            ZStack {
                Color.black.ignoresSafeArea()
                if isLocked {
                    Button("Unlock", systemImage: "faceid", action: unlock)
                        .controlSize(.large)
                        .shellGlassButton(prominent: true)
                        .accessibilityIdentifier("shell.unlock")
                }
            }
        }
    }

    struct ConversationListView: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel

        var body: some View {
            List(model.conversations) { conversation in
                Button {
                    model.selection = conversation.id
                } label: {
                    ConversationRow(
                        conversation: conversation,
                        isSelected: metrics.allowsSplit && model.selection == conversation.id
                    )
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("shell.conversation.\(conversation.id)")
            }
            .listStyle(.plain)
            .shellSoftTopEdge()
            .overlay {
                if model.conversations.isEmpty {
                    if model.isCoreLinked {
                        ContentUnavailableView("No conversations", systemImage: "bubble")
                    } else {
                        ContentUnavailableView(
                            "Core not linked",
                            systemImage: "shippingbox",
                            description: Text("Run make core, then make gen.")
                        )
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu("Privacy", systemImage: "lock") {
                        Toggle("Require unlock", isOn: requiresAuthentication)
                        if model.gate.requiresAuthentication {
                            Button("Lock now", systemImage: "lock.fill") {
                                model.send(.lockTapped)
                            }
                        }
                    }
                    .accessibilityIdentifier("shell.privacy")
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
    }

    private struct ConversationRow: View {
        let conversation: Conversation
        let isSelected: Bool

        var body: some View {
            HStack(spacing: Space.md) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(conversation.name)
                        .font(.headline)
                        .foregroundStyle(
                            isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    Text(conversation.messages.last?.text ?? "")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: Space.sm)
                if conversation.unread > 0 {
                    Text(conversation.unread, format: .number)
                        .font(.caption.monospacedDigit().bold())
                        .foregroundStyle(.tint)
                        .accessibilityLabel("\(conversation.unread) unread")
                }
            }
            .padding(.vertical, Space.sm)
            .contentShape(.rect)
            .privacySensitive()
        }
    }

    struct ThreadView: View {
        @Environment(\.layoutMetrics) private var metrics
        let conversation: Conversation?

        var body: some View {
            if let conversation {
                ScrollView {
                    LazyVStack(spacing: Space.sm) {
                        ForEach(conversation.messages) { message in
                            Text(message.text)
                                .padding(.horizontal, Space.md)
                                .padding(.vertical, Space.sm)
                                .background(
                                    message.isOutgoing
                                        ? AnyShapeStyle(.tint.opacity(GlassTint.selected))
                                        : AnyShapeStyle(.quaternary),
                                    in: .rect(cornerRadius: Radius.card)
                                )
                                .frame(
                                    maxWidth: .infinity,
                                    alignment: message.isOutgoing ? .trailing : .leading
                                )
                        }
                    }
                    .frame(maxWidth: metrics.readableWidth)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, metrics.gutter)
                }
                .defaultScrollAnchor(.bottom)
                .shellSoftTopEdge()
                .privacySensitive()
                .navigationTitle(conversation.name)
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
            } else {
                ContentUnavailableView("Select a conversation", systemImage: "bubble")
            }
        }
    }
#endif

// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    extension Subscriptions.Health {
        var label: String {
            switch self {
            case .idle: "Not in use"
            case .offline: "Not connected"
            case .partial: "Connecting"
            case .connected: "Connected"
            }
        }

        var style: AnyShapeStyle {
            switch self {
            case .connected: AnyShapeStyle(.green)
            case .partial: AnyShapeStyle(.orange)
            case .offline: AnyShapeStyle(.red)
            case .idle: AnyShapeStyle(.tertiary)
            }
        }
    }

    struct StatusDot: View {
        let style: AnyShapeStyle

        var body: some View {
            Circle().fill(style).frame(width: Space.sm, height: Space.sm)
                .accessibilityHidden(true)
        }
    }

    /// What the servers did since the counters started, read again every two seconds.
    struct ServersSheet: View {
        private enum Tab: String, CaseIterable {
            case messages = "Messages"
            case files = "Files"
        }

        let model: ShellModel
        @State private var tab = Tab.messages
        @State private var showsEveryone = false
        @State private var showsPercentage = false
        @State private var isResetting = false

        var body: some View {
            NavigationStack {
                ScreenList(title: "Servers") {
                    if let stats = model.content.stats {
                        Picker("Kind", selection: $tab) {
                            ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        .pickerStyle(.segmented)
                        .listRowSeparator(.hidden)
                        .accessibilityIdentifier("servers.tab")
                        let scope = showsEveryone ? stats.everyone : stats.profile
                        switch tab {
                        case .messages: messages(scope.messages)
                        case .files: files(scope.files)
                        }
                        Section {
                            if model.content.profiles.count > 1 {
                                Toggle("Count all profiles", isOn: $showsEveryone)
                                    .accessibilityIdentifier("servers.everyone")
                            }
                            Button("Reset counters", role: .destructive) { isResetting = true }
                                .disabled(model.isWorking)
                                .accessibilityIdentifier("servers.reset")
                        } footer: {
                            Text(
                                "Counted on this device since "
                                    + stats.since.formatted(date: .abbreviated, time: .shortened)
                                    + ".")
                        }
                    }
                }
                .toolbar { SheetCloseButton() }
                .loading("Could not read the servers", isReady: model.content.stats != nil) {
                    await model.loadServerStats()
                }
                .task {
                    await model.loadProfiles()
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2))
                        if model.content.stats != nil, !model.isWorking {
                            await model.loadServerStats(isQuiet: true)
                        }
                    }
                }
                .question(
                    "All counters start again at zero.", isPresented: $isResetting, model: model
                ) {
                    Button("Reset counters", role: .destructive) {
                        Task { await model.resetServerStats() }
                    }
                }
            }
            .presentationBackground(.black)
        }

        @ViewBuilder
        private func messages(_ messages: ServerStats.Messages) -> some View {
            Section {
                count("Sent", messages.sent)
                count("Sent through private routing", messages.sentPrivately)
                count("Received", messages.received)
            }
            Section {
                LabeledContent("Active connections") {
                    HStack(spacing: Space.sm) {
                        StatusDot(style: messages.subscriptions.health.style)
                        Text(share(messages.subscriptions)).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
                .accessibilityIdentifier("servers.active")
                Toggle("Show percentage", isOn: $showsPercentage)
                    .accessibilityIdentifier("servers.percentage")
            } header: {
                Text("Receiving")
            }
            servers("Connected servers", messages.connected)
            servers("Used earlier", messages.earlier)
            servers(
                "Reached through your servers", messages.proxied,
                note: "These servers get your messages from yours, so they never see your IP "
                    + "address.")
        }

        @ViewBuilder
        private func files(_ files: ServerStats.Files) -> some View {
            Section {
                size("Uploaded", files.uploaded)
                size("Downloaded", files.downloaded)
            }
            servers("Connected servers", files.connected)
            servers("Used earlier", files.earlier)
        }

        @ViewBuilder
        private func servers(
            _ title: String, _ servers: [ServerStats.Server], note: String = ""
        ) -> some View {
            if !servers.isEmpty {
                Section {
                    ForEach(servers) { server in
                        HStack(spacing: Space.md) {
                            StatusDot(style: server.health.style)
                            Text(server.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: Space.sm)
                            if let subscriptions = server.subscriptions {
                                Text(share(subscriptions)).monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(server.health.label)
                    }
                } header: {
                    Text(title)
                } footer: {
                    if !note.isEmpty { Text(note) }
                }
            }
        }

        private func share(_ subscriptions: Subscriptions) -> String {
            showsPercentage
                ? subscriptions.share.formatted(.percent.precision(.fractionLength(0)))
                : "\(subscriptions.active) of \(subscriptions.total)"
        }

        private func count(_ title: String, _ value: Int) -> some View {
            LabeledContent(title) { Text(value, format: .number).monospacedDigit() }
        }

        private func size(_ title: String, _ value: Int64) -> some View {
            LabeledContent(title) {
                Text(value, format: .byteCount(style: .file)).monospacedDigit()
            }
        }
    }
#endif

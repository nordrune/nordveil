// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct CallSettingsScreen: View {
        let model: ShellModel
        @Bindable var calls: CallCenter

        var body: some View {
            ScreenList(title: "Calls") {
                Section {
                    Toggle("Voice and video calls", isOn: $calls.isEnabled)
                        .accessibilityIdentifier("calls.enabled")
                } footer: {
                    Text(
                        "Calls ring while the app is open. When this is off, nobody can call you "
                            + "here, and the caller is not told.")
                }
                if calls.isEnabled, let settings = model.content.callSettings {
                    Section {
                        Toggle("Always use a relay", isOn: option(settings, \.hidesAddress))
                            .accessibilityIdentifier("calls.relay")
                    } header: {
                        Text("IP address")
                    } footer: {
                        Text(
                            "Hides your IP address from the people you call. Without a relay, they "
                                + "can see it. The relay sees it either way, but not what you say.")
                    }
                    Section {
                        Toggle("Use the iPhone call screen", isOn: option(settings, \.usesSystem))
                            .accessibilityIdentifier("calls.system")
                    } footer: {
                        Text(
                            "Shows calls like phone calls, also on the lock screen. iOS then knows "
                                + "that you are in a call. Your list of recent calls stays empty.")
                    }
                    Section {
                        NavigationLink {
                            CallServersScreen(model: model)
                        } label: {
                            LabeledContent(
                                "Call servers",
                                value: settings.ownServers.isEmpty && !settings.hasUnreadableServers
                                    ? "Preset" : "Your own")
                        }
                        .accessibilityIdentifier("calls.servers")
                    } footer: {
                        if let problem = settings.problem {
                            Text(problem).foregroundStyle(.red)
                        }
                    }
                }
            }
            .disabled(model.isWorking)
            .loading("Could not read the call settings", isReady: model.content.callSettings != nil)
            {
                await model.loadCallSettings()
            }
        }

        private func option(
            _ settings: CallSettings, _ path: WritableKeyPath<CallSettings, Bool>
        ) -> Binding<Bool> {
            Binding {
                settings[keyPath: path]
            } set: { isOn in
                var changed = settings
                changed[keyPath: path] = isOn
                Task { await model.set(changed) }
            }
        }
    }

    private struct CallServersScreen: View {
        let model: ShellModel

        var body: some View {
            ScreenList(title: "Call servers") {
                if let settings = model.content.callSettings {
                    if settings.ownServers.isEmpty {
                        Section {
                            ForEach(IceServer.presets, id: \.url) { row($0) }
                        } header: {
                            Text("Preset")
                        } footer: {
                            Text("Run by SimpleX Chat. Your own servers replace them.")
                        }
                    } else {
                        Section {
                            ForEach(settings.ownServers.indices, id: \.self) { index in
                                NavigationLink {
                                    CallServerForm(model: model, index: index)
                                } label: {
                                    row(settings.ownServers[index])
                                }
                            }
                        } header: {
                            Text("Your servers")
                        }
                    }
                    Section {
                        NavigationLink("Add a server") { CallServerForm(model: model, index: nil) }
                            .accessibilityIdentifier("calls.addServer")
                        if !settings.ownServers.isEmpty || settings.hasUnreadableServers {
                            Button("Use the preset servers", role: .destructive) {
                                var changed = settings
                                changed.setServers([])
                                Task { await model.set(changed) }
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("calls.usePresets")
                        }
                    } footer: {
                        if let problem = settings.problem {
                            Text(problem).foregroundStyle(.red)
                        }
                    }
                }
            }
            .disabled(model.isWorking)
        }

        private func row(_ server: IceServer) -> some View {
            LabeledContent(server.name, value: server.scheme.rawValue.uppercased())
                .privacySensitive()
        }
    }

    private struct CallServerForm: View {
        @Environment(\.dismiss) private var dismiss
        let model: ShellModel
        /// Nil adds one.
        let index: Int?
        @State private var server: IceServer
        @State private var port: String

        init(model: ShellModel, index: Int?) {
            self.model = model
            self.index = index
            let saved = index.flatMap { index in
                model.content.callSettings?.ownServers.indices.contains(index) == true
                    ? model.content.callSettings?.ownServers[index] : nil
            }
            let server = saved ?? IceServer(transport: .tcp)
            _server = State(initialValue: server)
            _port = State(initialValue: String(server.port))
        }

        var body: some View {
            ScreenList(title: index == nil ? "Add a server" : "Call server") {
                Section {
                    Picker("Type", selection: $server.scheme) {
                        ForEach(IceServer.Scheme.allCases, id: \.self) {
                            Text($0.rawValue.uppercased()).tag($0)
                        }
                    }
                    .accessibilityIdentifier("calls.server.type")
                    TextField("Host", text: $server.host)
                        .verbatimInput()
                        .accessibilityIdentifier("calls.server.host")
                    TextField("Port", text: $port)
                        .verbatimInput()
                        .accessibilityIdentifier("calls.server.port")
                    Picker("Transport", selection: $server.transport) {
                        Text("Default").tag(IceServer.Transport?.none)
                        ForEach(IceServer.Transport.allCases, id: \.self) {
                            Text($0.rawValue.uppercased()).tag(IceServer.Transport?.some($0))
                        }
                    }
                } footer: {
                    Text("TURN servers relay calls and hide your IP address. STUN servers do not.")
                }
                if server.isRelay {
                    Section {
                        TextField("User", text: $server.username)
                            .verbatimInput()
                            .accessibilityIdentifier("calls.server.user")
                        SecureField("Password", text: $server.credential)
                            .verbatimInput()
                            .accessibilityIdentifier("calls.server.password")
                    } footer: {
                        Text("Kept in the encrypted database, and in your backups.")
                    }
                }
                if index != nil {
                    Button("Delete server", role: .destructive) { save { $0.remove(at: $1) } }
                        .accessibilityIdentifier("calls.server.delete")
                }
            }
            .privacySensitive()
            .disabled(model.isWorking)
            .toolbar {
                SaveButton(model: model, isEnabled: edited != nil) {
                    guard let edited else { return }
                    save { $1 < $0.count ? $0[$1] = edited : $0.append(edited) }
                }
            }
        }

        /// Nil until it can be used.
        private var edited: IceServer? {
            guard let number = Int(port) else { return nil }
            var next = server
            next.host = next.host.trimmingCharacters(in: .whitespaces)
            next.port = number
            if !next.isRelay { (next.username, next.credential) = ("", "") }
            return next.isValid ? next : nil
        }

        private func save(_ change: (inout [IceServer], Int) -> Void) {
            guard var settings = model.content.callSettings else { return }
            var servers = settings.ownServers
            let place = index.map { min($0, servers.count) } ?? servers.count
            change(&servers, place)
            settings.setServers(servers)
            Task { if await model.set(settings) { dismiss() } }
        }
    }
#endif

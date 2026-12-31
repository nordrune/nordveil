// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct NetworkScreen: View {
        let model: ShellModel

        var body: some View {
            ScreenList(title: "Network and servers") {
                Section {
                    ForEach(model.content.operators) { op in
                        NavigationLink {
                            OperatorScreen(model: model, operatorID: op.id)
                        } label: {
                            LabeledContent(op.name, value: op.isEnabled ? "On" : "Off")
                        }
                        .accessibilityIdentifier("operator.\(op.id)")
                    }
                } header: {
                    Text("Server operators")
                } footer: {
                    Text("Companies that run the preset servers. This applies to all profiles.")
                }
                Section {
                    NavigationLink("Message servers") { ServersScreen(model: model, kind: .smp) }
                        .accessibilityIdentifier("network.smp")
                    NavigationLink("File servers") { ServersScreen(model: model, kind: .xftp) }
                        .accessibilityIdentifier("network.xftp")
                } header: {
                    Text("Servers of this profile")
                }
                Section {
                    NavigationLink("Advanced") { AdvancedScreen(model: model) }
                        .accessibilityIdentifier("network.advanced")
                    Button("Reconnect all servers") { Task { await model.reconnect() } }
                        .disabled(model.isWorking)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("network.reconnect")
                }
            }
            .task { await model.loadServers() }
        }
    }

    private struct OperatorScreen: View {
        let model: ShellModel
        let operatorID: Int

        var body: some View {
            ScreenList(title: current?.name ?? "Operator") {
                if let current {
                    Section {
                        Toggle("Use for new connections", isOn: change(current, \.isEnabled))
                            .accessibilityIdentifier("operator.enabled")
                    } footer: {
                        Text(current.domains.formatted())
                    }
                    if current.isEnabled {
                        Section {
                            role("Receive messages", .receiveMessages, current)
                            role("Private routing", .routeMessages, current)
                        } header: {
                            Text("Messages")
                        }
                        Section {
                            role("Send files", .sendFiles, current)
                            role("Receive files", .receiveFiles, current)
                        } header: {
                            Text("Files")
                        }
                    }
                    if let group = model.content.servers?.groups.first(where: {
                        $0.id == operatorID
                    }) {
                        presets(
                            "Message servers",
                            group.servers(.smp).map { ($0.id, $0.name, $0.isEnabled) })
                        presets(
                            "File servers",
                            group.servers(.xftp).map { ($0.id, $0.name, $0.isEnabled) })
                        presets(
                            "Channel relays",
                            group.relays.map { ($0.id, "\($0.name)\n\($0.host)", $0.isEnabled) })
                    }
                }
            }
            .disabled(model.isWorking)
        }

        @ViewBuilder
        private func presets(
            _ title: String, _ servers: [(id: String, name: String, isOn: Bool)]
        ) -> some View {
            if !servers.isEmpty {
                Section {
                    ForEach(servers, id: \.id) {
                        LabeledContent($0.name, value: $0.isOn ? "On" : "Off")
                    }
                } header: {
                    Text(title)
                }
            }
        }

        private var current: ServerOperator? {
            model.content.operators.first { $0.id == operatorID }
        }

        private func role(
            _ title: String, _ role: ServerOperator.Role, _ current: ServerOperator
        ) -> some View {
            Toggle(title, isOn: change(current, \.[role]))
        }

        private func change(
            _ current: ServerOperator, _ path: WritableKeyPath<ServerOperator, Bool>
        ) -> Binding<Bool> {
            Binding {
                current[keyPath: path]
            } set: { isOn in
                var changed = current
                changed[keyPath: path] = isOn
                Task { await model.set(changed) }
            }
        }
    }

    private struct ServersScreen: View {
        let model: ShellModel
        let kind: ServerAddress.Kind

        var body: some View {
            ScreenList(title: kind == .smp ? "Message servers" : "File servers") {
                ForEach(model.content.servers?.groups ?? []) { group in
                    let servers = group.servers(kind)
                    if !servers.isEmpty {
                        Section {
                            ForEach(servers) { server in
                                NavigationLink {
                                    ServerScreen(model: model, kind: kind, serverID: server.id)
                                } label: {
                                    LabeledContent(
                                        server.name, value: server.isEnabled ? "On" : "Off")
                                }
                            }
                        } header: {
                            Text(group.operator?.name ?? "Your servers")
                        }
                    }
                }
                if model.content.servers != nil {
                    NavigationLink("Add a server") { NewServerScreen(model: model, kind: kind) }
                        .accessibilityIdentifier("servers.add")
                }
            }
            .loading("Could not read the servers", isReady: model.content.servers != nil) {
                await model.loadServers()
            }
        }
    }

    private struct ServerScreen: View {
        @Environment(\.dismiss) private var dismiss
        let model: ShellModel
        let kind: ServerAddress.Kind
        let serverID: ChatServer.ID
        @State private var isDeleting = false

        var body: some View {
            ScreenList(title: server?.name ?? "Server") {
                if let server {
                    Section {
                        Toggle("Use for new connections", isOn: isEnabled(server))
                            .accessibilityIdentifier("server.enabled")
                        Text(server.address)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    if let address = ServerAddress(server.address) {
                        ServerTestSection(model: model, address: address)
                    }
                    if !server.isPreset {
                        Button("Delete server", role: .destructive) { isDeleting = true }
                            .accessibilityIdentifier("server.delete")
                    }
                }
            }
            .disabled(model.isWorking)
            .question(
                "New connections stop using this server. Chats that already use it go on.",
                isPresented: $isDeleting, model: model
            ) {
                Button("Delete server", role: .destructive) {
                    guard let server, var servers = model.content.servers else { return }
                    servers.remove(server)
                    Task {
                        if await model.set(servers) { dismiss() }
                    }
                }
            }
        }

        private var server: ChatServer? {
            model.content.servers?.groups.flatMap { $0.servers(kind) }.first { $0.id == serverID }
        }

        private func isEnabled(_ server: ChatServer) -> Binding<Bool> {
            Binding {
                server.isEnabled
            } set: { isOn in
                guard var servers = model.content.servers else { return }
                servers.setEnabled(isOn, server)
                Task { await model.set(servers) }
            }
        }
    }

    private struct NewServerScreen: View {
        @Environment(\.dismiss) private var dismiss
        let model: ShellModel
        let kind: ServerAddress.Kind
        @State private var text = ""

        var body: some View {
            ScreenList(title: "Add a server") {
                Section {
                    TextField("\(kind.rawValue)://key@host", text: $text, axis: .vertical)
                        .lineLimit(1...4)
                        .font(.callout.monospaced())
                        .verbatimInput()
                        .accessibilityIdentifier("server.address")
                } footer: {
                    if !text.isEmpty, address == nil {
                        Text("This is not a \(kind.rawValue) server address.")
                    }
                }
                if let address { ServerTestSection(model: model, address: address) }
            }
            .toolbar {
                SaveButton(model: model, title: "Add", isEnabled: canAdd) {
                    guard let address, var servers = model.content.servers else { return }
                    servers.add(address)
                    Task {
                        if await model.set(servers) { dismiss() }
                    }
                }
            }
        }

        private var address: ServerAddress? {
            ServerAddress(text).flatMap { $0.kind == kind ? $0 : nil }
        }

        private var canAdd: Bool {
            address.map { model.content.servers?.contains($0) == false } ?? false
        }
    }

    private struct ServerTestSection: View {
        let model: ShellModel
        let address: ServerAddress
        @State private var result: ServerTest?

        var body: some View {
            Section {
                Button("Test server") {
                    result = nil
                    Task { result = await model.test(address) }
                }
                .disabled(model.isWorking)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("server.test")
            } footer: {
                switch result {
                case .passed: Label("The server works.", systemImage: "checkmark.circle")
                case .failed(let reason): Text(reason).foregroundStyle(.red)
                case nil: if model.isWorking { ProgressView() }
                }
            }
            .onChange(of: address) { result = nil }
        }
    }

    /// Reads the settings before the form copies them.
    private struct AdvancedScreen: View {
        let model: ShellModel

        var body: some View {
            ZStack {
                if let network = model.content.network {
                    AdvancedNetworkScreen(model: model, network: network)
                } else {
                    ScreenList(title: "Advanced") {}
                }
            }
            .loading("Could not read the settings", isReady: model.content.network != nil) {
                await model.loadNetwork()
            }
        }
    }

    private struct AdvancedNetworkScreen: View {
        private enum Login: Hashable {
            case isolated
            case open
            case password
        }

        let model: ShellModel
        @State private var network: NetworkConfig
        @State private var usesProxy: Bool
        @State private var host: String
        @State private var port: String
        @State private var login: Login
        @State private var user: String
        @State private var password: String

        init(model: ShellModel, network: NetworkConfig) {
            self.model = model
            let proxy = network.proxy ?? SocksProxy()
            _network = State(initialValue: network)
            _usesProxy = State(initialValue: network.hasProxy)
            _host = State(initialValue: proxy.host)
            _port = State(initialValue: String(proxy.port))
            var login = Login.isolated
            var credentials = ("", "")
            switch proxy.access {
            case .isolated: break
            case .open: login = .open
            case .login(let user, let password):
                login = .password
                credentials = (user, password)
            }
            _login = State(initialValue: login)
            _user = State(initialValue: credentials.0)
            _password = State(initialValue: credentials.1)
        }

        var body: some View {
            ScreenList(title: "Advanced") {
                proxySection
                routingSection
                isolationSection
                timeoutSection
                keepAliveSection
                Section {
                    Button("Use timeouts for Tor or VPN") { network.useProxyTimeouts() }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("network.proxyTimeouts")
                    Button("Reset to recommended") {
                        network.reset()
                        usesProxy = false
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("network.reset")
                } footer: {
                    Text("Nothing changes until you save. Saving reconnects to all servers.")
                }
            }
            .toolbar {
                SaveButton(model: model, isEnabled: isValid && edited != model.content.network) {
                    Task { await model.set(edited) }
                }
            }
        }

        private var proxySection: some View {
            Section {
                Toggle("Use a SOCKS5 proxy", isOn: $usesProxy)
                    .accessibilityIdentifier("network.proxy")
                if usesProxy {
                    TextField("IP address", text: $host)
                        .verbatimInput()
                        .accessibilityIdentifier("network.proxyHost")
                    TextField("Port", text: $port)
                        .verbatimInput()
                        .accessibilityIdentifier("network.proxyPort")
                    Picker("Sign in", selection: $login) {
                        Text("Separate Tor circuits").tag(Login.isolated)
                        Text("Without").tag(Login.open)
                        Text("User and password").tag(Login.password)
                    }
                    if login == .password {
                        TextField("User", text: $user).verbatimInput()
                        SecureField("Password", text: $password)
                    }
                }
                Picker("Onion hosts", selection: $network.onionHosts) {
                    Text("Off").tag(NetworkConfig.OnionHosts.no)
                    Text("When available").tag(NetworkConfig.OnionHosts.preferred)
                    Text("Required").tag(NetworkConfig.OnionHosts.required)
                }
            } header: {
                Text("Proxy")
            } footer: {
                if usesProxy, !proxy.isValid {
                    Text("Enter an IP address, a port, and a login without “:” and “@”.")
                        .foregroundStyle(.red)
                } else {
                    Text("For Tor, run a Tor app on this device and enter its SOCKS address.")
                }
            }
            .privacySensitive()
        }

        private var routingSection: some View {
            Section {
                Picker("Private routing", selection: $network.privateRouting) {
                    Text("Always").tag(NetworkConfig.PrivateRouting.always)
                    Text("Unknown servers").tag(NetworkConfig.PrivateRouting.unknown)
                    Text("Unknown, without a proxy").tag(NetworkConfig.PrivateRouting.unprotected)
                    Text("Never").tag(NetworkConfig.PrivateRouting.never)
                }
                .accessibilityIdentifier("network.routing")
                Picker("Send directly instead", selection: $network.routingFallback) {
                    Text("Allowed").tag(NetworkConfig.RoutingFallback.allow)
                    Text("When your IP is hidden").tag(NetworkConfig.RoutingFallback.allowProtected)
                    Text("Never").tag(NetworkConfig.RoutingFallback.prohibit)
                }
                .disabled(network.privateRouting == .never)
                Toggle(
                    "Show message status",
                    isOn: Binding {
                        model.showsRouting
                    } set: { isOn in
                        model.showsRouting = isOn
                    }
                )
                .accessibilityIdentifier("network.showRouting")
            } header: {
                Text("Private message routing")
            } footer: {
                Text(
                    "Your own servers pass messages on, so the servers of your contacts never see "
                        + "your IP address. Message status marks those messages with an arrow.")
            }
        }

        private var isolationSection: some View {
            Section {
                Picker("Transport isolation", selection: $network.isolation) {
                    Text("Chat profile").tag(NetworkConfig.Isolation.user)
                    Text("App session").tag(NetworkConfig.Isolation.session)
                    Text("Server").tag(NetworkConfig.Isolation.server)
                    Text("Each contact and member").tag(NetworkConfig.Isolation.entity)
                }
                .accessibilityIdentifier("network.isolation")
                Picker("Use port 443", selection: $network.webPort) {
                    Text("All servers").tag(NetworkConfig.WebPort.all)
                    Text("Preset servers").tag(NetworkConfig.WebPort.preset)
                    Text("Off").tag(NetworkConfig.WebPort.off)
                }
            } header: {
                Text("Connections")
            } footer: {
                if network.isolation == .entity {
                    Text("One connection for each contact and member uses more battery and data.")
                }
            }
        }

        private var timeoutSection: some View {
            Section {
                ForEach(NetworkConfig.Interval.allCases) { interval in
                    Picker(interval.title, selection: $network[interval]) {
                        choices(interval.choices, current: network[interval]) {
                            Self.seconds(Double($0) / 1_000_000)
                        }
                    }
                }
                Picker("Ping attempts", selection: $network.pingCount) {
                    choices(NetworkConfig.pingCounts, current: network.pingCount) { $0.formatted() }
                }
            } header: {
                Text("Timeouts")
            }
        }

        private var keepAliveSection: some View {
            Section {
                Toggle("TCP keep-alive", isOn: $network.keepsAlive)
                if network.keepsAlive {
                    ForEach(NetworkConfig.KeepAliveField.allCases) { field in
                        Picker(field.title, selection: $network[field]) {
                            choices(field.choices, current: network[field]) {
                                field == .keepCnt ? $0.formatted() : Self.seconds(Double($0))
                            }
                        }
                    }
                }
            }
        }

        private static func seconds(_ value: Double) -> String {
            Measurement(value: value, unit: UnitDuration.seconds)
                .formatted(.measurement(width: .abbreviated, usage: .asProvided))
        }

        /// The usual values, and the current one when something else set it.
        private func choices(
            _ values: [Int], current: Int, label: @escaping (Int) -> String
        ) -> some View {
            ForEach(values.contains(current) ? values : (values + [current]).sorted(), id: \.self) {
                Text(label($0)).tag($0)
            }
        }

        private var proxy: SocksProxy {
            let access: SocksProxy.Access =
                switch login {
                case .isolated: .isolated
                case .open: .open
                case .password: .login(user: user, password: password)
                }
            return SocksProxy(
                host: host.trimmingCharacters(in: .whitespaces),
                port: Int(port.trimmingCharacters(in: .whitespaces)) ?? 0, access: access)
        }

        private var isValid: Bool { !usesProxy || proxy.isValid }

        private var edited: NetworkConfig {
            var edited = network
            edited.proxy = usesProxy ? proxy : nil
            // Saves the choice that is shown, also when the core had a mode of its own.
            edited.onionHosts = network.onionHosts
            return edited
        }
    }

    extension NetworkConfig.Interval {
        fileprivate var title: String {
            switch self {
            case .connect: "Connect"
            case .connectInBackground: "Connect in the background"
            case .reply: "Reply"
            case .replyInBackground: "Reply in the background"
            case .perKilobyte: "Extra for each KB"
            case .ping: "Ping every"
            }
        }
    }

    extension NetworkConfig.KeepAliveField {
        fileprivate var title: String {
            switch self {
            case .keepIdle: "Start after"
            case .keepIntvl: "Repeat every"
            case .keepCnt: "Attempts"
            }
        }
    }
#endif

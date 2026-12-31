// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// The end of the settings: this app, its pages, and the network it works with.
    struct AboutSections: View {
        let model: ShellModel

        var body: some View {
            Section {
                NavigationLink {
                    AppVersionScreen(model: model)
                } label: {
                    LabeledContent("Version", value: AppVersion.current.label)
                }
                .accessibilityIdentifier("about.version")
                Link("Send feedback", destination: ProjectLink.feedback.url)
                Link("Source code", destination: ProjectLink.source.url)
                Link("Releases", destination: ProjectLink.releases.url)
                Link("Privacy policy", destination: ProjectLink.privacy.url)
                Link("Legal notice", destination: ProjectLink.notice.url)
                Link(destination: ProjectLink.license.url) {
                    LabeledContent("License", value: "AGPL-3.0-only")
                }
            } header: {
                Text("About")
            }
            Section {
                Link("SimpleX Network", destination: ProjectLink.network.url)
                Link("Upstream core", destination: ProjectLink.upstreamCore.url)
            } header: {
                Text("Built on SimpleX")
            } footer: {
                Text(
                    "Nordveil is an unofficial third-party client and is not affiliated with SimpleX "
                        + "Chat Ltd. Its core is upstream release v7.1.10, unchanged. To support the "
                        + "network itself, go to simplex.chat.")
            }
        }
    }

    extension AppVersion {
        static var current: AppVersion {
            let info = Bundle.main.infoDictionary
            return AppVersion(
                version: info?["CFBundleShortVersionString"] as? String ?? "",
                build: info?["CFBundleVersion"] as? String ?? "")
        }

        static var system: String {
            let version = ProcessInfo.processInfo.operatingSystemVersion
            let patch = version.patchVersion == 0 ? "" : ".\(version.patchVersion)"
            return "\(version.majorVersion).\(version.minorVersion)\(patch)"
        }
    }

    private struct AppVersionScreen: View {
        let model: ShellModel
        @State private var info: VersionInfo?
        @State private var copies = 0
        @State private var isCopied = false

        var body: some View {
            ScreenList(title: "Version") {
                Section {
                    LabeledContent("App version", value: AppVersion.current.version)
                    LabeledContent("App build", value: AppVersion.current.build)
                    LabeledContent(
                        "Core version", value: model.isCoreLinked ? info?.core ?? "" : "Not linked")
                    if let simplexmq = info?.simplexmq {
                        LabeledContent("simplexmq", value: simplexmq)
                    }
                    Button(
                        isCopied ? "Copied" : "Copy version info",
                        systemImage: isCopied ? "checkmark" : "doc.on.doc"
                    ) {
                        Clipboard.copy(
                            AppVersion.current.report(core: info, system: AppVersion.system))
                        copies += 1
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isCoreLinked && info == nil)
                    .accessibilityIdentifier("version.copy")
                } footer: {
                    Text("Paste it into a bug report. It says nothing about you or this device.")
                }
                NavigationLink("Developer") { DeveloperScreen(model: model) }
                    .accessibilityIdentifier("version.developer")
            }
            .sensoryFeedback(.success, trigger: copies)
            .task { info = await model.version() }
            .task(id: copies) {
                guard copies > 0 else { return }
                isCopied = true
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                isCopied = false
            }
        }
    }

    private struct DeveloperScreen: View {
        @Bindable var model: ShellModel

        var body: some View {
            ScreenList(title: "Developer") {
                Section {
                    NavigationLink("Chat console") { ConsoleScreen(model: model) }
                        .disabled(!model.isCoreLinked)
                        .accessibilityIdentifier("developer.console")
                } footer: {
                    if !model.isCoreLinked { Text("This build has no core.") }
                }
                Section {
                    Toggle("Show developer options", isOn: $model.showsDeveloperOptions)
                        .accessibilityIdentifier("developer.options")
                } footer: {
                    Text(
                        "Shows database IDs on the info screens of contacts, groups, and messages.")
                }
            }
        }
    }

    /// Commands go to the core as they are typed.
    private struct ConsoleScreen: View {
        @Environment(\.layoutMetrics) private var metrics
        let model: ShellModel
        @State private var command = ""
        @State private var position = ScrollPosition(idType: ConsoleEntry.ID.self)
        @FocusState private var isFocused: Bool

        var body: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.lg) {
                    if model.content.console.isEmpty {
                        Text("Try /version or /users.").foregroundStyle(.secondary)
                    }
                    ForEach(model.content.console) { entry($0) }
                }
                .scrollTargetLayout()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(metrics.gutter)
            }
            .scrollPosition($position)
            // An answer can be longer than the screen, so it is read from its start.
            .onChange(of: model.content.console.last?.id) { _, id in
                if let id { position.scrollTo(id: id, anchor: .top) }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(.canvas)
            .privacySensitive()
            .safeAreaBar(edge: .top) { caution }
            .safeAreaBar(edge: .bottom) { input }
            .shellSoftTopEdge()
            .inlineTitle("Chat console")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Clear", systemImage: "trash") { model.clearConsole() }
                        .disabled(model.content.console.isEmpty)
                        .accessibilityIdentifier("console.clear")
                }
            }
            .onAppear { isFocused = true }
        }

        private var caution: some View {
            HStack(spacing: Space.md) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(
                    "Commands run directly on the core of this device, without questions. They can "
                        + "delete chats. Restart the app after you change something."
                )
                .font(.footnote)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.md)
            .shellGlassSurface(in: .rect(cornerRadius: Radius.panel))
            .padding(.horizontal, metrics.gutter)
            .padding(.vertical, Space.xs)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("console.caution")
        }

        private func entry(_ entry: ConsoleEntry) -> some View {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(entry.command).foregroundStyle(.tint)
                Text(entry.preview).foregroundStyle(.secondary)
            }
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .contextMenu {
                Button("Copy command", systemImage: "terminal") { Clipboard.copy(entry.command) }
                Button("Copy output", systemImage: "doc.on.doc") { Clipboard.copy(entry.output) }
            }
        }

        private var input: some View {
            GlassEffectContainer(spacing: Space.sm) {
                HStack(spacing: Space.sm) {
                    TextField("Command", text: $command)
                        .textFieldStyle(.plain)
                        .font(.body.monospaced())
                        .verbatimInput()
                        .submitLabel(.send)
                        .focused($isFocused)
                        .onSubmit(run)
                        .padding(.horizontal, Space.lg)
                        .frame(minHeight: Space.touch)
                        .shellGlassSurface(in: .capsule, interactive: true)
                        .accessibilityIdentifier("console.command")
                    if model.isWorking {
                        ProgressView().frame(width: Space.touch, height: Space.touch)
                    } else {
                        Button("Run", action: run)
                            .shellGlassButton()
                            .disabled(trimmed.isEmpty)
                            .accessibilityIdentifier("console.run")
                    }
                }
            }
            .padding(.horizontal, metrics.gutter)
            .padding(.vertical, Space.xs)
        }

        private var trimmed: String { command.trimmingCharacters(in: .whitespacesAndNewlines) }

        private func run() {
            guard !trimmed.isEmpty, !model.isWorking else { return }
            let next = trimmed
            command = ""
            isFocused = true
            Task { await model.runConsole(next) }
        }
    }

    /// The row number in the core's database, for the console. Hidden without developer options.
    struct DatabaseIDSection: View {
        let model: ShellModel
        let title: String
        let id: Int64

        var body: some View {
            if model.showsDeveloperOptions {
                Section {
                    LabeledContent(title) {
                        Text(verbatim: String(id)).monospacedDigit().textSelection(.enabled)
                    }
                    .accessibilityIdentifier("developer.id")
                } header: {
                    Text("Developer")
                }
            }
        }
    }
#endif

// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct SettingsSheet: View {
        let model: ShellModel
        @State private var coreVersion: String?

        var body: some View {
            NavigationStack {
                List {
                    Group {
                        if let profile = model.profile {
                            Section {
                                LabeledContent("Name", value: profile.displayName)
                                if !profile.fullName.isEmpty {
                                    LabeledContent("Full name", value: profile.fullName)
                                }
                            } header: {
                                Text("Profile")
                            }
                            .privacySensitive()
                        }
                        Section {
                            Toggle("Require unlock", isOn: requiresAuthentication)
                                .accessibilityIdentifier("shell.requireUnlock")
                            if model.gate.requiresAuthentication {
                                Button("Lock now", systemImage: "lock.fill") {
                                    model.send(.lockTapped)
                                }
                                .accessibilityIdentifier("shell.lockNow")
                            }
                        } header: {
                            Text("Privacy")
                        }
                        Section {
                            LabeledContent("Version", value: appVersion)
                            LabeledContent(
                                "Core", value: model.isCoreLinked ? coreVersion ?? "" : "Not linked"
                            )
                            LabeledContent("License", value: "AGPL-3.0-only")
                        } header: {
                            Text("About")
                        } footer: {
                            Text(
                                "Independent third-party iOS client compatible with the SimpleX network"
                            )
                        }
                    }
                    .listRowBackground(Color.clear)
                }
                .oledList()
                .inlineTitle("Settings")
                .toolbar { SheetCloseButton() }
                .task { coreVersion = await model.version() }
            }
            .presentationBackground(.black)
        }

        private var appVersion: String {
            let info = Bundle.main.infoDictionary
            let version = info?["CFBundleShortVersionString"] as? String ?? ""
            let build = info?["CFBundleVersion"] as? String ?? ""
            return "\(version) (\(build))"
        }

        private var requiresAuthentication: Binding<Bool> {
            Binding {
                model.gate.requiresAuthentication
            } set: { required in
                model.setRequiresAuthentication(required)
            }
        }
    }
#endif

// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct PrivacyScreen: View {
        @Bindable var model: ShellModel

        var body: some View {
            ScreenList(title: "Privacy and security") {
                Section {
                    Toggle("Incognito by default", isOn: $model.incognitoByDefault)
                        .accessibilityIdentifier("privacy.incognito")
                } footer: {
                    Text(
                        "New chats start with a random name. You can still choose for each one. "
                            + "Chats you already have do not change.")
                }
                Section {
                    Toggle("Require unlock", isOn: requiresAuthentication)
                        .accessibilityIdentifier("shell.requireUnlock")
                    if model.gate.requiresAuthentication {
                        Picker("Lock after leaving", selection: lockDelay) {
                            ForEach(LockDelay.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .accessibilityIdentifier("privacy.lockDelay")
                        Button("Lock now", systemImage: "lock.fill") { model.send(.lockTapped) }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("shell.lockNow")
                    }
                } header: {
                    Text("App lock")
                } footer: {
                    Text("Uses Face ID or your passcode.")
                }
                Section {
                    Toggle("Show last messages", isOn: option(\.showsPreviews))
                        .accessibilityIdentifier("privacy.previews")
                    Toggle("Keep drafts", isOn: option(\.keepsDrafts))
                        .accessibilityIdentifier("privacy.drafts")
                    Toggle("Remove link tracking", isOn: option(\.cleansLinks))
                        .accessibilityIdentifier("privacy.links")
                } header: {
                    Text("Chats")
                } footer: {
                    Text(
                        "Drafts stay in memory only. Without them, unsent text is gone when you open "
                            + "another chat. Link tracking is removed from what you send, copy, and "
                            + "share.")
                }
                .disabled(model.isWorking)
                Section {
                    Toggle("Download media automatically", isOn: option(\.acceptsPhotos))
                        .accessibilityIdentifier("privacy.photos")
                    Picker("Blur photos", selection: option(\.blurRadius)) {
                        ForEach(
                            PrivacyOptions.blurChoices(including: model.privacy.blurRadius),
                            id: \.self
                        ) {
                            Text(PrivacyOptions.blurLabel($0)).tag($0)
                        }
                    }
                    .accessibilityIdentifier("privacy.blur")
                } header: {
                    Text("Media")
                } footer: {
                    Text(
                        "Only small photos, videos, and voice messages download on their own, and never "
                            + "from servers you do not use. A tap uncovers a blurred photo until you "
                            + "leave the chat.")
                }
                .disabled(model.isWorking)
            }
        }

        private func option<Value>(
            _ path: WritableKeyPath<PrivacyOptions, Value>
        ) -> Binding<Value> {
            Binding {
                model.privacy[keyPath: path]
            } set: { value in
                var options = model.privacy
                options[keyPath: path] = value
                Task { await model.set(options) }
            }
        }

        private var requiresAuthentication: Binding<Bool> {
            Binding {
                model.gate.requiresAuthentication
            } set: { required in
                model.setRequiresAuthentication(required)
            }
        }

        private var lockDelay: Binding<LockDelay> {
            Binding {
                model.gate.lockDelay
            } set: { delay in
                model.send(.lockDelayChanged(delay))
            }
        }
    }
#endif

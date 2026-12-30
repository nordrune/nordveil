// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    struct AppearanceScreen: View {
        @Bindable var model: ShellModel
        private static let samples = ["Ann", "Bo", "Cleo"]

        var body: some View {
            ScreenList(title: "Appearance") {
                Section {
                    Toggle("Group chat avatars", isOn: $model.appearance.showsGroupAvatars)
                        .accessibilityIdentifier("appearance.groupAvatars")
                } footer: {
                    Text("Shows who wrote each message in a group. Direct chats stay without.")
                }
                if model.appearance.showsGroupAvatars {
                    Section {
                        Picker("Fallback avatar", selection: $model.appearance.fallback) {
                            ForEach(FallbackAvatar.allCases, id: \.self) { style in
                                HStack(spacing: Space.sm) {
                                    Text(style.label)
                                    Spacer(minLength: Space.sm)
                                    ForEach(Self.samples, id: \.self) { sample(style, $0) }
                                }
                                .tag(style)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("appearance.\(style.rawValue)")
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } header: {
                        Text("Fallback avatar")
                    } footer: {
                        Text(
                            "Only for members without a photo. It is drawn on this device from their "
                                + "random ID in the group.")
                    }
                }
            }
        }

        @ViewBuilder
        private func sample(_ style: FallbackAvatar, _ name: String) -> some View {
            if style == .initials {
                Avatar(model: model, name: name, image: nil, size: AvatarSize.title)
            } else {
                GeneratedAvatar(style: style, seed: AvatarSeed(name), size: AvatarSize.title)
            }
        }
    }
#endif

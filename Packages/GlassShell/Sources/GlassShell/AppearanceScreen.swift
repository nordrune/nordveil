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
                    Picker("Light or dark", selection: $model.appearance.mode) {
                        ForEach(AppearanceMode.allCases, id: \.self) { mode in
                            Text(mode.label)
                                .tag(mode)
                                .accessibilityIdentifier("appearance.mode.\(mode.rawValue)")
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Light or dark")
                } footer: {
                    Text("System follows this device. Photos, videos, and calls stay dark.")
                }
                if model.canChangeAppIcon {
                    Section("App icon") {
                        ForEach(AppIconOption.allCases, id: \.self) { option in
                            AppIconRow(option: option, isSelected: model.appIcon == option) {
                                Task { await model.selectAppIcon(option) }
                            }
                        }
                    }
                    .disabled(model.isChangingAppIcon)
                }
                Section {
                    Picker("Fallback avatar", selection: $model.appearance.fallback) {
                        ForEach(FallbackAvatar.allCases, id: \.self) { style in
                            ReflowingStack {
                                Text(style.label)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                HStack(spacing: Space.sm) {
                                    ForEach(Self.samples, id: \.self) { name in
                                        GeneratedAvatar(
                                            style: style, seed: AvatarSeed(name), name: name,
                                            size: AvatarSize.title)
                                    }
                                }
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
                        "For contacts, groups, channels, and members without a photo. It is drawn on "
                            + "this device, and only you see it.")
                }
                Section {
                    Toggle("Group chat avatars", isOn: $model.appearance.showsGroupAvatars)
                        .accessibilityIdentifier("appearance.groupAvatars")
                } footer: {
                    Text(
                        "Shows who wrote each message beside it in a group. Direct chats stay without."
                    )
                }
                Section {
                    Picker("Swipe to reply", selection: $model.appearance.replySwipeDirection) {
                        ForEach(ReplySwipeDirection.allCases, id: \.self) { direction in
                            Text(direction.label)
                                .tag(direction)
                                .accessibilityIdentifier(
                                    "appearance.replySwipe.\(direction.rawValue)")
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Swipe to reply")
                } footer: {
                    Text(
                        "Which way you pull a message to answer it. A swipe from the edge of the screen "
                            + "still goes back.")
                }
            }
        }
    }

    private struct AppIconRow: View {
        let option: AppIconOption
        let isSelected: Bool
        let select: () -> Void
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            Button(action: select) {
                HStack(spacing: Space.md) {
                    preview
                    Text(option.label)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("appearance.appIcon.\(option.rawValue)")
        }

        private var preview: some View {
            let shape = RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
            return Image(option.previewAssetName)
                .resizable()
                .scaledToFill()
                .frame(width: Space.touch, height: Space.touch)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(
                        contrast == .increased
                            ? AnyShapeStyle(.secondary) : AnyShapeStyle(.separator),
                        lineWidth: Stroke.border)
                }
                .accessibilityHidden(true)
        }
    }
#endif

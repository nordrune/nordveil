// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// The members of the group over the composer, while a name is typed after `@`. The system makes
    /// its glass solid for Reduce Transparency and outlines it for Increase Contrast.
    struct MentionPicker: View {
        @Environment(\.layoutMetrics) private var metrics
        @Environment(\.dynamicTypeSize) private var textSize
        @ScaledMetric(relativeTo: .body) private var rowHeight = Space.touch
        let model: ShellModel
        let members: [GroupMember]
        /// Whom the text names already.
        let mentioned: Set<GroupMember.ID>
        let choose: (GroupMember) -> Void
        @State private var contentHeight: CGFloat = 0

        var body: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if isFull {
                        Text("A message can mention \(Mentions.limit) members.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, Space.lg)
                            .padding(.vertical, Space.sm)
                    }
                    ForEach(members) { row($0) }
                }
                .padding(.vertical, Space.xs)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    contentHeight = $0
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.never)
            .frame(height: min(max(contentHeight, rowHeight), limit))
            .clipShape(.rect(cornerRadius: Radius.panel))
            .shellGlassSurface(in: .rect(cornerRadius: Radius.panel))
            .privacySensitive()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Members to mention")
            .accessibilityIdentifier("composer.mentions")
        }

        private var isFull: Bool { mentioned.count >= Mentions.limit }

        /// Half a row at the end says that there are more.
        private var limit: CGFloat {
            let isLow = textSize.isAccessibilitySize || metrics.posture == .compactLandscape
            return rowHeight * (isLow ? 2.5 : 4.5)
        }

        private func row(_ member: GroupMember) -> some View {
            let isMentioned = mentioned.contains(member.id)
            return Button {
                choose(member)
            } label: {
                HStack(spacing: Space.md) {
                    MemberAvatar(
                        model: model, name: member.name, image: member.image,
                        memberID: member.memberID, size: AvatarSize.title)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(member.name).font(.body).growingLineLimit(1)
                        // This is what the others will read.
                        if member.displayName != member.name {
                            Text(member.displayName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .growingLineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if isMentioned {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, Space.lg)
                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(isFull && !isMentioned)
            .accessibilityHint("Mentions this member")
            .accessibilityAddTraits(isMentioned ? .isSelected : [])
            .accessibilityIdentifier("mention.\(member.id)")
        }
    }
#endif

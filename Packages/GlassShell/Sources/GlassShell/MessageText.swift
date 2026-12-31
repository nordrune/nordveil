// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// What someone wrote, with its formats. A tap uncovers hidden text, opens a link, or puts the
    /// command of a bot into the composer.
    struct MessageText: View {
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var contrast
        let model: ShellModel
        let text: String
        let spans: [MessageSpan]
        /// Our own ID in the group, to tell when it is us who is named.
        let ownMemberID: String?
        let hasCommands: Bool
        /// Only here, so it is covered again when the message leaves the screen.
        @State private var uncovered: Set<Int> = []

        /// Carries the place of a piece to `open`. It never leaves this view.
        private static let scheme = "span"

        var body: some View {
            Group {
                if spans.isEmpty {
                    Text(Links.attributed(text))
                } else if hasSpoiler {
                    formatted
                        .accessibilityLabel(spoken)
                        .accessibilityActions {
                            Button(uncovered.isEmpty ? "Show hidden text" : "Hide text again") {
                                uncovered = uncovered.isEmpty ? spoilers : []
                            }
                        }
                        .sensoryFeedback(.selection, trigger: uncovered)
                } else {
                    formatted
                }
            }
            // A group gives this to each branch, and a new branch sees no change.
            .onChange(of: spans, initial: true) { uncovered = [] }
        }

        private var formatted: some View {
            Text(
                spans.indices.reduce(into: AttributedString()) { $0 += piece(spans[$1], at: $1) }
            )
            .environment(\.openURL, OpenURLAction(handler: open))
        }

        private var spoilers: Set<Int> {
            Set(spans.indices.filter { spans[$0].format == .spoiler })
        }

        private var hasSpoiler: Bool { spans.contains { $0.format == .spoiler } }

        private var spoken: String {
            spans.indices.map {
                spans[$0].format == .spoiler && !uncovered.contains($0)
                    ? "hidden text" : spans[$0].text
            }.joined()
        }

        // MARK: Formats

        private func piece(_ span: MessageSpan, at index: Int) -> AttributedString {
            var piece = AttributedString(span.text)
            switch span.format {
            case nil: break
            case .bold: piece.inlinePresentationIntent = .stronglyEmphasized
            case .italic: piece.inlinePresentationIntent = .emphasized
            case .strikethrough: piece.strikethroughStyle = .single
            case .monospace:
                piece.inlinePresentationIntent = .code
                piece.backgroundColor = wash
            case .small:
                piece.font = Font.footnote
                piece.foregroundColor = Color.primary.opacity(detail)
            case .coloured(let ink): piece.foregroundColor = color(ink)
            case .spoiler:
                let isShown = uncovered.contains(index)
                // Covered text is not in the view at all, so nothing can read it out or copy it.
                if !isShown { piece = AttributedString(MessageSpan.cover) }
                piece.foregroundColor = Color.primary
                piece.backgroundColor = wash
                if isShown { piece.underlineStyle = Text.LineStyle(pattern: .dot) }
                piece.link = action(index)
            case .link(let address):
                markAsLink(&piece)
                piece.link = URL(string: address)
            case .connect:
                markAsLink(&piece)
                piece.link = action(index)
            case .command:
                guard hasCommands else { break }
                piece.inlinePresentationIntent = .code
                piece.foregroundColor = color(.link)
                piece.link = action(index)
            case .mention(let memberID):
                piece.inlinePresentationIntent = .stronglyEmphasized
                if memberID == ownMemberID {
                    piece.foregroundColor = color(.link)
                    piece.backgroundColor = wash
                }
            }
            return piece
        }

        private func markAsLink(_ piece: inout AttributedString) {
            piece.foregroundColor = color(.link)
            piece.underlineStyle = .single
        }

        private var wash: Color { .primary.opacity(GlassTint.text) }

        private var detail: Double {
            SurfaceTraits(
                isDark: colorScheme == .dark, hasIncreasedContrast: contrast == .increased
            ).detail
        }

        private func color(_ ink: TextInk) -> Color {
            let shade = ink.shade(isDark: colorScheme == .dark)
            return Color(.sRGB, red: shade.red, green: shade.green, blue: shade.blue)
        }

        // MARK: Taps

        private func action(_ index: Int) -> URL? { URL(string: "\(Self.scheme):\(index)") }

        private func open(_ url: URL) -> OpenURLAction.Result {
            guard url.scheme == Self.scheme else { return .systemAction }
            let place = Int(url.absoluteString.dropFirst(Self.scheme.count + 1))
            guard let place, spans.indices.contains(place) else { return .discarded }
            switch spans[place].format {
            case .spoiler: uncovered.formSymmetricDifference([place])
            case .connect(let link): Task { await model.openLink(link) }
            case .command(let command): model.fill(command)
            default: return .discarded
            }
            return .handled
        }
    }
#endif

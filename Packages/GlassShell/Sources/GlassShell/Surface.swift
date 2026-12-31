// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// What lies under the content. Each colour is chosen where it is drawn, so it follows the
    /// appearance, the contrast, and the transparency that the system asks for there.
    struct SurfaceStyle: ShapeStyle {
        fileprivate enum Role {
            case canvas
            case raised
            case ownBubble
            case detail
            case onTint
            case scrim
        }

        fileprivate let role: Role

        func resolve(in environment: EnvironmentValues) -> Color {
            let traits = SurfaceTraits(
                isDark: environment.colorScheme == .dark,
                hasIncreasedContrast: environment.colorSchemeContrast == .increased,
                reducesTransparency: environment.accessibilityReduceTransparency)
            return switch role {
            case .canvas: Color(white: traits.canvas)
            case .raised: Color(white: traits.raised)
            case .ownBubble: Color.accentColor.opacity(traits.ownBubble)
            case .detail: Color.primary.opacity(traits.detail)
            case .onTint: traits.isDark ? .black : .white
            case .scrim: .black.opacity(traits.scrim)
            }
        }
    }

    extension ShapeStyle where Self == SurfaceStyle {
        /// Behind everything: true black in Dark Mode, and white in Light Mode.
        static var canvas: SurfaceStyle { SurfaceStyle(role: .canvas) }
        /// Bubbles of others, cards, and fields.
        static var raised: SurfaceStyle { SurfaceStyle(role: .raised) }
        static var ownBubble: SurfaceStyle { SurfaceStyle(role: .ownBubble) }
        /// Small text in a bubble.
        static var detail: SurfaceStyle { SurfaceStyle(role: .detail) }
        /// Text on a badge in the accent colour.
        static var onTint: SurfaceStyle { SurfaceStyle(role: .onTint) }
        /// Behind white symbols over a picture.
        static var scrim: SurfaceStyle { SurfaceStyle(role: .scrim) }
    }

    /// Fills the screen, also beyond the safe area.
    struct CanvasFill: View {
        var body: some View {
            Rectangle().fill(.canvas).ignoresSafeArea()
        }
    }

    extension View {
        /// A card or field. One with dark content needs an edge on true black.
        func raisedSurface(in shape: some InsettableShape, hasEdge: Bool = false) -> some View {
            background(.raised, in: shape)
                .modifier(ContrastBorder(shape: shape, isAlwaysShown: hasEdge))
        }

        @ViewBuilder
        func bubbleSurface(isOutgoing: Bool) -> some View {
            let shape = RoundedRectangle(cornerRadius: Radius.card)
            if isOutgoing {
                background(.ownBubble, in: shape).modifier(ContrastBorder(shape: shape))
            } else {
                raisedSurface(in: shape)
            }
        }

        /// White on a dark ground, in both appearances, because a picture is below.
        func scrimSurface(in shape: some InsettableShape) -> some View {
            foregroundStyle(.white).background(.scrim, in: shape)
        }

        /// Tells a choice from the others where only its tint does.
        func choiceBorder(_ isChosen: Bool, in shape: some InsettableShape) -> some View {
            modifier(ChoiceBorder(isChosen: isChosen, shape: shape))
        }
    }

    private struct ContrastBorder<Outline: InsettableShape>: ViewModifier {
        @Environment(\.colorSchemeContrast) private var contrast
        let shape: Outline
        var isAlwaysShown = false

        func body(content: Content) -> some View {
            content.overlay {
                if contrast == .increased || isAlwaysShown {
                    shape.strokeBorder(line, lineWidth: Stroke.border)
                        .allowsHitTesting(false)
                }
            }
        }

        private var line: AnyShapeStyle {
            contrast == .increased ? AnyShapeStyle(.secondary) : AnyShapeStyle(.separator)
        }
    }

    private struct ChoiceBorder<Outline: InsettableShape>: ViewModifier {
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.accessibilityDifferentiateWithoutColor) private var needsShapes
        let isChosen: Bool
        let shape: Outline

        func body(content: Content) -> some View {
            content.overlay {
                if isChosen, needsShapes || contrast == .increased {
                    shape.strokeBorder(.primary, lineWidth: Stroke.border)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    // MARK: Status

    extension StatusMark {
        fileprivate var style: AnyShapeStyle {
            switch self {
            case .good: AnyShapeStyle(.green)
            case .waiting: AnyShapeStyle(.orange)
            case .failed: AnyShapeStyle(.red)
            case .idle: AnyShapeStyle(.secondary)
            }
        }
    }

    /// Beside a text or value that says the same.
    struct StatusSymbol: View {
        let mark: StatusMark

        var body: some View {
            Image(systemName: mark.symbol)
                .font(.caption)
                .foregroundStyle(mark.style)
                .accessibilityHidden(true)
        }
    }

    // MARK: Text size and touch

    extension View {
        /// More lines at accessibility sizes, where a name has its row for itself.
        func growingLineLimit(_ lines: Int) -> some View {
            modifier(GrowingLineLimit(lines: lines))
        }

        /// A capsule would cut the corners of a title with several lines.
        func wrappingButtonShape() -> some View { modifier(WrappingButtonShape()) }

        /// For symbols in a circle that cannot grow. They stop where they would leave it.
        func fixedSymbol() -> some View {
            dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }

        /// For the buttons of bars, which stay small. A long press shows them large.
        func barButton() -> some View {
            fixedSymbol().accessibilityShowsLargeContentViewer()
        }

        /// Answers touches in at least 44 by 44 points, and takes no more room for it.
        func touchTarget() -> some View { contentShape(TouchArea()) }
    }

    /// The title of a button. It takes more lines where the text is large.
    struct WrappingTitle: View {
        let title: String

        var body: some View {
            Text(title)
                .lineLimit(nil)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private struct WrappingButtonShape: ViewModifier {
        @Environment(\.dynamicTypeSize) private var textSize

        func body(content: Content) -> some View {
            content.buttonBorderShape(
                textSize.isAccessibilitySize ? .roundedRectangle(radius: Radius.card) : .capsule)
        }
    }

    private struct GrowingLineLimit: ViewModifier {
        @Environment(\.dynamicTypeSize) private var textSize
        let lines: Int

        func body(content: Content) -> some View {
            content.lineLimit(
                TextLines.limit(lines, isAccessibilitySize: textSize.isAccessibilitySize))
        }
    }

    private struct TouchArea: Shape {
        func path(in rect: CGRect) -> Path { Path(TouchTarget.rect(around: rect)) }
    }

    /// Side by side, and one below the other at accessibility sizes.
    struct ReflowingStack<Content: View>: View {
        @Environment(\.dynamicTypeSize) private var textSize
        var spacing = Space.sm
        @ViewBuilder let content: Content

        var body: some View {
            let layout =
                textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
                : AnyLayout(HStackLayout(spacing: spacing))
            layout { content }
        }
    }

    /// Side by side where that fits, and otherwise one below the other.
    struct FittingStack<Content: View>: View {
        var spacing = Space.md
        @ViewBuilder let content: Content

        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: spacing) { content }
                VStack(spacing: spacing) { content }
            }
        }
    }
#endif

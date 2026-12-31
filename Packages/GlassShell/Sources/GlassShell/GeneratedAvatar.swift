// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import GlassCore
    import SwiftUI

    /// A member of a group: their photo, or else the drawing that the user chose.
    struct MemberAvatar: View {
        let model: ShellModel
        let name: String
        let image: ProfileImage?
        let memberID: String?
        var size = Space.control

        var body: some View {
            Avatar(
                model: model, name: name, image: image,
                standIn: .drawing(AvatarSeed(memberID: memberID, name: name)), size: size)
        }
    }

    /// The same colours belong to a seed in every style.
    struct GeneratedAvatar: View {
        /// Height of the letters as a part of the circle, which does not grow with the text size.
        static let letters = 0.4

        let style: FallbackAvatar
        let seed: AvatarSeed
        let name: String
        let size: CGFloat

        var body: some View {
            let palette = Palette.all[seed.pick(0, of: Palette.all.count)]
            Group {
                if style == .initials {
                    Text(verbatim: AvatarStandIn.initials(of: name))
                        .font(.system(size: size * Self.letters, weight: .semibold))
                        .foregroundStyle(palette.main)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(palette.back)
                } else {
                    drawing(palette)
                }
            }
            .frame(width: size, height: size)
            .clipShape(.circle)
            .accessibilityHidden(true)
            .privacySensitive()
        }

        private func drawing(_ palette: Palette) -> some View {
            Canvas { context, canvas in
                context.fill(Path(CGRect(origin: .zero, size: canvas)), with: .color(palette.back))
                switch style {
                case .initials: break
                case .geometricFace: drawFace(context, canvas.width, palette)
                case .pixelFace: drawPixelFace(context, canvas.width, palette)
                case .pixelIdenticon: drawIdenticon(context, canvas.width, palette)
                }
            }
        }

        /// All measures are parts of the width, so it looks the same at every size.
        private func drawFace(_ canvas: GraphicsContext, _ width: CGFloat, _ palette: Palette) {
            var context = canvas
            context.scaleBy(x: width, y: width)
            context.translateBy(x: 0.5, y: 0.5)
            let turn = Angle.degrees(Double(seed.pick(1, of: 41) - 20))
            var head = context
            head.translateBy(x: offset(2, 0.1), y: 0.1 + offset(3, 0.05))
            head.rotate(by: turn)
            let corner = [0.5, 0.36, 0.28][seed.pick(4, of: 3)] * 0.84
            head.fill(
                Path(
                    roundedRect: CGRect(x: -0.42, y: -0.42, width: 0.84, height: 0.84),
                    cornerRadius: corner),
                with: .color(palette.main))

            var features = context
            features.translateBy(x: offset(5, 0.06), y: 0.06 + offset(6, 0.04))
            features.rotate(by: turn / 2)
            let gap = 0.12 + CGFloat(seed.pick(7, of: 4)) * 0.015
            for x in [-gap, gap] {
                features.fill(
                    Path(ellipseIn: CGRect(x: x - 0.04, y: -0.12, width: 0.08, height: 0.11)),
                    with: .color(Palette.ink))
            }
            let reach = 0.09 + CGFloat(seed.pick(8, of: 3)) * 0.02
            var mouth = Path()
            mouth.move(to: CGPoint(x: -reach, y: 0.08))
            mouth.addQuadCurve(
                to: CGPoint(x: reach, y: 0.08), control: CGPoint(x: 0, y: 0.08 + reach * 1.7))
            if seed.pick(9, of: 2) == 0 {
                mouth.closeSubpath()
                features.fill(mouth, with: .color(Palette.ink))
            } else {
                features.stroke(
                    mouth, with: .color(Palette.ink), style: .init(lineWidth: 0.05, lineCap: .round)
                )
            }
        }

        /// From `-reach` to `reach`.
        private func offset(_ slot: Int, _ reach: CGFloat) -> CGFloat {
            (CGFloat(seed.pick(slot, of: 21)) / 10 - 1) * reach
        }

        private func drawPixelFace(
            _ context: GraphicsContext, _ width: CGFloat, _ palette: Palette
        ) {
            let skin = Palette.skins[seed.pick(14, of: Palette.skins.count)]
            draw(seed.face, in: context, width, side: width * 0.92) { pixel in
                switch pixel {
                case .empty: nil
                case .hair: palette.main
                case .skin: skin
                case .eye: Palette.ink
                case .blush: Palette.blush
                case .mouth: Palette.mouth
                }
            }
        }

        private func drawIdenticon(
            _ context: GraphicsContext, _ width: CGFloat, _ palette: Palette
        ) {
            draw(seed.identicon, in: context, width, side: width * 0.66) { $0 ? palette.main : nil }
        }

        /// One path for each colour, because single squares would leave seams between them.
        private func draw<Pixel>(
            _ rows: [[Pixel]], in context: GraphicsContext, _ width: CGFloat, side: CGFloat,
            color: (Pixel) -> Color?
        ) {
            let start = (width - side) / 2
            let step = side / CGFloat(rows.count)
            var paths: [Color: Path] = [:]
            for (y, row) in rows.enumerated() {
                for (x, pixel) in row.enumerated() {
                    guard let color = color(pixel) else { continue }
                    paths[color, default: Path()].addRect(
                        CGRect(
                            x: start + CGFloat(x) * step, y: start + CGFloat(y) * step, width: step,
                            height: step))
                }
            }
            for (color, path) in paths { context.fill(path, with: .color(color)) }
        }
    }

    /// Muted colours that stay calm on black. `back` is a dark shade of `main`.
    private struct Palette {
        let main: Color
        let back: Color

        private init(_ red: Double, _ green: Double, _ blue: Double) {
            main = Color(red: red, green: green, blue: blue)
            back = Color(red: red * 0.32, green: green * 0.32, blue: blue * 0.36)
        }

        static let all = [
            Palette(0.54, 0.68, 0.80), Palette(0.58, 0.72, 0.60), Palette(0.80, 0.66, 0.50),
            Palette(0.78, 0.56, 0.54), Palette(0.68, 0.60, 0.80), Palette(0.50, 0.72, 0.72),
            Palette(0.80, 0.74, 0.52), Palette(0.78, 0.60, 0.70), Palette(0.62, 0.66, 0.74),
            Palette(0.68, 0.74, 0.50),
        ]
        static let skins = [
            Color(red: 0.90, green: 0.78, blue: 0.68), Color(red: 0.80, green: 0.64, blue: 0.51),
            Color(red: 0.62, green: 0.46, blue: 0.36), Color(red: 0.44, green: 0.32, blue: 0.26),
        ]
        static let ink = Color(red: 0.08, green: 0.08, blue: 0.10)
        static let blush = Color(red: 0.82, green: 0.50, blue: 0.48)
        static let mouth = Color(red: 0.60, green: 0.26, blue: 0.28)
    }
#endif

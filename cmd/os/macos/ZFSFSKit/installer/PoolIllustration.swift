// SPDX-License-Identifier: CDDL-1.0

import SwiftUI

struct InstallerPalette {
    let dark: Bool

    var background: Color { Color(hex: dark ? 0x171A23 : 0xF9FAFD) }
    var sidebar: Color { Color(hex: dark ? 0x11141D : 0xEFF2F9) }
    var surface: Color { Color(hex: dark ? 0x1D222E : 0xFFFFFF) }
    var rule: Color { Color(hex: dark ? 0x30374A : 0xE0E5EF) }
    var accent: Color { Color(hex: dark ? 0xB2BFFF : 0x4255C4) }
    var selection: Color { Color(hex: dark ? 0x283353 : 0xE0E7FC) }
    var warning: Color { Color(hex: dark ? 0xF5C678 : 0x946028) }
    var warningSurface: Color { Color(hex: dark ? 0x29251F : 0xFFF9EE) }
}

struct ZFSPoolMark: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        shape
            .fill(.linearGradient(
                colors: [Color(hex: 0x7388F6), Color(hex: 0x4148B3)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ))
            .overlay {
                Grid(horizontalSpacing: 2.5, verticalSpacing: 2.5) {
                    GridRow {
                        tile.opacity(0.90)
                        tile.opacity(0.72)
                    }
                    GridRow {
                        tile.opacity(0.72)
                        tile.opacity(0.96)
                    }
                }
                .rotationEffect(.degrees(-11))
            }
            .overlay { shape.strokeBorder(.white.opacity(0.27)) }
    }

    private var tile: some View {
        RoundedRectangle(cornerRadius: 1.8)
            .fill(Color(hex: 0xEDF1FF))
            .frame(width: 7, height: 7)
    }
}

struct ZFSPoolStage: View {
    var body: some View {
        Rectangle()
            .fill(.linearGradient(
                colors: [Color(hex: 0x111833), Color(hex: 0x1B234D), Color(hex: 0x2A2958)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ))
            .overlay {
                Rectangle().fill(.radialGradient(
                    colors: [Color(hex: 0x5874EE).opacity(0.46), .clear],
                    center: UnitPoint(x: 0.78, y: 0.55),
                    startRadius: 12,
                    endRadius: 215
                ))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 19).strokeBorder(.white.opacity(0.12))
            }
    }
}

struct ZFSPoolIllustration: View {
    private let mint = Color(hex: 0x82F0DA)

    var body: some View {
        Canvas { context, size in
            var context = context
            let scale = min(size.width / 310, size.height / 248)
            context.translateBy(x: (size.width - 310 * scale) / 2, y: (size.height - 248 * scale) / 2)
            context.scaleBy(x: scale, y: scale)

            let tray = CGRect(x: 0, y: 0, width: 180, height: 145)
            let trace = tray.insetBy(dx: -10, dy: -10)
            context.stroke(surface(trace, z: -16, radius: 11), with: .color(Color(hex: 0x97A9FE).opacity(0.40)),
                           style: StrokeStyle(lineWidth: 0.8, dash: [2, 4]))

            let shadow = Path(ellipseIn: CGRect(x: 26, y: 119, width: 255, height: 106))
            var shadowContext = context
            shadowContext.addFilter(.blur(radius: 14))
            shadowContext.fill(shadow, with: .color(Color(hex: 0x0B1130).opacity(0.86)))

            block(tray, top: 0, depth: 11, radius: 9, light: Color(hex: 0x5466A9), dark: Color(hex: 0x293867), context: context)
            context.stroke(surface(tray.insetBy(dx: 4, dy: 4), z: 0.2, radius: 6),
                           with: .color(Color(hex: 0xA3B5FA).opacity(0.46)), lineWidth: 0.65)

            let connections = Path { path in
                path.move(to: projection(89, 11, 0.5))
                path.addLine(to: projection(89, 134, 0.5))
                path.move(to: projection(10, 72, 0.5))
                path.addLine(to: projection(171, 72, 0.5))
            }
            context.stroke(connections, with: .color(mint.opacity(0.58)), lineWidth: 1)
            let connectionLight = surface(CGRect(x: 85, y: 69, width: 8, height: 6), z: 0.7, radius: 2)
            context.fill(connectionLight, with: .color(mint))

            drive(CGRect(x: 14, y: 12, width: 68, height: 52), light: 0xDCE7FF, shade: 0x8FA6EA, context: context)
            drive(CGRect(x: 97, y: 12, width: 68, height: 52), light: 0xC8D5FA, shade: 0x8097D9, context: context)
            drive(CGRect(x: 14, y: 81, width: 68, height: 52), light: 0xCBD9FF, shade: 0x839BE1, context: context)
            drive(CGRect(x: 97, y: 81, width: 68, height: 52), light: 0xD2DEFF, shade: 0x93ADEE, context: context)

            spark(at: CGPoint(x: 54, y: 61), radius: 5, opacity: 0.55, context: context)
            spark(at: CGPoint(x: 260, y: 72), radius: 7, opacity: 0.64, context: context)
            spark(at: CGPoint(x: 280, y: 171), radius: 4, opacity: 0.50, context: context)
            spark(at: CGPoint(x: 62, y: 202), radius: 4, opacity: 0.43, context: context)
        }
    }

    private func projection(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CGPoint {
        CGPoint(x: 129 + x * 0.89 - y * 0.79, y: 57 + x * 0.39 + y * 0.44 - z)
    }

    private func surface(_ rect: CGRect, z: CGFloat, radius: CGFloat) -> Path {
        let transform = CGAffineTransform(a: 0.89, b: 0.39, c: -0.79, d: 0.44, tx: 129, ty: 57 - z)
        return Path(roundedRect: rect, cornerRadius: radius).applying(transform)
    }

    private func block(_ rect: CGRect, top: CGFloat, depth: Int, radius: CGFloat, light: Color, dark: Color,
                       context: GraphicsContext) {
        for offset in (1...depth).reversed() {
            let lower = surface(rect, z: top - CGFloat(offset), radius: radius)
            context.fill(lower, with: .color(dark))
        }
        let outline = surface(rect, z: top, radius: radius)
        let bounds = outline.boundingRect
        context.fill(outline, with: .linearGradient(
            Gradient(colors: [light, dark]),
            startPoint: CGPoint(x: bounds.minX, y: bounds.minY),
            endPoint: CGPoint(x: bounds.maxX, y: bounds.maxY)
        ))
        context.stroke(outline, with: .color(light.opacity(0.88)), lineWidth: 0.75)
    }

    private func drive(_ bezel: CGRect, light: UInt32, shade: UInt32, context: GraphicsContext) {
        let top: CGFloat = 17
        let casting = surface(bezel.offsetBy(dx: 2, dy: 3).insetBy(dx: -1, dy: -1), z: 0.1, radius: 6)
        var shadeContext = context
        shadeContext.addFilter(.blur(radius: 3))
        shadeContext.fill(casting, with: .color(Color(hex: 0x111C4B).opacity(0.87)))

        block(bezel, top: top, depth: 13, radius: 6, light: Color(hex: light), dark: Color(hex: 0x304779), context: context)

        let lid = surface(bezel.insetBy(dx: 2, dy: 2), z: top + 0.2, radius: 5)
        let bounds = lid.boundingRect
        context.fill(lid, with: .linearGradient(
            Gradient(colors: [Color(hex: light), Color(hex: shade)]),
            startPoint: CGPoint(x: bounds.minX, y: bounds.minY),
            endPoint: CGPoint(x: bounds.maxX, y: bounds.maxY)
        ))

        let transform = CGAffineTransform(a: 0.89, b: 0.39, c: -0.79, d: 0.44, tx: 129, ty: 57 - top - 0.5)
        let platter = Path(ellipseIn: CGRect(x: bezel.midX - 12, y: bezel.midY - 12, width: 24, height: 24)).applying(transform)
        let spindle = Path(ellipseIn: CGRect(x: bezel.midX - 3, y: bezel.midY - 3, width: 6, height: 6)).applying(transform)
        context.stroke(platter, with: .color(Color(hex: 0x4058A0).opacity(0.72)), lineWidth: 1.15)
        context.fill(spindle, with: .color(Color(hex: 0x4058A0).opacity(0.76)))

        let seam = Path { path in
            path.move(to: projection(bezel.minX + 6, bezel.maxY, top - 3))
            path.addLine(to: projection(bezel.maxX - 6, bezel.maxY, top - 3))
        }
        context.stroke(seam, with: .color(Color(hex: 0xA8BEF5).opacity(0.56)), lineWidth: 0.65)

        let led = projection(bezel.maxX - 9, bezel.maxY, top - 8)
        context.fill(Path(ellipseIn: CGRect(x: led.x - 1.6, y: led.y - 1.3, width: 3.2, height: 2.6)),
                     with: .color(mint))
    }

    private func spark(at point: CGPoint, radius: CGFloat, opacity: Double, context: GraphicsContext) {
        let path = Path { path in
            path.move(to: CGPoint(x: point.x - radius, y: point.y))
            path.addLine(to: CGPoint(x: point.x + radius, y: point.y))
            path.move(to: CGPoint(x: point.x, y: point.y - radius))
            path.addLine(to: CGPoint(x: point.x, y: point.y + radius))
        }
        context.stroke(path, with: .color(Color(hex: 0xB1C1FF).opacity(opacity)), lineWidth: 0.8)
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

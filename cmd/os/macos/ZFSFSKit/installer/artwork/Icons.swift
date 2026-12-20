// SPDX-License-Identifier: CDDL-1.0
// Standalone build tool. Draw at the resolution of each icon representation.
import AppKit

func color(_ rgb: Int, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255,
            green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

func rounded(_ rect: CGRect, _ r: CGFloat, _ top: Int, _ bottom: Int) {
    let path = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
    NSGradient(starting: color(top), ending: color(bottom))!.draw(in: path, angle: -90)
}

func draw(_ pixels: Int, installer: Bool) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                  bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    ctx.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    func shade(_ radius: CGFloat, _ y: CGFloat) {
        let shadow = NSShadow()
        shadow.shadowOffset = .init(width: 0, height: y)
        shadow.shadowBlurRadius = radius
        shadow.shadowColor = color(0x030525, alpha: 0.34)
        shadow.set()
    }
    NSGraphicsContext.saveGraphicsState()
    shade(29, -17)
    rounded(CGRect(x: 87, y: 87, width: 850, height: 850), 194, 0x7d8fff, 0x20246b)
    NSGraphicsContext.restoreGraphicsState()
    rounded(CGRect(x: 96, y: 96, width: 832, height: 832), 187, 0x5367df, 0x111638)
    let factor: CGFloat = pixels <= 32 ? 1.12 : 1
    NSGraphicsContext.saveGraphicsState()
    ctx.cgContext.translateBy(x: 512, y: 496)
    ctx.cgContext.scaleBy(x: factor, y: factor)
    // Two pairs of brushed-metal drives, each with a recessed status lamp.
    for y in [CGFloat(36), -259] {
        for x in [CGFloat(-319), 21] {
            NSGraphicsContext.saveGraphicsState()
            shade(23, -15)
            rounded(CGRect(x: x, y: y, width: 298, height: 246), 54, 0x7487cc, 0x101539)
            NSGraphicsContext.restoreGraphicsState()
            rounded(CGRect(x: x, y: y+11, width: 298, height: 232), 49, 0x8c9feb, 0x3c4685)
            rounded(CGRect(x: x, y: y+70, width: 298, height: 184), 49, 0xffffff, 0xb4c5f7)
            rounded(CGRect(x: x+7, y: y+79, width: 284, height: 168), 42, 0xf3f8ff, 0xcedbff)
            rounded(CGRect(x: x+38, y: y+32, width: 138, height: 16), 8, 0x1a2450, 0x202354)
            rounded(CGRect(x: x+226, y: y+26, width: 30, height: 30), 15, 0xcaffef, 0x3dfac6)
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    if installer {
        NSGraphicsContext.saveGraphicsState()
        shade(18, -9)
        rounded(CGRect(x: 595, y: 68, width: 354, height: 354),177,0xbcfff0,0x27baa0)
        NSGraphicsContext.restoreGraphicsState()
        rounded(CGRect(x: 605, y: 78, width: 334, height: 334),167,0x81ffdf,0x24d4b8)
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: 772, y: 342))
        arrow.line(to: NSPoint(x: 772, y: 159))
        arrow.move(to: NSPoint(x: 691, y: 236))
        arrow.line(to: NSPoint(x: 772, y: 155))
        arrow.line(to: NSPoint(x: 853, y: 236))
        arrow.lineWidth = 45
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        color(0x122547).setStroke()
        arrow.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for title in ["OpenZFS", "Installer"] {
    let folder = directory.appendingPathComponent(title+".iconset")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    for size in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let suffix = scale == 1 ? "" : "@2x"
            let image = draw(size*scale, installer: title=="Installer")
            try image.write(to: folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
        }
    }
}

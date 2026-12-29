// Draws Resources/AppIcon.icns. Run from the project folder: swift scripts/make-icon.swift
import AppKit

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

/// Drawn on a 1024-point canvas, with the standard macOS margin around the tile.
func draw() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: color(0x1B2A49), ending: color(0x35558A))!.draw(in: tile, angle: 90)

    let glass = NSBezierPath() // two bulbs meeting at a narrow neck
    glass.move(to: NSPoint(x: 342, y: 740))
    glass.line(to: NSPoint(x: 682, y: 740))
    glass.curve(to: NSPoint(x: 532, y: 512), controlPoint1: NSPoint(x: 682, y: 610), controlPoint2: NSPoint(x: 532, y: 590))
    glass.curve(to: NSPoint(x: 682, y: 284), controlPoint1: NSPoint(x: 532, y: 434), controlPoint2: NSPoint(x: 682, y: 414))
    glass.line(to: NSPoint(x: 342, y: 284))
    glass.curve(to: NSPoint(x: 492, y: 512), controlPoint1: NSPoint(x: 342, y: 414), controlPoint2: NSPoint(x: 492, y: 434))
    glass.curve(to: NSPoint(x: 342, y: 740), controlPoint1: NSPoint(x: 492, y: 590), controlPoint2: NSPoint(x: 342, y: 610))
    glass.close()
    color(0xEAF1FB).setFill()
    glass.fill()

    NSGraphicsContext.saveGraphicsState()
    glass.addClip()
    color(0xF5A623).setFill()
    NSRect(x: 300, y: 512, width: 424, height: 130).fill() // a little left on top
    NSRect(x: 505, y: 300, width: 14, height: 220).fill()
    let pile = NSBezierPath()
    pile.move(to: NSPoint(x: 320, y: 284))
    pile.curve(to: NSPoint(x: 704, y: 284), controlPoint1: NSPoint(x: 430, y: 480), controlPoint2: NSPoint(x: 594, y: 480))
    pile.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSColor.white.setFill()
    for y in [732.0, 236.0] {
        NSBezierPath(roundedRect: NSRect(x: 292, y: y, width: 440, height: 56), xRadius: 28, yRadius: 28).fill()
    }
}

let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw()
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try tool.run()
tool.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)

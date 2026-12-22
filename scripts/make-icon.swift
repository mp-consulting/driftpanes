// Renders the app icons: a window drifting out of a remote screen (client), or still in its place (agent).
// Usage: swift scripts/make-icon.swift client|agent <output.icns | output.png>
import AppKit

let isAgent = CommandLine.arguments[1] == "agent"
let output = URL(fileURLWithPath: CommandLine.arguments[2])

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius) }

func withShadow(_ color: NSColor, blur: CGFloat, y: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: y)
    shadow.set()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

/// Drawn on a 1024 grid, origin bottom-left.
func drawIcon(pixels: Int) {
    let scale = CGFloat(pixels) / 1024
    // Fine lines vanish at menu and list sizes: thicken them there.
    let isSmall = pixels <= 64
    let transform = NSAffineTransform()
    transform.scale(by: scale)
    transform.concat()

    // macOS icon grid: the shape sits inside an 824 square.
    let body = rounded(NSRect(x: 100, y: 100, width: 824, height: 824), 185)
    withShadow(.black.withAlphaComponent(0.28), blur: 24 * scale, y: -10 * scale) { color(0x0B3B3C).setFill(); body.fill() }
    let colors = isAgent ? [color(0x47565C), color(0x1C262B)] : [color(0x1B9C8C), color(0x07393F)]
    NSGradient(colors: colors)!.draw(in: body, angle: -90)

    // The remote screen.
    let screen = isAgent ? NSRect(x: 190, y: 262, width: 644, height: 500) : NSRect(x: 190, y: 230, width: 520, height: 420)
    color(0x001417, 0.34).setFill()
    rounded(screen, 56).fill()
    color(0xD8FFF6, 0.55).setStroke()
    let border = rounded(screen.insetBy(dx: 9, dy: 9), 48)
    border.lineWidth = isSmall ? 34 : 18
    border.stroke()

    let window = isAgent
        ? NSRect(x: 302, y: 356, width: 420, height: 312)
        : NSRect(x: 388, y: 432, width: 444, height: 344)
    if !isAgent, !isSmall {
        // The slot the window left behind.
        let slot = rounded(NSRect(x: 262, y: 302, width: 330, height: 252), 34)
        slot.lineWidth = 12
        slot.setLineDash([34, 26], count: 2, phase: 0)
        color(0xD8FFF6, 0.42).setStroke()
        slot.stroke()
    }

    let shape = rounded(window, 48)
    withShadow(color(0x00181B, isAgent ? 0.35 : 0.6), blur: (isAgent ? 24 : 70) * scale, y: (isAgent ? -8 : -30) * scale) {
        color(0xF7FBF9).setFill()
        shape.fill()
    }
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    let bar = NSRect(x: window.minX, y: window.maxY - 88, width: window.width, height: 88)
    color(isAgent ? 0xB9C6C9 : 0xFFB84D).setFill()
    bar.fill()
    NSGraphicsContext.restoreGraphicsState()
    if !isSmall {
        color(isAgent ? 0x5B6A70 : 0x9A5B00, 0.75).setFill()
        for index in 0..<3 {
            NSBezierPath(ovalIn: NSRect(x: bar.minX + 36 + CGFloat(index) * 48, y: bar.midY - 14, width: 28, height: 28)).fill()
        }
    }
}

func render(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    drawIcon(pixels: pixels)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

if output.pathExtension == "png" {
    try render(512).write(to: output)
    exit(0)
}
let iconset = FileManager.default.temporaryDirectory.appending(path: "Driftpanes-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try render(size).write(to: iconset.appending(path: "icon_\(size)x\(size).png"))
    try render(size * 2).write(to: iconset.appending(path: "icon_\(size)x\(size)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
exit(iconutil.terminationStatus)

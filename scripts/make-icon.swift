// Draws the app icon, a folder and its shadows: make-icon.swift output.iconset
import AppKit

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

func folder(x: CGFloat, y: CGFloat) -> NSBezierPath {
    let frame = NSRect(x: x, y: y, width: 432, height: 330), radius: CGFloat = 46, tabHeight: CGFloat = 62
    let tabEnd = frame.minX + frame.width * 0.4, top = frame.maxY - tabHeight
    let path = NSBezierPath()
    path.move(to: NSPoint(x: frame.minX, y: frame.minY + radius))
    path.appendArc(
        from: NSPoint(x: frame.minX, y: frame.maxY),
        to: NSPoint(x: tabEnd, y: frame.maxY),
        radius: radius
    )
    path.curve(
        to: NSPoint(x: tabEnd + 74, y: top),
        controlPoint1: NSPoint(x: tabEnd + 36, y: frame.maxY),
        controlPoint2: NSPoint(x: tabEnd + 38, y: top)
    )
    path.appendArc(from: NSPoint(x: frame.maxX, y: top), to: NSPoint(x: frame.maxX, y: frame.minY), radius: radius)
    path.appendArc(
        from: NSPoint(x: frame.maxX, y: frame.minY),
        to: NSPoint(x: frame.minX, y: frame.minY),
        radius: radius
    )
    path.appendArc(
        from: NSPoint(x: frame.minX, y: frame.minY),
        to: NSPoint(x: frame.minX, y: frame.maxY),
        radius: radius
    )
    path.close()
    return path
}

/// Draws on a canvas of 1024 × 1024.
func draw() {
    let tile = NSBezierPath(
        roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
        xRadius: 186,
        yRadius: 186
    )
    NSGradient(starting: color(0.17, 0.21, 0.29), ending: color(0.08, 0.10, 0.15))?.draw(in: tile, angle: -90)

    for (offset, alpha) in [(128.0, 0.20), (64.0, 0.45)] {
        color(0.36, 0.70, 1, alpha).setFill()
        folder(x: 232 + offset, y: 300 + offset).fill()
    }
    let front = folder(x: 232, y: 300)
    color(0.10, 0.13, 0.19).setStroke()
    front.lineWidth = 30
    front.stroke()
    NSGradient(starting: color(0.56, 0.84, 1), ending: color(0.16, 0.52, 0.98))?.draw(in: front, angle: -90)
}

let output = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        guard
            let image = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixels,
                pixelsHigh: pixels,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ),
            let context = NSGraphicsContext(bitmapImageRep: image)
        else { fatalError("Couldn't create the image") }
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw()
        guard let png = image.representation(using: .png, properties: [:]) else {
            fatalError("Couldn't save the image")
        }
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
    }
}

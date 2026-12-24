// Draws the installer window's background: make-dmg-background.swift normal.png retina.png
import AppKit

let size = NSSize(width: 640, height: 400)

func draw() {
    let gradient = NSGradient(
        starting: NSColor(srgbRed: 0.98, green: 0.985, blue: 1, alpha: 1),
        ending: NSColor(srgbRed: 0.88, green: 0.91, blue: 0.96, alpha: 1)
    )
    gradient?.draw(in: NSRect(origin: .zero, size: size), angle: -90)

    let ink = NSColor(srgbRed: 0.10, green: 0.13, blue: 0.19, alpha: 1)
    let centered = NSMutableParagraphStyle()
    centered.alignment = .center
    func write(_ text: String, y: CGFloat, font: NSFont, alpha: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: ink.withAlphaComponent(alpha), .paragraphStyle: centered,
        ]
        text.draw(in: NSRect(x: 0, y: y, width: size.width, height: 34), withAttributes: attributes)
    }
    write("Install Umbrafold", y: 330, font: .systemFont(ofSize: 24, weight: .semibold), alpha: 1)
    write("Drag the app to the Applications folder", y: 294, font: .systemFont(ofSize: 13), alpha: 0.6)

    // A dashed arrow, from the app to the folder.
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 272, y: 190))
    arrow.line(to: NSPoint(x: 349, y: 190))
    arrow.setLineDash([9, 8], count: 2, phase: 0)
    let head = NSBezierPath()
    head.move(to: NSPoint(x: 356, y: 202))
    head.line(to: NSPoint(x: 369, y: 190))
    head.line(to: NSPoint(x: 356, y: 178))
    ink.withAlphaComponent(0.45).setStroke()
    for path in [arrow, head] {
        path.lineWidth = 3.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }
}

for (scale, path) in zip([1, 2], CommandLine.arguments.dropFirst()) {
    guard
        let image = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width) * scale,
            pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
    else { fatalError("Couldn't create the image") }
    image.size = size
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    draw()
    guard let png = image.representation(using: .png, properties: [:]) else { fatalError("Couldn't save the image") }
    try png.write(to: URL(fileURLWithPath: path))
}

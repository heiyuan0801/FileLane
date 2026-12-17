import AppKit

// All positions use the same point coordinates as the Finder window in dmg.py.
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
// Finder may keep both the path and status bars visible. Leave the bottom clear.
let canvas = NSRect(x: 0, y: 0, width: 660, height: 400)

func label(_ text: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color
    ]
    let title = NSAttributedString(string: text, attributes: attributes)
    title.draw(at: NSPoint(x: (canvas.width - title.size().width) / 2,
                           y: canvas.height - y - title.size().height / 2))
}

func render() {
    let ink = NSColor(srgbRed: 0.07, green: 0.15, blue: 0.32, alpha: 1)
    let sky = NSColor(srgbRed: 0.87, green: 0.96, blue: 1, alpha: 1)
    let lilac = NSColor(srgbRed: 0.90, green: 0.92, blue: 1, alpha: 1)
    NSGradient(colors: [sky, .white, lilac])!.draw(in: canvas, angle: -34)
    label("FileLane", y: 39, size: 26, weight: .bold, color: ink)

    // A gentle bend echoes the lane on the folder icon.
    let arrow = NSBezierPath()
    let center = canvas.height - 134
    arrow.move(to: NSPoint(x: 269, y: center - 15))
    arrow.curve(to: NSPoint(x: 390, y: center + 15),
                controlPoint1: NSPoint(x: 332, y: center - 15),
                controlPoint2: NSPoint(x: 326, y: center + 15))
    arrow.move(to: NSPoint(x: 375, y: center + 30))
    arrow.line(to: NSPoint(x: 390, y: center + 15))
    arrow.line(to: NSPoint(x: 375, y: center))
    arrow.lineWidth = 6
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    NSColor(srgbRed: 0.08, green: 0.46, blue: 0.91, alpha: 1).setStroke()
    arrow.stroke()

    label("将 FileLane 拖入「应用程序」", y: 264, size: 16, weight: .medium, color: ink)
    label("Drag FileLane to Applications", y: 289, size: 14, weight: .regular,
          color: ink.withAlphaComponent(0.72))
}

for scale in [1, 2] {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width) * scale,
                                 pixelsHigh: Int(canvas.height) * scale, bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    image.size = canvas.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    render()
    NSGraphicsContext.restoreGraphicsState()
    let name = scale == 1 ? "background.png" : "background@2x.png"
    try image.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name))
}

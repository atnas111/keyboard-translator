import AppKit

// Render the two physical keycaps at each macOS icon resolution during packaging.
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = base * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        func tile(_ rect: NSRect, _ radius: CGFloat, _ top: NSColor, _ bottom: NSColor) {
            NSGraphicsContext.saveGraphicsState()
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            let shadow = NSShadow()
            shadow.shadowOffset = NSSize(width: 0, height: -12)
            shadow.shadowBlurRadius = 22
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.23)
            shadow.set()
            bottom.setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGradient(starting: top, ending: bottom)?.draw(in: path, angle: -90)
        }
        let ink = NSColor(srgbRed: 0.13, green: 0.12, blue: 0.38, alpha: 1)
        tile(NSRect(x: 100, y: 100, width: 824, height: 824), 190, .systemIndigo, ink)
        for (char, x, y, top, bottom, text) in [
            ("A", 185, 457, NSColor.white, NSColor(white: 0.89, alpha: 1), ink),
            ("Я", 458, 183, NSColor.systemTeal, NSColor.systemBlue, NSColor.white)
        ] {
            let frame = NSRect(x: x, y: y, width: 380, height: 380)
            tile(frame, 84, top, bottom)
            let label = NSAttributedString(string: char, attributes: [
                .font: NSFont.systemFont(ofSize: 267, weight: .semibold), .foregroundColor: text
            ])
            let size = label.size()
            label.draw(at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
        try image.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(name))
    }
}

import AppKit

// Generate the icon at each native size so Finder and Raycast get crisp small glyphs.
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let transform = NSAffineTransform()
        transform.scale(by: CGFloat(n) / 1024)
        transform.concat()
        let shape = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                                 xRadius: 190, yRadius: 190)
        let base = NSColor(srgbRed: 0.10, green: 0.13, blue: 0.23, alpha: 1)
        let top = NSColor(srgbRed: 0.23, green: 0.28, blue: 0.45, alpha: 1)
        NSGradient(starting: base, ending: top)!.draw(in: shape, angle: 90)
        let bars: [CGFloat] = [130, 320, 500, 220, 395, 230, 100]
        for (i, height) in bars.enumerated() {
            NSColor(srgbRed: 0.5 + CGFloat(i) * 0.055, green: 0.91, blue: 0.88, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: 236 + CGFloat(i) * 82, y: 512 - height / 2,
                                             width: 60, height: height), xRadius: 30, yRadius: 30).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        try image.representation(using: .png, properties: [:])!.write(to:
            URL(fileURLWithPath: ".build/AppIcon.iconset/icon_\(size)x\(size)\(suffix).png"))
    }
}

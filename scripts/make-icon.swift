import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let pixels = points * factor
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        // Keep the bitmap context in pixel coordinates. A logical size of 1024
        // would add its own scale, shrinking small icons a second time below.
        bitmap.size = NSSize(width: CGFloat(pixels), height: CGFloat(pixels))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        let base = NSBezierPath(roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896), xRadius: 195, yRadius: 195)
        NSGradient(starting: NSColor(calibratedRed: 0.10, green: 0.55, blue: 0.60, alpha: 1), ending: NSColor(calibratedRed: 0.035, green: 0.25, blue: 0.34, alpha: 1))!.draw(in: base, angle: -60)
        NSColor.white.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: NSRect(x: 245, y: 223, width: 492, height: 601), xRadius: 30, yRadius: 30).fill()
        NSColor.white.withAlphaComponent(0.45).setFill()
        NSBezierPath(roundedRect: NSRect(x: 273, y: 198, width: 492, height: 601), xRadius: 30, yRadius: 30).fill()
        NSColor(calibratedWhite: 0.98, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 301, y: 173, width: 492, height: 601), xRadius: 30, yRadius: 30).fill()
        let ink = NSColor(calibratedRed: 0.10, green: 0.40, blue: 0.47, alpha: 1)
        ink.setFill()
        for (offset, width) in [300.0, 300, 222].enumerated() {
            NSBezierPath(roundedRect: NSRect(x: 381, y: 612 - Double(offset) * 62, width: width, height: 17), xRadius: 8, yRadius: 8).fill()
        }
        let text = "PDF" as NSString
        text.draw(at: NSPoint(x: 376, y: 300), withAttributes: [.font: NSFont.systemFont(ofSize: 103, weight: .semibold), .foregroundColor: ink])
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)" + (factor == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}

// Usage: swift Support/make-icon.swift <output.iconset>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("GustGlass.png")
guard let image = NSImage(contentsOf: source) else { fatalError("Missing icon at \(source)") }

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let scale = CGFloat(pixels) / 1254
    context.cgContext.scaleBy(x: scale, y: scale)
    // Trim the outer glow and center the glass tile on the macOS icon grid.
    NSBezierPath(roundedRect: NSRect(x: 123, y: 123, width: 1008, height: 1008), xRadius: 249, yRadius: 249).addClip()
    image.draw(in: NSRect(x: 2, y: 8, width: 1254, height: 1254))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        try draw(size * scale).write(to: folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}

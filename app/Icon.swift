import AppKit

// Draw the icon at each target size without external assets.
@main
struct Icon {
    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        for size in [16, 32, 128, 256, 512] {
            for scale in 1...2 {
                let pixels = size * scale
                guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                      let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                let cg = context.cgContext
                let k = CGFloat(pixels) / 1024
                cg.scaleBy(x: k, y: k)
                let tile = NSBezierPath(roundedRect: NSRect(x: 82, y: 82, width: 860, height: 860),
                                        xRadius: 198, yRadius: 198)
                NSGradient(starting: NSColor(red: 0.14, green: 0.72, blue: 0.99, alpha: 1),
                           ending: NSColor(red: 0.12, green: 0.18, blue: 0.80, alpha: 1))?.draw(in: tile, angle: -70)
                cg.translateBy(x: 512, y: 512)
                cg.rotate(by: .pi / 4)
                cg.setLineCap(.round)
                for dir in [-1.0, 1.0] {
                    cg.setStrokeColor(dir < 0 ? NSColor.white.cgColor : NSColor(red: 0.56, green: 1, blue: 0.93, alpha: 1).cgColor)
                    cg.setLineWidth(82)
                    cg.move(to: CGPoint(x: 5, y: -141))
                    cg.addLine(to: CGPoint(x: 185, y: -141))
                    cg.addArc(center: CGPoint(x: 185, y: 0), radius: 141, startAngle: -.pi/2, endAngle: .pi/2, clockwise: false)
                    cg.addLine(to: CGPoint(x: 5, y: 141))
                    cg.strokePath()
                    cg.rotate(by: .pi)
                }
                cg.setStrokeColor(NSColor.white.cgColor)
                cg.setLineWidth(72)
                cg.move(to: CGPoint(x: -137, y: 0))
                cg.addLine(to: CGPoint(x: 137, y: 0))
                cg.strokePath()
                NSGraphicsContext.restoreGraphicsState()
                let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
                try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
            }
        }
    }
}

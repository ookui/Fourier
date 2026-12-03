import AppKit

let blue = UInt32(CommandLine.arguments[2].dropFirst(), radix: 16)!
let accent = NSColor(srgbRed: CGFloat(blue >> 16) / 255, green: CGFloat(blue >> 8 & 255) / 255, blue: CGFloat(blue & 255) / 255, alpha: 1)
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for n in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = n * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let g = NSGraphicsContext.current!.cgContext
        g.scaleBy(x: CGFloat(px) / 512, y: CGFloat(px) / 512)
        let box = CGRect(x: 32, y: 32, width: 448, height: 448)
        let bg = CGPath(roundedRect: box, cornerWidth: 100, cornerHeight: 100, transform: nil)
        g.addPath(bg); g.clip()
        let colors = [accent.blended(withFraction: 0.24, of: .black)!.cgColor, accent.cgColor]
        g.drawLinearGradient(CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!, start: CGPoint(x: 50, y: 30), end: CGPoint(x: 440, y: 490), options: [])
        for j in 0 ..< 3 {
            let p = CGMutablePath()
            for i in 0 ... 180 {
                let x = Double(i) / 180; let t = CGPoint(x: 100 + x * 312, y: 195 + Double(j) * 61 + sin(x * 6.8 + Double(j) * 0.59) * 48); if i == 0 {
                    p.move(to: t)
                } else {
                    p.addLine(to: t)
                }
            }
            g.addPath(p); g.setStrokeColor(NSColor(white: 1, alpha: 0.74 + Double(j) * 0.12).cgColor); g.setLineWidth(17); g.setLineCap(.round); g.strokePath()
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(n)x\(n)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name))
    }
}

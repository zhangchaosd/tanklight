// Draws the app icon: swift Scripts/make-icon.swift <folder.iconset>
import AppKit

func draw(_ context: CGContext) {        // in a 1024 × 1024 square
    let colours = CGColorSpace(name: CGColorSpace.sRGB)!
    func colour(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) -> CGColor {
        CGColor(colorSpace: colours, components: [red, green, blue, alpha])!
    }
    func gradient(_ from: CGColor, _ to: CGColor, top: Double, bottom: Double) {
        let gradient = CGGradient(colorsSpace: colours, colors: [from, to] as CFArray, locations: nil)!
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom), options: [])
    }

    // The tank fills the usual rounded square of macOS icons.
    let tank = CGRect(x: 100, y: 100, width: 824, height: 824)
    context.addPath(CGPath(roundedRect: tank, cornerWidth: 185, cornerHeight: 185, transform: nil))
    context.clip()
    gradient(colour(0.10, 0.52, 0.72), colour(0.02, 0.13, 0.30), top: 924, bottom: 100)

    // Light falls from the lamp at the top.
    context.saveGState()
    context.move(to: CGPoint(x: 300, y: 790))
    context.addLine(to: CGPoint(x: 724, y: 790))
    context.addLine(to: CGPoint(x: 900, y: 100))
    context.addLine(to: CGPoint(x: 124, y: 100))
    context.closePath()
    context.clip()
    gradient(colour(1, 0.98, 0.80, 0.75), colour(1, 0.98, 0.80, 0), top: 790, bottom: 140)
    context.restoreGState()
    context.setFillColor(colour(1, 1, 1))
    context.addPath(CGPath(roundedRect: CGRect(x: 262, y: 780, width: 500, height: 56), cornerWidth: 28, cornerHeight: 28, transform: nil))
    context.fillPath()

    // Plants.
    context.setLineCap(.round)
    for (x, height, lean) in [(235.0, 250.0, 30.0), (300, 340, -34), (365, 210, 26), (700, 190, -24), (765, 300, 34), (828, 220, -28)] {
        context.setStrokeColor(colour(0.30, 0.78, 0.45))
        context.setLineWidth(30)
        context.move(to: CGPoint(x: x, y: 90))
        context.addCurve(
            to: CGPoint(x: x + lean, y: 100 + height), control1: CGPoint(x: x + 2 * lean, y: 100 + height * 0.35),
            control2: CGPoint(x: x - 1.6 * lean, y: 100 + height * 0.65))
        context.strokePath()
    }

    // One fish.
    context.setFillColor(colour(1, 0.55, 0.20))
    context.move(to: CGPoint(x: 420, y: 470))
    context.addQuadCurve(to: CGPoint(x: 690, y: 470), control: CGPoint(x: 560, y: 610))
    context.addQuadCurve(to: CGPoint(x: 420, y: 470), control: CGPoint(x: 560, y: 330))
    context.fillPath()
    context.move(to: CGPoint(x: 455, y: 470))
    context.addLine(to: CGPoint(x: 335, y: 560))
    context.addQuadCurve(to: CGPoint(x: 335, y: 380), control: CGPoint(x: 385, y: 470))
    context.closePath()
    context.fillPath()
    context.setFillColor(colour(1, 1, 1))
    context.fillEllipse(in: CGRect(x: 598, y: 476, width: 38, height: 38))
    context.setFillColor(colour(0.02, 0.13, 0.30))
    context.fillEllipse(in: CGRect(x: 610, y: 484, width: 20, height: 20))
}

let folder = URL(filePath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = points * scale
        let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: image)!.cgContext
        context.scaleBy(x: Double(size) / 1024, y: Double(size) / 1024)
        draw(context)
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try image.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
    }
}

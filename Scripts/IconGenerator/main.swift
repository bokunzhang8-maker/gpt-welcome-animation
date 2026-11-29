import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let iconset = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let files: [(Int, String)] = [
    (16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"),
    (128, "128x128"), (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"),
    (512, "512x512"), (1024, "512x512@2x")
]
let plate = CGRect(x: 102, y: 102, width: 820, height: 820)

func superellipse(in rect: CGRect) -> CGPath {
    let path = CGMutablePath()
    for i in 0..<256 {
        let angle = CGFloat(i) * 2 * .pi / 256
        let x = cos(angle), y = sin(angle)
        func power(_ v: CGFloat) -> CGFloat { (v < 0 ? -1 : 1) * pow(abs(v), 0.43) }
        let point = CGPoint(x: rect.midX + rect.width/2 * power(x), y: rect.midY + rect.height/2 * power(y))
        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()
    return path
}

let shape = superellipse(in: plate)
for (size, name) in files {
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                              space: artworkSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let scale = CGFloat(size) / 1024
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: scale, y: -scale)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -15 * scale), blur: 35 * scale, color: color(0x05060a, 0.52))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x0b0e17))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.addPath(shape)
    ctx.clip()
    Aurora.draw(in: ctx, bounds: plate, elapsed: 5.4, energy: 1)
    let sheen = gradient([color(0xc4d7fc, 0.065), color(0x586781, 0)], stops: [0, 1])
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 220, y: 110), end: CGPoint(x: 740, y: 770), options: [])
    ctx.addPath(shape)
    ctx.setLineWidth(6)
    ctx.setStrokeColor(color(0xc8dcf8, 0.19))
    ctx.strokePath()
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 326, y: 326)
    // Keep thin rails legible in Finder’s smallest representations.
    let opticalWidth: CGFloat = size <= 32 ? 0.14 : Blossom.width
    Blossom.draw(Blossom.shared.finished, in: ctx, lineWidth: opticalWidth)
    let path = iconset.appendingPathComponent("icon_\(name).png")
    guard let image = ctx.makeImage(),
          let destination = CGImageDestinationCreateWithURL(path as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

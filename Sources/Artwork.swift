import CoreGraphics
import Foundation

let artworkSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func gradient(_ colors: [CGColor], stops: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: artworkSpace, colors: colors as CFArray, locations: stops)!
}

func clamp(_ x: CGFloat) -> CGFloat { min(1, max(0, x)) }
func mix(_ a: CGFloat, _ b: CGFloat, _ u: CGFloat) -> CGFloat { a + (b - a) * u }
func smooth(_ x: CGFloat) -> CGFloat {
    let u = clamp(x)
    return u * u * (3 - 2 * u)
}
func ramp(_ x: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat { smooth((x - start) / (end - start)) }

struct Blossom {
    static let shared = Blossom()
    static let turn = CGFloat.pi / 3
    static let width: CGFloat = 0.112

    private let points: [CGPoint]
    private let distances: [CGFloat]
    let finished: CGPath

    private init() {
        let ribbon = Self.ribbon()
        var distances: [CGFloat] = [0]
        for (a, b) in zip(ribbon, ribbon.dropFirst()) {
            distances.append(distances.last! + hypot(b.x - a.x, b.y - a.y))
        }
        points = ribbon
        self.distances = distances
        let path = CGMutablePath()
        for petal in 0..<6 {
            Self.append(to: path, points: ribbon, distances: distances,
                        start: 0, end: distances.last!, rotation: CGFloat(petal) * Self.turn)
        }
        finished = path.copy()!
    }

    private static func ribbon() -> [CGPoint] {
        // Six equal circular shoulders meet where neighboring circles intersect.
        // Each bent tail ends on the next rail, leaving a regular hexagonal opening.
        let apothem: CGFloat = 0.286
        let radius: CGFloat = 0.45
        let center = CGPoint(x: radius - 2 * apothem, y: -sqrt(3) * apothem)
        let neighbor = rotate(center, by: turn)
        let dx = neighbor.x - center.x, dy = neighbor.y - center.y
        let separation = hypot(dx, dy)
        let height = sqrt(radius * radius - separation * separation / 4)
        let joint = CGPoint(x: (center.x + neighbor.x) / 2 + dy * height / separation,
                            y: (center.y + neighbor.y) / 2 - dx * height / separation)
        let start = atan2(joint.y - center.y, joint.x - center.x)
        var points = (0...64).map { i -> CGPoint in
            let angle = mix(start, -.pi, CGFloat(i) / 64)
            return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        points.append(CGPoint(x: -2 * apothem, y: 0))
        points.append(CGPoint(x: 0, y: 2 * apothem / sqrt(3)))
        return points
    }

    private static func rotate(_ p: CGPoint, by angle: CGFloat) -> CGPoint {
        CGPoint(x: p.x * cos(angle) - p.y * sin(angle), y: p.x * sin(angle) + p.y * cos(angle))
    }

    private static func append(to path: CGMutablePath, points: [CGPoint], distances: [CGFloat],
                               start: CGFloat, end: CGFloat, rotation: CGFloat) {
        func point(at d: CGFloat) -> CGPoint {
            guard let i = distances.firstIndex(where: { $0 >= d }), i > 0 else {
                return rotate(d <= 0 ? points[0] : points.last!, by: rotation)
            }
            let t = (d - distances[i-1]) / (distances[i] - distances[i-1])
            return rotate(CGPoint(x: mix(points[i-1].x, points[i].x, t), y: mix(points[i-1].y, points[i].y, t)), by: rotation)
        }
        guard end > start else { return }
        path.move(to: point(at: start))
        for i in points.indices where distances[i] > start && distances[i] < end {
            path.addLine(to: rotate(points[i], by: rotation))
        }
        path.addLine(to: point(at: end))
    }

    func growing(at elapsed: CGFloat) -> CGPath {
        if elapsed >= 2.4 { return finished }
        let path = CGMutablePath()
        for petal in 0..<6 {
            let delay = CGFloat(petal) * 0.095
            let remaining = 1 - clamp((elapsed - 0.10 - delay) / 1.72)
            let end = distances.last! * (1 - remaining * remaining * remaining)
            Self.append(to: path, points: points, distances: distances,
                        start: 0, end: end, rotation: CGFloat(petal) * Self.turn)
        }
        return path
    }

    func glint(at elapsed: CGFloat, petal: Int) -> CGPath {
        let end = distances.last! * (elapsed / 2.75).truncatingRemainder(dividingBy: 1)
        let path = CGMutablePath()
        Self.append(to: path, points: points, distances: distances,
                    start: max(0, end - 0.48), end: end, rotation: CGFloat(petal) * Self.turn)
        return path
    }

    static func draw(_ path: CGPath, in context: CGContext, glow: CGFloat = 1,
                     lineWidth: CGFloat = width, rotation: CGFloat = 0) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(path)
        context.setLineWidth(0.23)
        context.setStrokeColor(color(0x93b7ff, 0.05 * glow))
        context.strokePath()
        context.addPath(path)
        context.setLineWidth(0.15)
        context.setStrokeColor(color(0xaccaff, 0.11 * glow))
        context.strokePath()
        context.saveGState()
        context.addPath(path)
        context.setLineWidth(lineWidth)
        context.replacePathWithStrokedPath()
        context.clip(using: .winding)
        // Keep the spectrum upright while the knot turns.
        context.rotate(by: -rotation)
        context.drawLinearGradient(rainbow, start: CGPoint(x: 0, y: -1),
                                   end: CGPoint(x: 0, y: 1),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    // Chartreuse, raspberry and indigo keep the longer transitions luminous.
    private static let rainbow = gradient(
        [0x61bb46, 0xbbcb39, 0xfdb827, 0xf5821f, 0xe84641, 0xc83b71,
         0xa34aac, 0x6a65cd, 0x009ddc].map { color($0) },
        stops: [0.035, 0.165, 0.28, 0.41, 0.54, 0.65, 0.76, 0.86, 0.965]
    )
}

enum Aurora {
    static let base = gradient([color(0x0b0e17), color(0x05060a)], stops: [0, 1])
    private static let lightBase = gradient([color(0xffffff), color(0xf9fafc)], stops: [0, 1])
    private static let highlights = [
        gradient([color(0x486bb0, 0.14), color(0x365382, 0.09), color(0x365382, 0)], stops: [0, 0.42, 1]),
        gradient([color(0x2e8e79, 0.13), color(0x285c51, 0.08), color(0x285c51, 0)], stops: [0, 0.40, 1]),
        gradient([color(0x7e64a5, 0.12), color(0x503c72, 0.08), color(0x503c72, 0)], stops: [0, 0.43, 1])
    ]

    static func draw(in context: CGContext, bounds: CGRect, elapsed: CGFloat, energy: CGFloat, light: Bool = false) {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        context.drawRadialGradient(light ? lightBase : base, startCenter: center, startRadius: 0, endCenter: center,
                                   endRadius: hypot(bounds.width, bounds.height) * 0.57,
                                   options: .drawsAfterEndLocation)
        let anchors = [CGPoint(x: 0.22, y: 0.35), CGPoint(x: 0.77, y: 0.54), CGPoint(x: 0.52, y: 0.79)]
        let periods: [(CGFloat, CGFloat)] = [(17, 23), (19, 29), (31, 37)]
        for i in anchors.indices {
            let offset = CGFloat(i), phase = elapsed * 2 * .pi
            let anchor = anchors[i], (xPeriod, yPeriod) = periods[i]
            let x = mix(anchor.x, 0.5, energy * 0.28) + 0.09 * sin(phase / xPeriod + offset * 1.8)
            let y = mix(anchor.y, 0.53, energy * 0.25) + 0.10 * cos(phase / yPeriod + offset * 2.2)
            context.saveGState()
            context.setAlpha((light ? 0.19 : 1) * (0.84 + 0.16 * energy))
            context.translateBy(x: bounds.minX + x * bounds.width, y: bounds.minY + y * bounds.height)
            context.scaleBy(x: bounds.width * 0.63, y: bounds.height * 0.71)
            context.drawRadialGradient(highlights[i], startCenter: .zero, startRadius: 0,
                                       endCenter: .zero, endRadius: 1, options: [])
            context.restoreGState()
        }
    }
}

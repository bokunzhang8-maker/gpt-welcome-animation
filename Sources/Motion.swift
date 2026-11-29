import AppKit
import CoreGraphics
import CoreText

let gptBundleID = "com.openai.codex"

enum WorkspaceAppearance: String {
    case light, dark, system

    static var configURL: URL {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { path in
            path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
        } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return home.appendingPathComponent("config.toml")
    }

    // ChatGPT writes its appearance preference in the [desktop] table.
    static func read(from url: URL) -> Self {
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return .system }
        var desktop = false
        for raw in contents.components(separatedBy: .newlines) {
            let line = raw.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                desktop = line == "[desktop]"
            } else if desktop, let equals = line.firstIndex(of: "="),
                      line[..<equals].trimmingCharacters(in: .whitespaces) == "appearanceTheme" {
                let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                return Self(rawValue: value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))) ?? .system
            }
        }
        return .system
    }

    func isLight(systemIsLight: Bool) -> Bool {
        switch self {
        case .light: return true
        case .dark: return false
        case .system: return systemIsLight
        }
    }
}

struct MotionState {
    private(set) var elapsed: CGFloat = 0
    private(set) var angle: CGFloat = 0
    private(set) var omega: CGFloat = 0.22
    private(set) var energy: CGFloat = 0
    private(set) var progress: CGFloat = 0
    private(set) var reveal: CGFloat = 0
    private var lastFrame: TimeInterval?

    mutating func pause() { lastFrame = nil }

    mutating func update(at time: TimeInterval, hostReadyAt: TimeInterval?, revealAt: TimeInterval?) {
        let preparation = hostReadyAt.map { max(0, time - max($0, StartupHandoff.minDisplay)) } ?? 0
        if let lastFrame {
            let dt = CGFloat(min(1.0 / 30, max(0, time - lastFrame)))
            let previousOmega = omega
            let target: CGFloat = preparation > 0 ? 0.44 : 0.22
            omega += (target - omega) * (1 - exp(-dt / 0.65))
            angle += (previousOmega + omega) * 0.5 * dt
        }
        elapsed = CGFloat(time)
        lastFrame = time
        energy = CGFloat(1 - exp(-preparation / 0.85))
        let cruise = 0.62 * (1 - exp(-elapsed / 4.5))
        let preparationProgress = mix(cruise, 0.92, CGFloat(1 - exp(-preparation / 2.05)))
        reveal = revealAt.map { clamp(CGFloat((time - $0) / StartupHandoff.revealDuration)) } ?? 0
        progress = mix(preparationProgress, 1, ramp(reveal, 0, 0.30))
    }
}
struct TargetWindow {
    let id: CGWindowID
    let rect: CGRect
}
func targetWindow(pid: pid_t, id: CGWindowID? = nil) -> TargetWindow? {
    guard let mainHeight = NSScreen.screens.first?.frame.height,
          let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else {return nil}
    for info in list {
        guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
              (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
              let number=(info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              id == nil || id == number,
              let dictionary=info[kCGWindowBounds as String] as? [String:Any],
              let r=CGRect(dictionaryRepresentation:dictionary as CFDictionary),r.width>340,r.height>240 else {continue}
        return TargetWindow(id:number, rect:CGRect(x:r.minX,y:mainHeight-r.maxY,width:r.width,height:r.height))
    }
    return nil
}


enum MotionArtwork {
    private static let iris = gradient([1, 1, 0.84, 0.50, 0.16, 0].map { color(0xffffff, $0) },
                                       stops: [0, 0.60, 0.70, 0.80, 0.90, 1])
    private static let progressGradient = gradient([color(0x85aed2, 0.65), color(0xbde7de, 0.94)], stops: [0, 1])

    private static let lightProgress = gradient([color(0x4d7692), color(0x36796d)], stops: [0, 1])

    static func draw(in ctx: CGContext, bounds: CGRect, radius: CGFloat, state: MotionState, light: Bool) {
        guard bounds.width > 0, bounds.height > 0, state.reveal < 1 else { return }
        let t = state.elapsed, reveal = state.reveal
        let unit = min(bounds.width / 780, bounds.height / 500, 1.65)
        let center = CGPoint(x: bounds.midX, y: bounds.minY + bounds.height * 0.435)
        let opacity = ramp(t, 0, 0.18) * (1 - ramp(reveal, 0.29, 1))
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        ctx.setAlpha(opacity)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        Aurora.draw(in: ctx, bounds: bounds, elapsed: t, energy: state.energy, light: light)
        drawBorder(in: ctx, bounds: bounds, radius: radius, light: light)
        drawBlossom(in: ctx, center: center, unit: unit, state: state)
        drawLabels(in: ctx, center: center, unit: unit, state: state, light: light)

        if reveal > 1.0 / 6 {
            let expansion = ramp(reveal, 1.0 / 6, 1)
            let farCorner = hypot(bounds.width / 2, max(center.y - bounds.minY, bounds.maxY - center.y))
            let featherRadius = farCorner / 0.60 * 1.05 * pow(expansion, 1.3)
            ctx.saveGState()
            ctx.setBlendMode(.destinationOut)
            ctx.drawRadialGradient(iris, startCenter: center, startRadius: 0, endCenter: center,
                                   endRadius: featherRadius, options: [])
            ctx.restoreGState()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private static func drawBorder(in ctx: CGContext, bounds: CGRect, radius: CGFloat, light: Bool) {
        let pixel = 1 / max(1, abs(ctx.convertToDeviceSpace(CGSize(width: 1, height: 1)).width))
        let rect = bounds.insetBy(dx: pixel / 2, dy: pixel / 2)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setStrokeColor(color(light ? 0x18202e : 0xffffff, 0.078))
        ctx.setLineWidth(pixel)
        ctx.strokePath()
    }

    private static func drawBlossom(in ctx: CGContext, center: CGPoint, unit: CGFloat, state: MotionState) {
        let t = state.elapsed, reveal = state.reveal
        let breathe = 1 + 0.018 * sin(t * 1.65) * ramp(t, 0.35, 2.4)
        let entrance = mix(0.89, 1, ramp(t, 0.08, 2.4))
        let pull = 1 - 0.05 * ramp(reveal, 0, 1.0/6)
        let opening = 0.37 * ramp(reveal, 1.0/6, 1)
        let size = 91 * unit * breathe * entrance * (pull + opening)
        let blossom = Blossom.shared
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: state.angle)
        ctx.scaleBy(x: size, y: size)
        ctx.setAlpha(ramp(t, 0.08, 0.56) * (1 - ramp(reveal, 0.18, 0.86)))
        Blossom.draw(blossom.growing(at: t), in: ctx, glow: 0.85 + state.energy * 0.15, rotation: state.angle)

        ctx.setLineCap(.round)
        ctx.setLineWidth(0.035)
        for i in 0..<2 {
            let active = max(0, t - 1.3) + CGFloat(i) * 1.375
            let cycle = (active / 2.75).truncatingRemainder(dividingBy: 1)
            let softEnds = ramp(cycle, 0, 0.20) * (1 - ramp(cycle, 0.72, 1))
            ctx.addPath(blossom.glint(at: active, petal: (Int(active / 2.75) + i * 3) % 6))
            ctx.setStrokeColor(color(0xffffff, softEnds * ramp(t, 1.90, 2.55) * 0.58))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private static func drawLabels(in ctx: CGContext, center: CGPoint, unit: CGFloat, state: MotionState, light: Bool) {
        let t = state.elapsed
        let alpha = 1 - ramp(state.reveal, 0, 1.0/3)
        let word = ramp(t, 0.75, 1.65)
        drawText("ChatGPT", in: ctx, center: CGPoint(x: center.x, y: center.y + (114 + 6 * (1 - word)) * unit),
                 font: .systemFont(ofSize: 31 * unit, weight: .semibold), spacing: -0.4 * unit,
                 fill: color(light ? 0x161920 : 0xf3f5fc, word * alpha))

        let progressAlpha = ramp(t, 1.20, 2.4) * alpha
        let meterY = center.y + 149 * unit
        let left = center.x - 46 * unit, right = center.x + 46 * unit
        let meter = CGMutablePath()
        meter.move(to: CGPoint(x: left, y: meterY))
        meter.addQuadCurve(to: CGPoint(x: right, y: meterY), control: CGPoint(x: center.x, y: meterY + 5.5 * unit))
        ctx.saveGState()
        ctx.setAlpha(progressAlpha)
        ctx.setLineCap(.round)
        ctx.setLineWidth(1.25 * unit)
        ctx.setStrokeColor(color(light ? 0x4e6077 : 0x9cacc6, 0.22))
        ctx.addPath(meter)
        ctx.strokePath()
        let fillEnd = state.progress
        let control = CGPoint(x: center.x, y: meterY + 5.5 * unit)
        let partialControl = CGPoint(x: mix(left, control.x, fillEnd), y: mix(meterY, control.y, fillEnd))
        let otherPoint = CGPoint(x: mix(control.x, right, fillEnd), y: mix(control.y, meterY, fillEnd))
        let end = CGPoint(x: mix(partialControl.x, otherPoint.x, fillEnd), y: mix(partialControl.y, otherPoint.y, fillEnd))
        if fillEnd > 0.001 {
            ctx.move(to: CGPoint(x: left, y: meterY))
            ctx.addQuadCurve(to: end, control: partialControl)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            ctx.drawLinearGradient(light ? lightProgress : progressGradient, start: CGPoint(x: left, y: meterY),
                                   end: CGPoint(x: right, y: meterY), options: [])
        }
        ctx.restoreGState()

        let captions = [("Waking up the workspace", 1 - state.energy), ("Preparing the main window", state.energy)]
        for (caption, weight) in captions where weight > 0.001 {
            drawText(caption, in: ctx, center: CGPoint(x: center.x, y: center.y + 177 * unit),
                     font: .systemFont(ofSize: 12 * unit, weight: .medium), spacing: 0.30 * unit,
                     fill: color(light ? 0x475568 : 0x94a3b8, 0.86 * weight * progressAlpha))
        }
    }

    private static func drawText(_ text: String, in ctx: CGContext, center: CGPoint,
                                 font: NSFont, spacing: CGFloat, fill: CGColor) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): fill,
            .kern: spacing
        ]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        ctx.saveGState()
        ctx.translateBy(x: center.x - width / 2, y: center.y + (ascent - descent) / 2)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

final class MotionView: NSView {
    private var preference = WorkspaceAppearance.system
    private var nextAppearanceCheck: TimeInterval = 0
    var state = MotionState()
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    func configureCorner(for frame: NSRect, standalone: Bool) {
        let fullscreen = !standalone && NSScreen.screens.contains { screen in
            abs(screen.frame.minX - frame.minX) < 2 && abs(screen.frame.minY - frame.minY) < 2
                && abs(screen.frame.width - frame.width) < 2 && abs(screen.frame.height - frame.height) < 2
        }
        wantsLayer = true
        layer?.cornerRadius = fullscreen ? 0 : 12
        layer?.masksToBounds = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(dirtyRect)
        let now = ProcessInfo.processInfo.systemUptime
        if now >= nextAppearanceCheck {
            preference = WorkspaceAppearance.read(from: WorkspaceAppearance.configURL)
            nextAppearanceCheck = now + 0.75
        }
        let systemIsLight = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua
        MotionArtwork.draw(in: ctx, bounds: bounds, radius: layer?.cornerRadius ?? 12, state: state,
                           light: preference.isLight(systemIsLight: systemIsLight))
    }
}

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

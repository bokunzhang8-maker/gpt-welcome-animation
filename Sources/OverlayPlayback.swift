import AppKit
import QuartzCore

@MainActor
final class OverlayPlayback: NSObject {
    let pid: pid_t?
    private var windowID: CGWindowID?
    private let panel: OverlayPanel
    private let motion: MotionView
    private let report: (String) -> Void
    private let readiness: StartupReadiness?
    private let preview: Bool
    private var onFinish: (() -> Void)?
    private var display: CADisplayLink?
    private var watchdog: Timer?
    private var startedAt: CFTimeInterval?
    private var nextLogCheck: CFTimeInterval = 0
    private var state = MotionState()
    private var handoff = StartupHandoff()
    private var reveal: (time: TimeInterval, reason: StartupHandoff.Reason)?
    private var focusLostAt: CFTimeInterval?
    private var windowLostAt: CFTimeInterval?
    private var closed = false

    init(pid: pid_t?, frame: NSRect, windowID: CGWindowID?, readiness: StartupReadiness?, preview: Bool,
         report: @escaping (String) -> Void, onFinish: @escaping () -> Void) {
        self.pid = pid
        self.windowID = windowID
        self.readiness = readiness
        self.preview = preview
        self.report = report
        self.onFinish = onFinish
        panel = OverlayPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
        motion = MotionView(frame: NSRect(origin: .zero, size: frame.size))
        motion.autoresizingMask = [.width, .height]
        super.init()
        motion.configureCorner(for: frame, standalone: pid == nil)
        panel.contentView = motion
    }

    func start() {
        if let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            stop("not-frontmost")
            return
        }
        startedAt = CACurrentMediaTime()
        event("START", at: 0, reason: preview ? "preview" : "cold-launch")
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        let link = panel.displayLink(target: self, selector: #selector(frameTick(_:)))
        let rate = Float(max(1, min(60, panel.screen?.maximumFramesPerSecond ?? 60)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        display = link
        let timer = Timer(timeInterval: 0.075, target: self, selector: #selector(checkWindow(_:)), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    @objc private func frameTick(_ link: CADisplayLink) {
        guard let startedAt, !closed else { return }
        let elapsed = CACurrentMediaTime() - startedAt
        advanceHandoff(at: elapsed)
        guard !closed, focusLostAt == nil, windowLostAt == nil, panel.isVisible else { return }
        state.update(at: elapsed, hostReadyAt: handoff.hostReadyAt, revealAt: reveal?.time)
        motion.state = state
        motion.needsDisplay = true
    }

    private func observe(_ signal: StartupSignal, at elapsed: TimeInterval) {
        let firstHost = handoff.hostReadyAt == nil
        handoff.observe(signal, at: elapsed)
        if firstHost, handoff.hostReadyAt != nil {
            event("HOST_READY", at: elapsed, reason: preview ? "preview" : signal == .interfaceReady ? "interface-implies-host" : "startup-log")
        }
    }

    private func advanceHandoff(at elapsed: TimeInterval) {
        guard !closed else { return }
        if preview {
            let trigger = StartupHandoff.previewDuration - StartupHandoff.revealDuration
            if elapsed >= 2.7, handoff.hostReadyAt == nil { observe(.hostReady, at: 2.7) }
            if elapsed >= trigger, reveal == nil { beginReveal(at: trigger, observedAt: elapsed, reason: .preview) }
        } else if reveal == nil, let reason = handoff.revealReason(at: elapsed) {
            let latest = StartupHandoff.hardTimeout - StartupHandoff.revealDuration
            beginReveal(at: min(elapsed, latest), observedAt: elapsed, reason: reason)
        }
        if let reveal, elapsed - reveal.time >= StartupHandoff.revealDuration {
            stop("portal-complete")
        } else if elapsed >= StartupHandoff.hardTimeout {
            stop("hard-timeout")
        }
    }

    private func beginReveal(at time: TimeInterval, observedAt: TimeInterval, reason: StartupHandoff.Reason) {
        reveal = (time, reason)
        event("REVEAL_TRIGGER", at: observedAt, reason: reason.rawValue)
    }

    @objc private func checkWindow(_ timer: Timer) { refreshTarget() }

    func refreshTarget() {
        guard !closed, let startedAt else { return }
        let now = CACurrentMediaTime()
        let elapsed = now - startedAt
        if let pid {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                if focusLostAt == nil {
                    focusLostAt = now
                    state.pause()
                    panel.orderOut(nil)
                }
                if let lost = focusLostAt, now - lost > 0.85 { stop("target-no-longer-frontmost"); return }
                advanceHandoff(at: elapsed)
                return
            }
            if focusLostAt != nil { focusLostAt = nil; state.pause() }

            // The startup window may be recreated without a new app PID.
            guard let target = targetWindow(pid: pid) else {
                if windowLostAt == nil { windowLostAt = now; state.pause() }
                if let lost = windowLostAt, now - lost > 0.55 { panel.orderOut(nil) }
                if let lost = windowLostAt, now - lost > 2.5 { stop("target-no-longer-visible"); return }
                advanceHandoff(at: elapsed)
                return
            }
            if windowLostAt != nil { windowLostAt = nil; state.pause() }
            if windowID != target.id {
                report("WINDOW_REBOUND pid=\(pid) window=\(target.id)")
                windowID = target.id
            }
            if target.rect != panel.frame {
                panel.setFrame(target.rect, display: false)
                motion.configureCorner(for: target.rect, standalone: false)
            }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }

        if let readiness, reveal == nil, now >= nextLogCheck {
            nextLogCheck = now + 0.075
            readiness.refresh()
            // Directory scanning may take a small fraction of the settling interval.
            observe(readiness.signal, at: CACurrentMediaTime() - startedAt)
        }
        advanceHandoff(at: CACurrentMediaTime() - startedAt)
    }

    private func event(_ name: String, at time: TimeInterval, reason: String) {
        let mode = preview ? "preview" : "cold"
        let milliseconds = Int((time * 1000).rounded())
        report("\(name) mode=\(mode) pid=\(pid ?? ProcessInfo.processInfo.processIdentifier) elapsedMs=\(milliseconds) reason=\(reason)")
    }

    func stop(_ reason: String) {
        guard !closed else { return }
        closed = true
        display?.invalidate()
        display = nil
        watchdog?.invalidate()
        watchdog = nil
        panel.orderOut(nil)
        panel.close()
        if let startedAt {
            event("CLOSED", at: CACurrentMediaTime() - startedAt, reason: reason)
        }
        let finish = onFinish
        onFinish = nil
        finish?()
    }
}

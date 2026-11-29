import AppKit
import CoreGraphics
import QuartzCore
import ServiceManagement

let helperBundleID = "io.github.andrew-max365.gpt-welcome-animation"

@MainActor
final class LaunchMonitor: NSObject {
    let targetBundleID: String
    let report: (String) -> Void
    private let workspace = NSWorkspace.shared
    private let startTime = CACurrentMediaTime()
    private let loginGrace: CFTimeInterval
    private let enabled: () -> Bool
    private var gate: ColdLaunchGate
    private var candidate: (pid: pid_t, started: CFTimeInterval, launchDate: Date?)?
    private var windowWait: Timer?
    private var playback: OverlayPlayback?

    init(targetBundleID: String = gptBundleID, loginGrace: CFTimeInterval = 4, enabled: @escaping () -> Bool = { true }, report: @escaping (String) -> Void = { _ in }) {
        self.targetBundleID = targetBundleID
        self.loginGrace = loginGrace
        self.enabled = enabled
        self.report = report
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: targetBundleID).filter { !$0.isTerminated }.map(\.processIdentifier)
        gate = ColdLaunchGate(existing: Set(existing))
        super.init()
        let center = workspace.notificationCenter
        center.addObserver(self, selector: #selector(launched(_:)), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(activated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(terminated(_:)), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionEnded(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionEnded(_:)), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        report("MONITOR_READY existing=\(existing.count)")
    }

    private func runningApp(_ n: Notification) -> NSRunningApplication? {
        n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }

    private func shouldSuppress(_ now: CFTimeInterval) -> Bool { now - startTime < loginGrace || !enabled() }

    @objc private func launched(_ n: Notification) {
        guard let app = runningApp(n), app.bundleIdentifier == targetBundleID else { return }
        let now = CACurrentMediaTime(), pid = app.processIdentifier
        let front = workspace.frontmostApplication?.processIdentifier == pid
        if gate.launched(pid, at: now, foreground: front, suppress: shouldSuppress(now)) {
            report("COLD_LAUNCH pid=\(pid) event=didLaunch")
            requestPlayback(pid: pid, launchDate: targetBundleID == gptBundleID ? (app.launchDate ?? Date()) : nil)
        } else { report("LAUNCH_OBSERVED pid=\(pid) foreground=\(front)") }
    }

    @objc private func activated(_ n: Notification) {
        guard let app = runningApp(n) else { return }
        guard app.bundleIdentifier == targetBundleID else {
            // A transient startup focus event mustn't permanently consume the
            // cold-launch animation. The watchdog hides it and applies a grace period.
            playback?.refreshTarget()
            return
        }
        playback?.refreshTarget()
        let now = CACurrentMediaTime(), pid = app.processIdentifier
        let recent = app.launchDate.map { Date().timeIntervalSince($0) < 6 } ?? false
        if gate.activated(pid, at: now, recentLaunch: recent, suppress: shouldSuppress(now)) {
            report("COLD_LAUNCH pid=\(pid) event=didActivate")
            requestPlayback(pid: pid, launchDate: targetBundleID == gptBundleID ? (app.launchDate ?? Date()) : nil)
        } else { report("WARM_ACTIVATION_IGNORED pid=\(pid)") }
    }

    @objc private func terminated(_ n: Notification) {
        guard let app = runningApp(n), app.bundleIdentifier == targetBundleID else { return }
        let pid = app.processIdentifier
        gate.terminated(pid)
        if candidate?.pid == pid { cancelWaiting() }
        if playback?.pid == pid { playback?.stop("target-terminated") }
        report("TARGET_TERMINATED pid=\(pid)")
    }

    @objc private func sessionEnded(_ n: Notification) {
        cancelWaiting()
        playback?.stop("session-inactive")
    }

    func requestPlayback(pid: pid_t, launchDate: Date? = nil) {
        guard playback == nil, candidate?.pid != pid else { return }
        cancelWaiting()
        candidate = (pid, CACurrentMediaTime(), launchDate)
        let timer = Timer(timeInterval: 0.035, target: self, selector: #selector(pollWindowTick(_:)), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        windowWait = timer
        pollWindow()
    }

    @objc private func pollWindowTick(_ timer: Timer) { pollWindow() }

    private func pollWindow() {
        guard let next = candidate else { cancelWaiting(); return }
        let elapsed = CACurrentMediaTime() - next.started
        if elapsed > 8 { report("PLAYBACK_SKIPPED no-window"); cancelWaiting(); return }
        if workspace.frontmostApplication?.processIdentifier != next.pid {
            if elapsed > 0.85 { cancelWaiting() }
            return
        }
        guard let target = targetWindow(pid: next.pid) else { return }
        cancelWaiting()
        let readiness = next.launchDate.map { StartupReadiness(pid: next.pid, launchedAt: $0) }
        let player = OverlayPlayback(pid: next.pid, frame: target.rect, windowID: target.id, readiness: readiness, preview: false, report: report) { [weak self] in self?.playback = nil }
        playback = player
        player.start()
    }

    private func cancelWaiting() { windowWait?.invalidate(); windowWait = nil; candidate = nil }

    func stop() {
        workspace.notificationCenter.removeObserver(self)
        cancelWaiting()
        playback?.stop("monitor-disabled")
    }
}

func serviceState() -> String {
    switch SMAppService.mainApp.status {
    case .enabled: return "enabled"
    case .requiresApproval: return "requiresApproval"
    case .notRegistered: return "notRegistered"
    case .notFound: return "notFound"
    @unknown default: return "unknown"
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var monitor: LaunchMonitor?
    private let args = CommandLine.arguments
    private var dialogOpen = false
    private var statusItem: NSStatusItem?
    private var previewPlayback: OverlayPlayback?
    private func makeMonitor() -> LaunchMonitor {
        let verbose = args.contains("--verbose")
        return LaunchMonitor(loginGrace: 4, enabled: { SMAppService.mainApp.status == .enabled }, report: { message in
            PlaybackLog.record(message, verbose: verbose)
        })
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        installStatusItem()
        _ = Blossom.shared
        #if INTEGRATION_TESTS
        if let i = args.firstIndex(of: "--test-listen"), i + 1 < args.count {
            monitor = LaunchMonitor(targetBundleID: args[i + 1], loginGrace: 0, report: { print($0); fflush(stdout) })
            return
        }
        #endif
        if args.contains("--enable"), SMAppService.mainApp.status != .enabled, SMAppService.mainApp.status != .requiresApproval {
            do { try SMAppService.mainApp.register() }
            catch { print("LOGIN_REGISTRATION_ERROR \(error.localizedDescription)"); fflush(stdout); NSApp.terminate(nil); return }
        }
        if SMAppService.mainApp.status == .enabled || (args.contains("--enable") && SMAppService.mainApp.status == .requiresApproval) {
            // The currently running ChatGPT is already in the snapshot, so installation
            // itself never triggers the animation.
            monitor = makeMonitor()
            print("LOGIN_ITEM=\(serviceState())"); fflush(stdout)
            return
        }
        showControl()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showControl()
        return false
    }

    @objc private func showControl() {
        guard !dialogOpen else { return }
        dialogOpen = true
        defer { dialogOpen = false }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "GPT Welcome"
        let enabled = SMAppService.mainApp.status == .enabled
        let pending = SMAppService.mainApp.status == .requiresApproval
        if enabled || pending {
            alert.informativeText = enabled ? "冷启动动画已启用。切换到已运行的 ChatGPT 时不会重播。" : "请在系统设置的登录项中允许 GPT Welcome 启动。"
            alert.addButton(withTitle: pending ? "打开登录项设置" : "播放预览")
            alert.addButton(withTitle: "停用并退出")
            alert.addButton(withTitle: "关闭")
            let choice = alert.runModal()
            if choice == .alertFirstButtonReturn {
                if pending { SMAppService.openSystemSettingsLoginItems() }
                else { if monitor == nil { monitor = makeMonitor() }; preview() }
            } else if choice == .alertSecondButtonReturn { disable() }
        } else {
            alert.informativeText = "开启后，只有 ChatGPT 前台冷启动才显示动画。不会修改官方应用，也不会读取屏幕内容。"
            alert.addButton(withTitle: "启用")
            alert.addButton(withTitle: "退出")
            if alert.runModal() == .alertFirstButtonReturn {
                do {
                    try SMAppService.mainApp.register()
                    monitor = makeMonitor()
                    if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                } catch { showError(error.localizedDescription); NSApp.terminate(nil) }
            } else { NSApp.terminate(nil) }
        }
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "GPT Welcome")
            button.toolTip = "GPT Welcome"
        }
        let menu = NSMenu()
        for (title, action) in [("预览开启动画", #selector(preview)), ("状态与登录项…", #selector(showControl))] {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        item.menu = menu
        statusItem = item
    }

    @objc private func preview() {
        previewPlayback?.stop("preview-replaced")
        let front = NSWorkspace.shared.frontmostApplication
        let pid = front?.bundleIdentifier == gptBundleID ? front?.processIdentifier : nil
        let target = pid.flatMap { targetWindow(pid: $0) }
        let frame: NSRect
        if let target {
            frame = target.rect
        } else {
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                    ?? NSScreen.main ?? NSScreen.screens.first else { return }
            let visible = screen.visibleFrame
            let width = min(1100, visible.width - 32)
            let height = min(720, visible.height - 32)
            frame = NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
        }
        let player = OverlayPlayback(pid: target == nil ? nil : pid, frame: frame, windowID: target?.id,
                                     readiness: nil, preview: true, report: { PlaybackLog.record($0) }) { [weak self] in
            self?.previewPlayback = nil
        }
        previewPlayback = player
        player.start()
    }

    private func disable() {
        do {
            if SMAppService.mainApp.status != .notRegistered { try SMAppService.mainApp.unregister() }
            monitor?.stop(); monitor = nil
            NSApp.terminate(nil)
        } catch { showError(error.localizedDescription) }
    }

    private func showError(_ message: String) {
        let alert = NSAlert(); alert.alertStyle = .warning; alert.messageText = "GPT Welcome"; alert.informativeText = message; alert.runModal()
    }

    func applicationWillTerminate(_ n: Notification) {
        previewPlayback?.stop("helper-terminated")
        monitor?.stop()
    }
}

let args = CommandLine.arguments
if args.contains("--self-test") {
    let gateOK = runGateTests()
    let motionOK = runMotionTests()
    exit(gateOK && motionOK ? 0 : 1)
}
if args.contains("--status") {
    let other = NSRunningApplication.runningApplications(withBundleIdentifier: helperBundleID).filter { !$0.isTerminated && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    print("LOGIN_ITEM=\(serviceState()) RUNNING=\(!other.isEmpty)")
    exit(0)
}
if args.contains("--unregister") {
    do {
        if SMAppService.mainApp.status != .notRegistered { try SMAppService.mainApp.unregister() }
        for instance in NSRunningApplication.runningApplications(withBundleIdentifier: helperBundleID) where instance.processIdentifier != ProcessInfo.processInfo.processIdentifier { _ = instance.terminate() }
        print("LOGIN_ITEM=\(serviceState())")
        exit(0)
    } catch { print("UNREGISTER_ERROR \(error.localizedDescription)"); exit(1) }
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    application.delegate = delegate
    application.run()
}

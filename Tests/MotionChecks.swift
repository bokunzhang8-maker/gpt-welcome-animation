import Foundation

func runMotionTests() -> Bool {
    var failures = 0
    func check(_ condition: Bool, _ message: String) {
        if !condition { print("FAIL: \(message)"); failures += 1 }
    }

    var early = StartupHandoff()
    early.observe(.interfaceReady, at: 1)
    check(early.revealReason(at: 2.399) == nil, "minimum 2.4 second intro")
    check(early.revealReason(at: 2.4) == .interfaceReady, "early interface is remembered")

    var normal = StartupHandoff()
    normal.observe(.hostReady, at: 10)
    normal.observe(.interfaceReady, at: 14)
    check(normal.revealReason(at: 14.149) == nil, "interface settle delay")
    check(normal.revealReason(at: 14.151) == .interfaceReady, "settled interface reveals")
    check(normal.revealReason(at: 16) == .interfaceReady, "interface takes priority over host fallback")

    var host = StartupHandoff()
    host.observe(.hostReady, at: 10)
    host.observe(.hostReady, at: 11)
    check(host.revealReason(at: 15.99) == nil, "host fallback waits six seconds")
    check(host.revealReason(at: 16) == .hostTimeout, "host observation is latched")

    var missing = StartupHandoff()
    check(missing.revealReason(at: 14.99) == nil, "unavailable logs wait fifteen seconds")
    check(missing.revealReason(at: 15) == .noLogs, "no-log fallback")
    missing.observe(.loading, at: 2)
    check(missing.revealReason(at: 23.399) == nil, "available logs can still produce a signal")
    check(missing.revealReason(at: 23.4) == .hardTimeout, "reserve fade within the hard timeout")

    for mark in ["shell_visible", "home_visible", "sidebar_ready"] {
        check(StartupSignal.classify("\"\(mark)\":123") == .interfaceReady, "\(mark) alone is supported")
    }
    check(StartupSignal.classify("name=app_start rendererWindowAppearance=primary") == .interfaceReady, "primary app_start fallback")
    check(StartupSignal.classify("name=app_start rendererWindowAppearance=secondary \"shell_visible\":1") == .loading, "ignore secondary renderers")
    check(StartupSignal.classify("name=app_start rendererWindowAppearance=primary outcome=failure") == .loading, "ignore failed app startup")
    check(StartupSignal.classify("\"host_startup_ready\":1600") == .hostReady, "recognize alternate host milestone")

    var motion = MotionState()
    for i in 0...600 {
        motion.update(at: Double(i) / 60, hostReadyAt: nil, revealAt: nil)
    }
    check(abs(motion.angle - 2.2) < 0.001, "integrated baseline rotation")
    check(motion.progress > 0.55 && motion.progress < 0.62, "damped cruise progress")
    let before = motion.angle
    motion.update(at: 10.017, hostReadyAt: 10, revealAt: nil)
    check(motion.angle - before < 0.005, "no angle jump across the host signal")
    for i in 602...840 {
        motion.update(at: Double(i) / 60, hostReadyAt: 10, revealAt: nil)
    }
    check(motion.omega > 0.438 && motion.omega <= 0.44, "speed gently approaches 0.44 rad/s")
    check(motion.progress > 0.85 && motion.progress < 0.92, "preparation approaches the progress ceiling")
    motion.update(at: 14.45, hostReadyAt: 10, revealAt: 14.15)
    check(abs(motion.reveal - 0.5) < 0.00001, "half of the 0.60 second reveal")
    motion.update(at: 14.751, hostReadyAt: 10, revealAt: 14.15)
    check(motion.reveal == 1, "reveal finishes in 0.60 seconds")
    check(!Blossom.shared.finished.isEmpty, "vector blossom builds")

    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    do {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let config = root.appendingPathComponent("config.toml")
        check(WorkspaceAppearance.read(from: config) == .system, "missing preference follows system")
        for mode in [WorkspaceAppearance.light, .dark, .system] {
            let configText = "[other]\nappearanceTheme='dark'\n[desktop] # settings\nappearanceTheme = \"\(mode.rawValue)\"\n"
            try configText.write(to: config, atomically: true, encoding: .utf8)
            let selected = WorkspaceAppearance.read(from: config)
            for systemIsLight in [false, true] {
                let expected = mode == .light || (mode == .system && systemIsLight)
                check(selected.isLight(systemIsLight: systemIsLight) == expected, "resolve \(mode.rawValue) on both system appearances")
            }
        }
        let date = ISO8601DateFormatter().date(from: "2026-11-27T16:00:05Z")!
        let folders = StartupReadiness.logDirectories(root: root, launchedAt: date, local: TimeZone(secondsFromGMT: 8 * 3600)!)
        check(folders.count == 4, "deduplicate local and UTC midnight dates")
        let previous = root.appendingPathComponent("2026/11/27")
        let next = root.appendingPathComponent("2026/11/28")
        check(folders.contains { $0.path == previous.path } && folders.contains { $0.path == next.path }, "both local and UTC dates are scanned")
        try manager.createDirectory(at: previous, withIntermediateDirectories: true)
        let id: pid_t = 27973
        let file = previous.appendingPathComponent("codex-desktop-fixture-\(id)-t0-i17-000005-0.log")
        try Data("Host startup critical-path phases completed\n\"home_vis".utf8).write(to: file)
        let launched = Date()
        let scanner = StartupReadiness(pid: id, launchedAt: launched, directories: folders)
        let otherPID = StartupReadiness(pid: id + 1, launchedAt: launched, directories: folders)
        scanner.refresh()
        otherPID.refresh()
        check(scanner.signal == .hostReady && otherPID.signal == .unavailable, "startup markers apply only to the matching PID")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("ible\":42\n".utf8))
        try handle.close()
        scanner.refresh()
        check(scanner.signal == .interfaceReady, "offset scanner rejoins lines split across writes")
        try manager.setAttributes([.modificationDate: launched.addingTimeInterval(-12)], ofItemAtPath: file.path)
        let stale = StartupReadiness(pid: id, launchedAt: launched, directories: folders)
        stale.refresh()
        check(stale.signal == .unavailable, "previous-launch log is rejected")

        let playback = root.appendingPathComponent("playback.log")
        let older = Data("old entry\n".utf8)
        try Data(repeating: 32, count: 262_100).write(to: playback)
        try PlaybackLog.append(older, to: playback)
        try PlaybackLog.append(Data("CLOSED elapsedMs=5000 reason=portal-complete\n".utf8), to: playback)
        let rolled = try Data(contentsOf: playback)
        check(rolled.count < 256 * 1024 && String(decoding: rolled, as: UTF8.self).contains("CLOSED elapsedMs=5000"),
              "rolling log retains the latest closure")
    } catch {
        check(false, "temporary scanner fixture: \(error)")
    }

    print(failures == 0 ? "MOTION_TESTS=PASS" : "MOTION_TESTS=FAIL count=\(failures)")
    return failures == 0
}

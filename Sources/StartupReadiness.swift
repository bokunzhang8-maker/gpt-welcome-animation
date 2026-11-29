import Foundation

enum StartupSignal: Int, Comparable {
    case unavailable, loading, hostReady, interfaceReady
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    static func classify(_ line: String) -> Self {
        let appearance = "rendererWindowAppearance="
        let primary = line.contains(appearance + "primary")
        let marks = ["\"shell_visible\":", "\"home_visible\":", "\"sidebar_ready\":"]
        let explicitlyUnsuccessful = line.contains("outcome=") && !line.contains("outcome=success")
        let primaryStartup = primary && line.range(of: #"\bname=app_start\b"#, options: .regularExpression) != nil
        if (!line.contains(appearance) || primary) && !explicitlyUnsuccessful,
           primaryStartup || marks.contains(where: line.contains) {
            return .interfaceReady
        }
        if line.contains("Host startup critical-path phases completed") || line.contains("\"host_startup_ready\":") {
            return .hostReady
        }
        return .loading
    }
}

struct StartupHandoff {
    static let minDisplay: TimeInterval = 2.4
    static let interfaceSettleDelay: TimeInterval = 0.15
    static let hostOnlyFallback: TimeInterval = 6
    static let noLogsFallback: TimeInterval = 15
    static let revealDuration: TimeInterval = 0.60
    static let hardTimeout: TimeInterval = 24
    static let previewDuration: TimeInterval = 5

    enum Reason: String {
        case interfaceReady, hostTimeout, noLogs, hardTimeout, preview
    }

    private(set) var hostReadyAt: TimeInterval?
    private var interfaceReadyAt: TimeInterval?
    private var signal: StartupSignal = .unavailable

    mutating func observe(_ logs: StartupSignal, at elapsed: TimeInterval) {
        if logs >= .hostReady, hostReadyAt == nil { hostReadyAt = elapsed }
        if logs == .interfaceReady, interfaceReadyAt == nil { interfaceReadyAt = elapsed }
        signal = max(signal, logs)
    }

    func revealReason(at elapsed: TimeInterval) -> Reason? {
        guard elapsed >= Self.minDisplay else { return nil }
        if let ready = interfaceReadyAt {
            if elapsed >= ready + Self.interfaceSettleDelay { return .interfaceReady }
        } else if let host = hostReadyAt, elapsed >= host + Self.hostOnlyFallback {
            return .hostTimeout
        } else if signal == .unavailable, elapsed >= Self.noLogsFallback {
            return .noLogs
        }
        // Start the fade before the watchdog so even this path closes by 24 seconds.
        return elapsed >= Self.hardTimeout - Self.revealDuration ? .hardTimeout : nil
    }
}

final class StartupReadiness {
    private struct LogCursor {
        var offset: UInt64 = 0
        var identity: NSObject?
        var pending = Data()
        var discardingLongLine = false
    }

    private let directories: [URL]
    private let launchTime: Date
    private let filename: NSRegularExpression
    private var cursors: [URL: LogCursor] = [:]
    private(set) var signal: StartupSignal = .unavailable

    static func logDirectories(root: URL, launchedAt: Date, local: TimeZone = .current) -> [URL] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy/MM/dd"
        var days: Set<String> = []
        for zone in [local, TimeZone(secondsFromGMT: 0)!] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            formatter.calendar = calendar
            formatter.timeZone = zone
            for offset in -1...1 {
                if let day = calendar.date(byAdding: .day, value: offset, to: launchedAt) {
                    days.insert(formatter.string(from: day))
                }
            }
        }
        return days.sorted().map { root.appendingPathComponent($0, isDirectory: true) }
    }

    convenience init(pid: pid_t, launchedAt: Date) {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/com.openai.codex", isDirectory: true)
        self.init(pid: pid, launchedAt: launchedAt, directories: Self.logDirectories(root: root, launchedAt: launchedAt))
    }

    init(pid: pid_t, launchedAt: Date, directories: [URL]) {
        self.directories = directories
        launchTime = launchedAt
        filename = try! NSRegularExpression(
            pattern: #"^codex-desktop-.+-\#(pid)-t0-i\d+[^/]*\.log$"#
        )
    }

    func refresh() {
        guard signal != .interfaceReady else { return }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey, .fileResourceIdentifierKey]
        for directory in directories {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ) else { continue }
            for file in files {
                let name = file.lastPathComponent
                guard filename.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil,
                      let values = try? file.resourceValues(forKeys: keys),
                      values.isRegularFile == true, let modified = values.contentModificationDate,
                      modified >= launchTime.addingTimeInterval(-5), let size = values.fileSize else { continue }
                read(file, size: UInt64(size), identity: values.fileResourceIdentifier as? NSObject)
                if signal == .interfaceReady { return }
            }
        }
    }

    private func read(_ file: URL, size: UInt64, identity: NSObject?) {
        var cursor = cursors[file] ?? LogCursor()
        if cursor.identity != identity || size < cursor.offset { cursor = LogCursor(identity: identity) }
        guard cursor.offset < size || cursors[file] == nil,
              let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close(); cursors[file] = cursor }
        signal = max(signal, .loading)
        do {
            try handle.seek(toOffset: cursor.offset)
            let chunk = 65_536
            // Bound work per file per poll so startup diagnostics cannot block rendering.
            for _ in 0..<4 {
                guard let bytes = try handle.read(upToCount: chunk), !bytes.isEmpty else { break }
                cursor.offset += UInt64(bytes.count)
                cursor.pending.append(bytes)
                if let lastNewline = cursor.pending.lastIndex(of: 10) {
                    let lines = cursor.pending[...lastNewline].split(separator: 10, omittingEmptySubsequences: false)
                    for line in lines.dropFirst(cursor.discardingLongLine ? 1 : 0) {
                        signal = max(signal, StartupSignal.classify(String(decoding: line, as: UTF8.self)))
                        if signal == .interfaceReady { return }
                    }
                    cursor.pending.removeSubrange(...lastNewline)
                    cursor.discardingLongLine = false
                }
                if cursor.pending.count > chunk {
                    cursor.pending.removeAll(keepingCapacity: true)
                    cursor.discardingLongLine = true
                }
                if bytes.count < chunk { break }
            }
        } catch {
            // Startup deadlines handle missing or disappearing logs.
        }
    }
}

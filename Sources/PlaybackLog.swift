import Foundation
import OSLog

enum PlaybackLog {
    private static let logger = Logger(subsystem: "io.github.andrew-max365.gpt-welcome-animation", category: "lifecycle")
    private static let events: Set<String> = ["START", "HOST_READY", "REVEAL_TRIGGER", "CLOSED"]
    private static let limit = 256 * 1024
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    @MainActor
    static func record(_ message: String, verbose: Bool = false) {
        let event = String(message.prefix { $0 != " " })
        if events.contains(event) {
            logger.notice("\(message, privacy: .public)")
            let directory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Logs/GPTWelcome", isDirectory: true)
            let line = Data("\(formatter.string(from: Date())) \(message)\n".utf8)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try append(line, to: directory.appendingPathComponent("playback.log"))
            } catch {
                logger.error("Unable to append playback log: \(error.localizedDescription, privacy: .public)")
            }
        } else if event == "MONITOR_READY" {
            logger.notice("\(message, privacy: .public)")
        } else {
            logger.info("\(message, privacy: .public)")
        }
        if verbose { print(message); fflush(stdout) }
    }

    static func append(_ line: Data, to file: URL) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: file.path) {
            guard manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        if size + UInt64(line.count) > UInt64(limit) {
            let retained = max(0, limit / 2 - line.count)
            let keep = min(UInt64(retained), size)
            try handle.seek(toOffset: size - keep)
            let tail = try handle.read(upToCount: Int(keep)) ?? Data()
            var rolled = Data(tail.drop { $0 != 10 }.dropFirst())
            rolled.append(line)
            try rolled.write(to: file, options: .atomic)
        } else {
            try handle.write(contentsOf: line)
        }
    }
}

#if os(Windows)
import D65Agent
import Foundation
import WinSDK

/// The app's log: one line per event in `%LOCALAPPDATA%\D65\Logs\d65.log`, also sent to the
/// debugger (DebugView or a debugger's output pane). Debug lines are kept out of the file.
/// The file is rolled to `d65.1.log` past 1 MB.
final class FileLog: AgentLog, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    init(url: URL) {
        self.url = url
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    func log(_ level: AgentLogLevel, _ category: AgentLogCategory, _ message: String) {
        let line = "\(formatter.string(from: Date())) \(level) \(category.rawValue): \(message)\n"
        "D65 \(line)".withWide { OutputDebugStringW($0) }
        guard level != .debug else {
            return
        }
        lock.withLock { append(line) }
    }

    /// For the app's own lines (launch, quit), under the lifecycle category.
    func lifecycle(_ message: String) {
        log(.notice, .lifecycle, message)
    }

    private func append(_ line: String) {
        let manager = FileManager.default
        if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
            let rolled = url.deletingPathExtension().appendingPathExtension("1.log")
            try? manager.removeItem(at: rolled)
            try? manager.moveItem(at: url, to: rolled)
        }
        guard let data = line.data(using: .utf8) else {
            return
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}
#endif

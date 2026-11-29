#if os(Windows)
import Foundation

/// The revision recorded in session records. A release writes it beside the executable as
/// `D65Windows.revision`; a development build reads the repository's HEAD instead of running git,
/// which from a GUI program would flash a console window.
enum SoftwareRevision {
    static let current: String = fromFile() ?? fromRepository() ?? "unknown-windows-app-build"

    private static var executableDirectory: URL {
        URL(fileURLWithPath: TrayApp.executablePath).deletingLastPathComponent()
    }

    private static func fromFile() -> String? {
        let url = executableDirectory.appendingPathComponent("D65Windows.revision")
        let text = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    /// The short commit of HEAD in the nearest enclosing repository, marked as a development build.
    private static func fromRepository() -> String? {
        var directory = executableDirectory
        for _ in 0 ..< 8 {
            let git = directory.appendingPathComponent(".git", isDirectory: true)
            if
                let head = try? String(contentsOf: git.appendingPathComponent("HEAD"), encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            {
                let commit: String?
                if head.hasPrefix("ref: ") {
                    let ref = String(head.dropFirst(5))
                    commit = (try? String(contentsOf: git.appendingPathComponent(ref), encoding: .utf8))
                        ?? packedRef(ref, in: git)
                } else {
                    commit = head
                }
                guard
                    let trimmed = commit?.trimmingCharacters(in: .whitespacesAndNewlines),
                    trimmed.count >= 7
                else {
                    return nil
                }
                return String(trimmed.prefix(7)) + "-dev"
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path {
                break
            }
            directory = parent
        }
        return nil
    }

    private static func packedRef(_ ref: String, in git: URL) -> String? {
        guard let packed = try? String(contentsOf: git.appendingPathComponent("packed-refs"), encoding: .utf8)
        else {
            return nil
        }
        for line in packed.split(separator: "\n") where line.hasSuffix(" " + ref) {
            return String(line.prefix { $0 != " " })
        }
        return nil
    }
}
#endif

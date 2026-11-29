import D65Display
import Foundation

/// A display's transfer table with every change journaled first (see `TableJournal`).
///
/// It relies on how `TransferTableTransaction` uses a backend: a capture (`probe`), writes of
/// tables derived from it, and finally a write of the captured table itself, which restores it.
public final class JournaledTransferTable: TransferTableBackend, @unchecked Sendable {
    private let inner: any TransferTableBackend
    private let identity: String
    private let journal: TableJournal
    private let lock = NSLock()
    private var original: DisplayTransferSnapshot?

    public init(_ inner: any TransferTableBackend, identity: String, journal: TableJournal) {
        self.inner = inner
        self.identity = identity
        self.journal = journal
    }

    /// The display's original table. When the display still shows what D65 last wrote, that is the
    /// recorded original, not what is on the screen.
    public func probe() throws -> DisplayTransferSnapshot {
        let current = try inner.probe()
        var captured = current
        if let entry = journal.entry(for: identity) {
            if TableJournal.matches(current, entry.written) {
                captured = entry.original.snapshot(displayID: current.displayID)
            } else {
                try? journal.clear(identity: identity)
            }
        }
        lock.withLock { original = captured }
        return captured
    }

    public func restore(_ snapshot: DisplayTransferSnapshot) throws {
        let original = lock.withLock { self.original }
        if
            let original, original.red == snapshot.red, original.green == snapshot.green,
            original.blue == snapshot.blue
        {
            try inner.restore(snapshot)
            // The display is restored; a record left behind reads as superseded next time, so this
            // must not turn a successful restoration into a reported failure.
            try? journal.clear(identity: identity)
        } else {
            // Write-ahead: if the process dies after the write, the next run still knows the original.
            let recorded: DisplayTransferSnapshot = if let original {
                original
            } else {
                try inner.probe()
            }
            try journal.record(identity: identity, original: recorded, written: snapshot)
            try inner.restore(snapshot)
        }
    }
}

/// For platforms whose transfer tables outlive the process: Windows keeps a gamma ramp after D65
/// exits or crashes, so the next run would otherwise capture D65's own correction as the display's
/// original and apply the correction on top of it.
///
/// Before every write that changes a display, the journal records that display's original table
/// and the table being written, on disk. A later capture that finds the written table still on the
/// display uses the recorded original instead, and `recoverLeftovers` puts the original back.
public final class TableJournal: @unchecked Sendable {
    public struct Table: Codable, Equatable, Sendable {
        public var red: [Double]
        public var green: [Double]
        public var blue: [Double]

        public init(_ snapshot: DisplayTransferSnapshot) {
            red = snapshot.red
            green = snapshot.green
            blue = snapshot.blue
        }

        public func snapshot(displayID: UInt32) -> DisplayTransferSnapshot {
            DisplayTransferSnapshot(displayID: displayID, red: red, green: green, blue: blue)
        }
    }

    public struct Entry: Codable, Equatable, Sendable {
        /// The display's table before D65 changed it.
        public var original: Table
        /// What D65 last wrote.
        public var written: Table
    }

    public enum Recovery: Equatable, Sendable {
        /// D65's table was still on the display; the original is back.
        case restored(identity: String)
        /// The display shows something else now (a reset, another app): D65's record is dropped.
        case superseded(identity: String)
    }

    private struct File: Codable {
        var schemaVersion = 1
        var entries: [String: Entry]
    }

    public let url: URL

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    public var identities: [String] {
        lock.withLock { Array(entries.keys).sorted() }
    }

    public init(url: URL) {
        self.url = url
        if
            let data = try? Data(contentsOf: url),
            let file = try? JSONDecoder().decode(File.self, from: data), file.schemaVersion == 1
        {
            entries = file.entries
        }
    }

    /// Whether `current` is what D65 wrote, allowing for the display's 16-bit quantization.
    public static func matches(_ current: DisplayTransferSnapshot, _ table: Table) -> Bool {
        func same(_ a: [Double], _ b: [Double]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= 1.5 / 65_535 }
        }
        return same(current.red, table.red) && same(current.green, table.green) && same(current.blue, table.blue)
    }

    public func entry(for identity: String) -> Entry? {
        lock.withLock { entries[identity] }
    }

    /// Record a write before it reaches the display.
    public func record(identity: String, original: DisplayTransferSnapshot, written: DisplayTransferSnapshot) throws {
        try lock.withLock {
            entries[identity] = Entry(original: Table(original), written: Table(written))
            try save()
        }
    }

    /// The display holds no table of D65's any more.
    public func clear(identity: String) throws {
        try lock.withLock {
            guard entries.removeValue(forKey: identity) != nil else {
                return
            }
            try save()
        }
    }

    /// Settle every recorded display that is online: put the original back where D65's table is
    /// still showing, and forget the record where it isn't. Offline displays keep their record, so
    /// a capture when they return still sees through a table that survived.
    public func recoverLeftovers(
        online identities: [String],
        table: (String) -> (any TransferTableBackend)?,
    ) -> [Recovery] {
        var outcome: [Recovery] = []
        for identity in self.identities where identities.contains(identity) {
            guard
                let entry = entry(for: identity), let backend = table(identity),
                let current = try? backend.probe()
            else {
                continue
            }
            if Self.matches(current, entry.written) {
                guard (try? backend.restore(entry.original.snapshot(displayID: current.displayID))) != nil
                else {
                    continue
                }
                outcome.append(.restored(identity: identity))
            } else {
                outcome.append(.superseded(identity: identity))
            }
            try? clear(identity: identity)
        }
        return outcome
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(File(entries: entries)).write(to: url, options: .atomic)
    }
}

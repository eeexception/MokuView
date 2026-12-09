import Foundation

/// Thread-safe counters fed by scan tasks and read by the UI a few times per second.
final class ScanProgress: @unchecked Sendable {
    struct Snapshot: Equatable {
        var bytes: Int64 = 0
        var files: Int = 0
        var directories: Int = 0
        var unreadable: Int = 0
    }

    private let lock = NSLock()
    private var snap = Snapshot()
    private var _lastPath: String?

    /// Records one scanned directory.
    func add(bytes: Int64, files: Int, path: String? = nil) {
        lock.lock()
        snap.bytes += bytes
        snap.files += files
        snap.directories += 1
        if let path { _lastPath = path }
        lock.unlock()
    }

    /// Records a directory that could not be read (usually missing permission).
    func addUnreadable() {
        lock.lock()
        snap.unreadable += 1
        lock.unlock()
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return snap
    }

    /// The most recently reported directory, if any.
    func lastPath() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return _lastPath
    }
}

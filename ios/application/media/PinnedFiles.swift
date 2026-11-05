import DeappjeCore
import Foundation

/// Files kept in memory, by name: where a test's phone, or a phone whose
/// disk cannot be used, keeps what it pins. The app's own are on disk
/// (`FileStorage`, the same seam the core's store is written through, in a
/// directory of its own).
public final class MemoryFiles: Storage, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]

    public init() {}

    public func get(key: String) -> Data? {
        lock.withLock { files[key] }
    }

    public func put(key: String, value: Data) {
        lock.withLock { files[key] = value }
    }

    public func delete(key: String) {
        lock.withLock { _ = files.removeValue(forKey: key) }
    }

    public func keys(prefix: String) -> [String] {
        lock.withLock { files.keys.filter { $0.hasPrefix(prefix) }.sorted() }
    }
}

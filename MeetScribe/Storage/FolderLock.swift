import Darwin
import Foundation

/// Exclusive advisory lock (flock) on a recording folder, held by whoever is
/// recording or saving it. Crash recovery only touches folders it can lock, so it can
/// never finalise (and delete the raw audio of) a meeting that another MeetScribe
/// process, or this one, is still recording or saving. The kernel drops the lock when
/// the owning process dies, which is exactly when recovery should take over.
final class FolderLock: @unchecked Sendable {
    static let fileName = ".meetscribe.lock"

    let folder: URL
    private let lock = NSLock()
    private var descriptor: Int32

    /// Returns nil when the folder is already locked (by any process, including this
    /// one through another FolderLock) or the lock file cannot be created.
    init?(folder: URL) {
        let path = folder.appendingPathComponent(Self.fileName).path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        self.folder = folder
        descriptor = fd
    }

    func release() {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }

    deinit {
        release()
    }
}

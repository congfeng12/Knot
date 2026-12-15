import Darwin
import Foundation

/// Process-wide single-instance guard.
///
/// LaunchServices normally reuses a running `.app`, but two copies of the
/// executable (for example `open -n`, a debug build opened beside the release
/// build, or a stale window-restoration launch) can still create two processes.
/// An exclusive `flock` is atomic across processes and is released by the
/// kernel when the process exits, so a crash cannot leave a permanent lock.
final class SingleInstanceLock {
    private var descriptor: Int32 = -1

    deinit {
        if descriptor >= 0 {
            _ = flock(descriptor, LOCK_UN)
            _ = close(descriptor)
        }
    }

    /// Returns `true` when this process owns the lock. A second process gets
    /// `false` and should activate the existing app before exiting.
    func acquire() -> Bool {
        guard descriptor < 0 else { return true }
        let path = Self.lockFilePath()
        descriptor = open(path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else {
            // A read-only home directory must not make the app unusable.
            return true
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            _ = close(descriptor)
            descriptor = -1
            return false
        }

        _ = ftruncate(descriptor, 0)
        let pid = "\(getpid())\n"
        _ = pid.withCString { pointer in
            write(descriptor, pointer, strlen(pointer))
        }
        return true
    }

    private static func lockFilePath() -> String {
        let fileManager = FileManager.default
        if let support = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first {
            let directory = support.appendingPathComponent("Knot", isDirectory: true)
            if (try? fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )) != nil {
                return directory.appendingPathComponent("single-instance.lock").path
            }
        }
        return fileManager.temporaryDirectory
            .appendingPathComponent("com.knot.gitclient.single-instance.lock")
            .path
    }
}
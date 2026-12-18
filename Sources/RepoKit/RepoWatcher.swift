import Foundation
import CoreServices

/// Recursive file-system watcher for a repository.
///
/// Uses CoreServices FSEvents (`FSEventStreamCreate`) so a single stream covers
/// an entire directory tree — watching the working tree and the `.git`
/// directory costs the same as watching one folder. Events are delivered on a
/// private serial queue and coalesced by a trailing-edge debounce before the
/// handler runs, so bursts (checkout, rebase, package builds) trigger a single
/// refresh.
///
/// `start()` and `stop()` are idempotent and safe to call from any thread; the
/// deinitializer stops a running stream.
public final class RepoWatcher: @unchecked Sendable {
    private let watchPaths: [String]
    private let latency: TimeInterval
    private let debounce: TimeInterval
    private let handler: @Sendable ([String]) -> Void

    /// Serial queue used both as the FSEvents delivery queue and for debouncing.
    private let queue = DispatchQueue(label: "com.knot.repowatcher", qos: .utility)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let lock = NSLock()

    private var stream: FSEventStreamRef?
    private var pendingNotification: DispatchWorkItem?
    private var pendingPaths: Set<String> = []
    private var active = false

    public convenience init(
        watchPaths: [URL],
        latency: TimeInterval = 0.1,
        debounce: TimeInterval = 0.05,
        handler: @escaping @Sendable () -> Void
    ) {
        self.init(
            watchPaths: watchPaths,
            latency: latency,
            debounce: debounce,
            pathsHandler: { _ in handler() }
        )
    }

    /// Variant that receives the coalesced set of changed paths so callers can
    /// distinguish `.git` metadata changes from work-tree edits.
    public init(
        watchPaths: [URL],
        latency: TimeInterval = 0.1,
        debounce: TimeInterval = 0.05,
        pathsHandler: @escaping @Sendable ([String]) -> Void
    ) {
        self.watchPaths = watchPaths.map { $0.standardizedFileURL.path }
        self.latency = max(latency, 0)
        self.debounce = max(debounce, 0)
        self.handler = pathsHandler
        queue.setSpecific(key: queueKey, value: 1)
    }

    /// Starts the event stream. No-op when already running or when none of the
    /// watched paths exist.
    public func start() {
        lock.lock()
        // Idempotent: an active stream (or one being started) wins.
        guard stream == nil, !active else {
            lock.unlock()
            return
        }
        let existingPaths = watchPaths.filter { FileManager.default.fileExists(atPath: $0) }
        guard !existingPaths.isEmpty else {
            lock.unlock()
            return
        }

        // The stream owns a small box, not `self`. The box only weakly
        // references the watcher, so a stream that outlives the watcher cannot
        // resurrect it, and the release callback breaks the retain cycle.
        let box = ContextBox(watcher: self)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(box).toOpaque(),
            retain: nil,
            release: { info in
                guard let info else { return }
                Unmanaged<ContextBox>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )
        guard let newStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            RepoWatcher.eventCallback,
            &context,
            existingPaths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            // FSEventStreamCreate did not take ownership of the context.
            if let info = context.info {
                Unmanaged<ContextBox>.fromOpaque(info).release()
            }
            lock.unlock()
            return
        }

        FSEventStreamSetDispatchQueue(newStream, queue)
        guard FSEventStreamStart(newStream) else {
            FSEventStreamInvalidate(newStream)
            FSEventStreamRelease(newStream)
            lock.unlock()
            return
        }

        stream = newStream
        active = true
        lock.unlock()
    }

    /// Stops the stream and cancels any pending debounced notification.
    public func stop() {
        lock.lock()
        active = false
        let stream = self.stream
        self.stream = nil
        let pending = pendingNotification
        pendingNotification = nil
        lock.unlock()

        pending?.cancel()
        lock.lock()
        pendingPaths.removeAll()
        lock.unlock()
        guard let stream else { return }
        // Calling `queue.sync` from the FSEvents callback queue deadlocks.
        // If we are already on that queue, append the teardown behind the
        // current callback; otherwise drain in-flight callbacks first.
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            // FSEventStreamRef is an OpaquePointer and not Sendable. Carry its
            // bit pattern through the @Sendable closure instead.
            let rawStream = UInt(bitPattern: stream)
            queue.async {
                if let stream = OpaquePointer(bitPattern: rawStream) {
                    RepoWatcher.tearDown(stream)
                }
            }
        } else {
            queue.sync { RepoWatcher.tearDown(stream) }
        }
    }

    deinit {
        stop()
    }

    // MARK: - Internals

    /// C callback trampoline. `info` points at a retained `ContextBox`; the
    /// box's weak watcher may already be nil during shutdown.
    private static let eventCallback: FSEventStreamCallback = { _, info, _, eventPaths, _, _ in
        guard let info else { return }
        let box = Unmanaged<ContextBox>.fromOpaque(info).takeUnretainedValue()
        let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
        box.watcher?.scheduleNotification(paths: paths)
    }

    private static func tearDown(_ stream: FSEventStreamRef) {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    /// Coalesces a burst of events into one trailing-edge handler call.
    private func scheduleNotification(paths: [String]) {
        lock.lock()
        guard active else {
            lock.unlock()
            return
        }
        pendingNotification?.cancel()
        pendingPaths.formUnion(paths)
        let workItem = DispatchWorkItem { [weak self] in
            self?.fireNotification()
        }
        pendingNotification = workItem
        lock.unlock()

        queue.asyncAfter(deadline: .now() + debounce, execute: workItem)
    }

    private func fireNotification() {
        lock.lock()
        guard active else {
            lock.unlock()
            return
        }
        pendingNotification = nil
        let paths = Array(pendingPaths)
        pendingPaths.removeAll()
        lock.unlock()
        handler(paths)
    }
}


/// FSEvents context payload. The stream retains this box; the box does not
/// retain the watcher, avoiding a stream ↔ watcher cycle.
private final class ContextBox {
    weak var watcher: RepoWatcher?

    init(watcher: RepoWatcher) {
        self.watcher = watcher
    }
}

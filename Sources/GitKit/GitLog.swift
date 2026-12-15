import Foundation

/// Optional bridge from GitKit to the app's file logger.
///
/// GitKit is a library and must not depend on the executable target. The app
/// installs a sink once at launch; self-tests and other embedders simply leave
/// it unset. Calls are intentionally cheap and never throw.
public enum GitLog {
    private final class SinkBox: @unchecked Sendable {
        private let lock = NSLock()
        private var sink: (@Sendable (String) -> Void)?

        func set(_ sink: (@Sendable (String) -> Void)?) {
            lock.lock()
            self.sink = sink
            lock.unlock()
        }

        func write(_ message: String) {
            lock.lock()
            let sink = self.sink
            lock.unlock()
            sink?(message)
        }
    }

    private static let box = SinkBox()

    /// Installs the app's log sink. Passing `nil` disables GitKit logging.
    public static func setSink(_ sink: (@Sendable (String) -> Void)?) {
        box.set(sink)
    }

    /// Records one already-redacted, human-readable Git event.
    public static func record(_ message: String) {
        box.write(message)
    }
}
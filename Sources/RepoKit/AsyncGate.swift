import Foundation

/// A small async mutex used to keep Git *write* operations serialized.
///
/// `RepoSession` is an actor, but actors are reentrant: every `await` inside a
/// write method lets another queued call enter and start a second `git`
/// process against the same index/work tree. This gate makes the critical
/// section explicit without blocking an executor thread.
actor AsyncGate {
    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !isLocked {
            isLocked = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            isLocked = false
        } else {
            // Keep `isLocked == true` and hand ownership to the next waiter.
            waiters.removeFirst().resume()
        }
    }
}
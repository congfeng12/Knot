import Foundation

/// A small async mutex used to serialize Git writes and snapshot publication.
///
/// `RepoSession` is an actor, but actors are reentrant: every `await` inside a
/// write method lets another queued call enter and start a second `git`
/// process against the same index/work tree. This gate makes the critical
/// section explicit without blocking an executor thread, and cancels waiters
/// promptly when their task is cancelled.
actor AsyncGate {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private var isLocked = false
    private var waiters: [Waiter] = []

    /// Acquires the gate. If this task is cancelled while waiting, throws
    /// `CancellationError` and removes itself from the wait queue without
    /// running the critical section.
    func acquire() async throws {
        try Task.checkCancellation()
        if !isLocked {
            isLocked = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append(Waiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
        // The onCancel hop is asynchronous. If release() handed ownership to
        // this waiter just before cancelWaiter ran, it is now marked locked;
        // hand it to the next waiter (or unlock) before throwing.
        if Task.isCancelled {
            release()
            throw CancellationError()
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    func release() {
        while !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            // Keep `isLocked == true` and hand ownership to the next waiter.
            waiter.continuation.resume(returning: ())
            return
        }
        isLocked = false
    }
}

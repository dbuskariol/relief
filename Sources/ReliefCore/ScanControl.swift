import Foundation

public enum ScanControlState: Equatable, Sendable {
    case running
    case paused
    case cancelled
}

/// A cooperative pause gate shared by every bounded scan worker.
///
/// Pausing keeps the traversal queue, completed metadata, and active worker
/// tasks alive. Resuming continues the same scan rather than restarting it.
public actor ScanControl {
    private var state: ScanControlState = .running
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var pausedAt: ContinuousClock.Instant?
    private var accumulatedPause: Duration = .zero

    public init() {}

    public var currentState: ScanControlState {
        state
    }

    public func pause() {
        guard state == .running else { return }
        state = .paused
        pausedAt = .now
    }

    public func resume() {
        guard state == .paused else { return }
        finishPauseInterval()
        state = .running
        releaseAllWaiters()
    }

    public func cancel() {
        finishPauseInterval()
        state = .cancelled
        releaseAllWaiters()
    }

    public func activeElapsed(since start: ContinuousClock.Instant) -> TimeInterval {
        let now = ContinuousClock.now
        var paused = accumulatedPause
        if let pausedAt {
            paused += now - pausedAt
        }
        let duration = max(now - start - paused, .zero)
        let components = duration.components
        return Double(components.seconds)
            + Double(components.attoseconds) / 1_000_000_000_000_000_000
    }

    public func checkpoint() async throws {
        try Task.checkCancellation()
        while state == .paused {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if state == .paused {
                        waiters[id] = continuation
                    } else {
                        continuation.resume()
                    }
                }
            } onCancel: {
                Task { await self.releaseWaiter(id) }
            }
            try Task.checkCancellation()
        }
        if state == .cancelled {
            throw CancellationError()
        }
    }

    private func releaseWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume()
    }

    private func finishPauseInterval() {
        if let pausedAt {
            accumulatedPause += ContinuousClock.now - pausedAt
            self.pausedAt = nil
        }
    }

    private func releaseAllWaiters() {
        // Copy before mutating the dictionary. A collection view must never
        // outlive the storage mutation while multiple workers are suspended.
        let continuations = Array(waiters.values)
        waiters.removeAll(keepingCapacity: true)
        for continuation in continuations {
            continuation.resume()
        }
    }
}

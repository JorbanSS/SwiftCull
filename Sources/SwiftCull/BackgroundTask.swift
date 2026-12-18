import Foundation

/// Shared helpers for running work away from the main actor.
///
/// `BackgroundTask.run` / `BackgroundTask.perform` forward cancellation from
/// the calling task to the detached worker, so callers only need to cancel
/// their own task.
enum BackgroundTask {
    /// Runs throwing work off the main actor and forwards cancellation.
    static func run<Value: Sendable>(
        priority: TaskPriority = .utility,
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let worker = Task.detached(priority: priority) {
            try Task.checkCancellation()
            return try await operation()
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// Runs non-throwing work off the main actor and forwards cancellation.
    static func perform<Value: Sendable>(
        priority: TaskPriority = .utility,
        _ operation: @escaping @Sendable () async -> Value
    ) async -> Value {
        let worker = Task.detached(priority: priority, operation: operation)
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// Starts detached work and returns its handle for cancellation.
    @discardableResult
    static func launch<Value: Sendable>(
        priority: TaskPriority = .utility,
        _ operation: @escaping @Sendable () async -> Value
    ) -> Task<Value, Never> {
        Task.detached(priority: priority, operation: operation)
    }
}

/// A main-actor debounce slot. Scheduling replaces and cancels earlier work;
/// the latest operation runs after `delay` unless cancelled first.
@MainActor
final class DebouncedTask {
    private var task: Task<Void, Never>?
    private var generation = 0

    var isScheduled: Bool { task != nil }

    func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
    }

    func schedule(after delay: Duration = .zero,
                  _ operation: @escaping @MainActor @Sendable () async -> Void) {
        cancel()
        let token = generation
        task = Task { [weak self] in
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            guard let self, !Task.isCancelled, self.generation == token else { return }
            await operation()
            guard self.generation == token else { return }
            self.task = nil
        }
    }
}

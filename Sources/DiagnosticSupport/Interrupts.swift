import Darwin
import Dispatch

/// Cancels a diagnostic on SIGINT or SIGTERM, then waits for it to clean up.
/// Returns the signal number if a signal ended the operation.
///
/// Signal handlers are process-wide. Use only one interrupt scope at a time.
public func withInterrupts(operation: @escaping @Sendable () async throws -> Void) async throws -> Int32? {
    let (signals, continuation) = AsyncStream<Int32>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let sources = [SIGINT, SIGTERM].map { number in
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { continuation.yield(number) }
        // Dispatch observes the signal while the default action is suppressed.
        let previous = signal(number, SIG_IGN)
        source.activate()
        return (source, number, previous)
    }
    defer {
        for (source, number, previous) in sources {
            source.cancel()
            signal(number, previous)
        }
        continuation.finish()
    }

    return try await withThrowingTaskGroup(of: Int32?.self) { group in
        group.addTask {
            do {
                try await operation()
            } catch is CancellationError where Task.isCancelled {
                // The diagnostic has finished its cancellation cleanup.
            }
            return nil
        }
        group.addTask {
            for await number in signals { return number }
            return nil
        }
        let first = try await group.next() ?? nil
        group.cancelAll()
        while let _ = try await group.next() {}
        return first
    }
}

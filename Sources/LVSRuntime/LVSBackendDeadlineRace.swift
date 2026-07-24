import Foundation
import LVSCore

final class LVSBackendDeadlineRace: Sendable {
    private enum Outcome: Sendable {
        case completed(LVSExecutionResult)
        case timedOut
    }

    func run(
        timeoutSeconds: Double,
        timeoutError: @autoclosure @escaping @Sendable () -> any Error,
        operation: @escaping @Sendable () async throws -> LVSExecutionResult
    ) async throws -> LVSExecutionResult {
        try await withThrowingTaskGroup(of: Outcome.self) { group in
            group.addTask {
                .completed(try await operation())
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeoutSeconds))
                return .timedOut
            }
            guard let outcome = try await group.next() else {
                throw CancellationError()
            }
            group.cancelAll()
            switch outcome {
            case .completed(let result):
                return result
            case .timedOut:
                // Structured concurrency does not leave the backend task detached.
                // Exiting this scope drains the cancelled operation before timeout
                // is reported to the caller.
                throw timeoutError()
            }
        }
    }
}

import Foundation

/// Runs work on several threads, where each piece can add more.
final class WorkQueue<Work: Sendable>: @unchecked Sendable {
    /// Fixed, because the worker's sandbox doesn't let it ask for the number of processor cores.
    private static var threads: Int { 8 }

    private let condition = NSCondition()
    private var waiting: [Work] = []
    private var running = 0
    private var isCancelled = false

    func add(_ work: Work) {
        condition.withLock {
            waiting.append(work)
            condition.signal()
        }
    }

    func cancel() {
        condition.withLock {
            isCancelled = true
            condition.broadcast()
        }
    }

    /// Returns when all work is done.
    func run(_ perform: @Sendable (Work) -> Void) {
        DispatchQueue.concurrentPerform(iterations: Self.threads) { _ in
            while let work = next() {
                perform(work)
                condition.withLock {
                    running -= 1
                    if running == 0, waiting.isEmpty { condition.broadcast() }
                }
            }
        }
    }

    private func next() -> Work? {
        condition.withLock {
            while waiting.isEmpty, running > 0, !isCancelled { condition.wait() }
            guard !isCancelled, let work = waiting.popLast() else { return nil }
            running += 1
            return work
        }
    }
}

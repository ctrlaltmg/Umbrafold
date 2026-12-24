import Foundation

/// Starts the worker and gets its report.
public struct WorkerProcess: Sendable {
    let executable: URL

    /// The worker sits next to the app's own program.
    public init(executable: URL = Bundle.main.bundleURL.appending(path: "Contents/MacOS/umbrafold-worker")) {
        self.executable = executable
    }

    /// Syncs a pair. Cancelling the task stops the worker.
    func sync(_ pair: SyncPair, changes: Set<String>?, allowsDeletions: Bool = false) async -> SyncReport {
        await run(pair) { job in
            job.keepsDeleted = pair.keepDeleted
            job.maxDeletions = allowsDeletions || pair.maxDeletions == 0 ? nil : pair.maxDeletions
            job.today = Self.day(Date())
            job.oldestKept = Self.day(Date(timeIntervalSinceNow: -30 * 86400))
            if let changes {
                let source = job.source
                job.changes = changes
                job.scope = ChangePlanner.scope(for: changes) { folder in
                    var info = stat()
                    return lstat(source + "/" + folder, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
                }
            }
            // An empty source is only copied when that's been approved, whatever the limit.
            job.allowsEmptySource = allowsDeletions
        }
    }

    /// Finds out how many items mirroring would delete, without changing anything.
    public func previewDeletions(for pair: SyncPair) async -> SyncReport {
        await run(pair) { $0.isPreview = true }
    }

    private func run(_ pair: SyncPair, configure: @escaping @Sendable (inout SyncJob) -> Void) async -> SyncReport {
        let process = Process()
        let started = Started()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Reaching a network disk can take long, so nothing here runs on the main thread.
                DispatchQueue.global(qos: .userInitiated).async {
                    guard let source = Paths.resolved(pair.source) else {
                        return continuation.resume(returning: SyncReport(failure: .sourceMissing))
                    }
                    guard let destination = Paths.resolved(pair.destination) else {
                        return continuation.resume(returning: SyncReport(failure: .destinationMissing))
                    }
                    // Checked every time, since a folder can be replaced by a link to another one.
                    do throws(PairProblem) {
                        try PairValidator.check(source: source, destination: destination, others: [])
                    } catch {
                        return continuation.resume(returning: SyncReport(failure: .other(error.localizedDescription)))
                    }
                    var job = SyncJob(
                        source: source,
                        destination: destination,
                        excludes: pair.excludes,
                        mirrorsDeletions: pair.mirrorDeletions
                    )
                    configure(&job)
                    continuation.resume(returning: run(process, job, started))
                }
            }
        } onCancel: {
            started.cancel(process)
        }
    }

    private func run(_ process: Process, _ job: SyncJob, _ started: Started) -> SyncReport {
        let input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.environment = [:]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        // A worker that ends early must not take the app with it.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try started.start(process)
            try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(job))
            try input.fileHandleForWriting.close()
            let data = try output.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            return try JSONDecoder().decode(SyncReport.self, from: data)
        } catch {
            return SyncReport(failure: .other("The copy stopped unexpectedly."))
        }
    }

    private static func day(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    /// Makes sure that a worker is either stopped or never started, whenever the cancellation comes.
    private final class Started: @unchecked Sendable {
        private let lock = NSLock()
        private var isCancelled = false

        func start(_ process: Process) throws {
            try lock.withLock {
                if isCancelled { throw CancellationError() }
                try process.run()
            }
        }

        func cancel(_ process: Process) {
            lock.withLock {
                isCancelled = true
                if process.isRunning { process.terminate() }
            }
        }
    }
}

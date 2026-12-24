import Foundation
import Observation

/// Keeps one pair in sync: watches the source, and has the worker copy what changed.
@MainActor
@Observable
public final class SyncEngine {
    public enum State: Equatable {
        case upToDate
        case syncing
        case paused
        /// A folder isn't there, such as one on a disk that's not connected. Checked again by itself.
        case waiting(String)
        /// Nothing is deleted from the copy until the user approves. Copying goes on.
        case needsApproval(String)
        /// Tried again by itself.
        case failed(String)
    }

    /// How long to wait after a change, so that the several writes of one save become one sync.
    static let settleTime = 0.4
    /// The longest to wait when changes never stop, such as in a file that's written all the time.
    static let longestSettleTime = 3.0
    /// How often everything is checked, in case a change was missed.
    static let fullCheckInterval = 600.0
    static let retryDelays = [3.0, 10, 30, 60, 300]
    /// Remembering more changes than this costs more than checking everything.
    static let maxRememberedChanges = 10_000

    public private(set) var pair: SyncPair
    public private(set) var state = State.upToDate
    public private(set) var lastSync: Date?
    /// Failures in a row.
    public private(set) var failures = 0

    @ObservationIgnored private let worker: WorkerProcess
    @ObservationIgnored private var rules: ExcludeRules
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var fullCheckTimer: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var showing: Task<Void, Never>?

    @ObservationIgnored private var changes: Set<String> = []
    @ObservationIgnored private var firstChange: ContinuousClock.Instant?
    @ObservationIgnored private var needsEverything = true
    @ObservationIgnored private var allowsDeletionsOnce = false
    /// Set once the folders turn out to be unsafe. Nothing starts a sync after that.
    @ObservationIgnored private var isRefused = false
    /// Why deletions wait for approval.
    @ObservationIgnored private var approvalReason: String?

    public init(pair: SyncPair, worker: WorkerProcess = WorkerProcess()) {
        self.pair = pair
        self.worker = worker
        rules = ExcludeRules(pair.excludes)
    }

    // MARK: - Control

    public func start() {
        guard !isRefused else { return }
        guard !pair.isPaused else {
            state = .paused
            return
        }
        failures = 0
        fullCheckTimer?.cancel()
        fullCheckTimer = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(Self.fullCheckInterval), tolerance: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                self.syncEverything()
            }
        }
        syncEverything()
    }

    public func stop() {
        watcher?.stop()
        watcher = nil
        for task in [timer, fullCheckTimer, running, showing] { task?.cancel() }
        running = nil
    }

    /// Doesn't sync this pair at all, because its folders aren't safe to use.
    public func refuse(because reason: String) {
        stop()
        isRefused = true
        state = .failed(reason)
        Log.write("[\(pair.name)] refused: \(reason)")
    }

    /// Applies changed settings, and syncs with them.
    public func update(_ pair: SyncPair) {
        guard pair != self.pair, !isRefused else { return }
        Log.write("[\(pair.name)] settings changed")
        stop()
        self.pair = pair
        rules = ExcludeRules(pair.excludes)
        approvalReason = nil
        state = .upToDate
        start()
    }

    /// Checks everything, after an optional delay in seconds.
    public func syncEverything(after delay: Double = 0) {
        needsEverything = true
        schedule(after: delay)
    }

    /// Goes ahead with the deletions that wait for approval, once.
    public func approveDeletions() {
        Log.write("[\(pair.name)] deletions approved")
        allowsDeletionsOnce = true
        approvalReason = nil
        syncEverything()
    }

    // MARK: - Syncing

    private func schedule(after delay: Double) {
        guard !pair.isPaused, !isRefused else { return }
        timer?.cancel()
        timer = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            self?.syncNow()
        }
    }

    private func syncNow() {
        // A running sync looks for new changes when it's done.
        guard running == nil, needsEverything || !changes.isEmpty else { return }
        let changes = needsEverything ? nil : self.changes
        let allowsDeletions = allowsDeletionsOnce
        self.changes = []
        firstChange = nil
        needsEverything = false
        allowsDeletionsOnce = false

        let pair = pair, worker = worker, start = ContinuousClock.now
        // Most syncs are over in a blink. Showing them would only make the icon flicker.
        showing = Task { [weak self] in
            if let self, self.lastSync != nil || self.failures > 0 { try? await Task.sleep(for: .milliseconds(300)) }
            if !Task.isCancelled { self?.state = .syncing }
        }
        running = Task { [weak self] in
            // Watching starts before the first check, so nothing falls in between.
            await self?.watch()
            guard !Task.isCancelled else { return }
            let report = await worker.sync(pair, changes: changes, allowsDeletions: allowsDeletions)
            guard !Task.isCancelled, let self else { return }
            self.showing?.cancel()
            self.running = nil
            self.finish(report, checkedEverything: changes == nil, allowed: allowsDeletions, took: .now - start)
        }
    }

    private func finish(_ report: SyncReport, checkedEverything: Bool, allowed: Bool, took time: Duration) {
        if let failure = report.failure {
            // Nothing is lost: everything is checked on the next try. An approval isn't kept for later, when it
            // could apply to other files.
            switch failure {
            case .busy:
                allowsDeletionsOnce = allowed
                return syncEverything(after: 1)
            case .sourceMissing:
                watcher?.stop()
                watcher = nil
                state = .waiting("Waiting for “\(pair.name)”")
            case .destinationMissing:
                state = .waiting("Waiting for “\(pair.place)”")
            case .other(let message):
                state = .failed(message)
                Log.write("[\(pair.name)] failed: \(message)")
            }
            return retry()
        }
        if report.needsEverything { return syncEverything() }

        lastSync = Date()
        if report.isSourceEmpty {
            approvalReason = "The folder is empty, but its copy isn't"
        } else if report.pendingDeletions > 0 {
            approvalReason = "\(report.pendingDeletions.formatted()) deletions need your OK"
        } else if checkedEverything {
            approvalReason = nil
        }
        if report.copied > 0 || report.deleted > 0 || report.pendingDeletions > 0 {
            let duration = time.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))
            let waiting = report.pendingDeletions > 0 ? ", \(report.pendingDeletions) deletions need approval" : ""
            Log.write("[\(pair.name)] copied \(report.copied), deleted \(report.deleted)\(waiting) (\(duration))")
        }

        if report.problemCount > 0 {
            let items = report.problemCount == 1 ? "1 item" : "\(report.problemCount) items"
            state = .failed("\(items) couldn't be copied")
            for problem in report.problems { Log.write("[\(pair.name)] \(problem)") }
            return retry()
        }
        failures = 0
        state = approvalReason.map(State.needsApproval) ?? .upToDate
        if needsEverything || !changes.isEmpty { schedule(after: needsEverything ? 0 : Self.settleTime) }
    }

    private func retry() {
        let delay = Self.retryDelays[min(failures, Self.retryDelays.count - 1)]
        failures += 1
        syncEverything(after: delay)
    }

    // MARK: - Watching

    private func watch() async {
        guard watcher == nil else { return }
        let source = pair.source
        guard let root = await Task.detached(operation: { Paths.resolved(source) }).value, !Task.isCancelled else {
            return
        }
        watcher = FolderWatcher(root: root) { [weak self] change in self?.handle(change) }
        if watcher == nil { Log.write("[\(pair.name)] can't be watched, so it's only checked every 10 minutes") }
    }

    private func handle(_ change: FolderWatcher.Change) {
        switch change {
        case .unknown: needsEverything = true
        case .items(let paths):
            let relevant = paths.filter { !rules.skipsAnyPart(of: $0) }
            if relevant.isEmpty { return }
            changes.formUnion(relevant)
            if changes.count > Self.maxRememberedChanges { needsEverything = true }
        }
        if needsEverything { changes = [] }

        let first = firstChange ?? .now
        firstChange = first
        let waited = (ContinuousClock.now - first) / .seconds(1)
        schedule(after: max(0, min(Self.settleTime, Self.longestSettleTime - waited)))
    }
}

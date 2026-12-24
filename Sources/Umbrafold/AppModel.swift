import SwiftUI
import UmbrafoldCore

/// The pairs, their engines and what the user can do with them.
@MainActor
@Observable
final class AppModel {
    enum Status {
        case upToDate, syncing, paused, needsAttention, empty

        var title: String {
            switch self {
            case .upToDate: "Everything is up to date"
            case .syncing: "Copying changes…"
            case .paused: "Paused"
            case .needsAttention: "Needs your attention"
            case .empty: "No folders yet"
            }
        }
        var symbol: String {
            switch self {
            case .upToDate, .empty: "folder.fill"
            case .syncing: "arrow.triangle.2.circlepath"
            case .paused: "pause.circle"
            case .needsAttention: "exclamationmark.triangle.fill"
            }
        }
    }

    private(set) var engines: [SyncEngine] = []
    /// Why the settings can't be used. They're then never written, to keep what's in the file.
    private(set) var settingsProblem: String?
    var notifies = true { didSet { if notifies != oldValue { save() } } }

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let worker: WorkerProcess
    @ObservationIgnored private var isLoading = false

    init(store: SettingsStore = SettingsStore(), worker: WorkerProcess = WorkerProcess()) {
        self.store = store
        self.worker = worker
    }

    var status: Status {
        if settingsProblem != nil { return .needsAttention }
        if engines.isEmpty { return .empty }
        if engines.contains(where: { $0.state.needsAttention }) { return .needsAttention }
        if engines.contains(where: { $0.state == .syncing }) { return .syncing }
        return isPaused ? .paused : .upToDate
    }

    var isPaused: Bool { !engines.isEmpty && engines.allSatisfy(\.pair.isPaused) }

    // MARK: - Starting and stopping

    func start() {
        isLoading = true
        defer { isLoading = false }
        do {
            let settings = try store.load()
            notifies = settings.notifies
            for pair in settings.pairs { add(engineFor: pair) }
            Log.write("Umbrafold started")
        } catch {
            settingsProblem = "The settings file can't be read"
            Log.write("The settings file can't be read: \(error)")
        }
    }

    func stop() { for engine in engines { engine.stop() } }

    private func add(engineFor pair: SyncPair) {
        let engine = SyncEngine(pair: pair, worker: worker)
        let others = engines.map(\.pair)
        engines.append(engine)
        observe(engine)
        Task {
            // The file could have been edited by hand, or folders replaced by links to others.
            let problem = await Self.problem(with: pair, others: others)
            guard engines.contains(where: { $0 === engine }) else { return }
            // Folders that aren't there now are waited for.
            if let problem, !problem.isMissingFolder {
                engine.refuse(because: problem.localizedDescription)
            } else {
                engine.start()
            }
        }
    }

    /// Checks on another thread, since a network disk can be slow to answer.
    @concurrent
    nonisolated private static func problem(with pair: SyncPair, others: [SyncPair]) async -> PairProblem? {
        do throws(PairProblem) {
            try PairValidator.check(source: pair.source, destination: pair.destination, others: others)
            return nil
        } catch {
            return error
        }
    }

    private func save() {
        guard !isLoading, settingsProblem == nil else { return }
        var settings = Settings()
        settings.pairs = engines.map(\.pair)
        settings.notifies = notifies
        do {
            try store.save(settings)
        } catch {
            Dialogs.show("Your changes couldn't be saved", error.localizedDescription)
        }
    }

    /// Tells the user when a pair stops working by itself.
    private func observe(_ engine: SyncEngine) {
        let wasFine = !engine.isStuck
        withObservationTracking {
            _ = engine.isStuck
        } onChange: { [weak self, weak engine] in
            Task { @MainActor in
                guard let self, let engine, self.engines.contains(where: { $0 === engine }) else { return }
                if wasFine, engine.isStuck, self.notifies {
                    Notifier.post(title: engine.pair.name, text: engine.state.message ?? "")
                }
                self.observe(engine)
            }
        }
    }

    // MARK: - Actions

    func addFolder() {
        guard settingsProblem == nil,
            let source = Dialogs.chooseFolder("Choose the folder to keep a copy of", button: "Choose"),
            let destination = Dialogs.chooseFolder(
                "Choose where to keep the copy of “\((source as NSString).lastPathComponent)”. A new folder is best.",
                button: "Keep Copy Here"
            )
        else { return }
        let pair = SyncPair(source: source, destination: destination)
        Task {
            if let problem = await Self.problem(with: pair, others: engines.map(\.pair)) {
                return Dialogs.show("These folders can't be used", problem.localizedDescription)
            }
            guard await confirmDeletions(for: pair, action: "Start") else { return }
            if notifies { Notifier.askForPermission() }
            Log.write("[\(pair.name)] added")
            withAnimation(.snappy) { add(engineFor: pair) }
            save()
        }
    }

    func remove(_ engine: SyncEngine) {
        guard
            Dialogs.confirm(
                "Stop syncing “\(engine.pair.name)”?",
                "The folder and its copy stay as they are.",
                button: "Stop Syncing"
            )
        else { return }
        engine.stop()
        Log.write("[\(engine.pair.name)] removed")
        withAnimation(.snappy) { engines.removeAll { $0 === engine } }
        save()
    }

    func update(_ engine: SyncEngine, _ change: (inout SyncPair) -> Void) {
        var pair = engine.pair
        change(&pair)
        engine.update(pair)
        save()
    }

    /// Turning mirroring on can delete files, so that's checked first.
    func setMirroring(_ isOn: Bool, for engine: SyncEngine) {
        guard isOn else { return update(engine) { $0.mirrorDeletions = false } }
        Task {
            if await confirmDeletions(for: engine.pair, action: "Turn On") {
                update(engine) { $0.mirrorDeletions = true }
            }
        }
    }

    func reviewDeletions(for engine: SyncEngine) {
        Task {
            if await confirmDeletions(for: engine.pair, action: "Delete") { engine.approveDeletions() }
        }
    }

    func togglePause() {
        let pause = !isPaused
        for engine in engines { engine.update(engine.pair.with { $0.isPaused = pause }) }
        save()
    }

    func syncEverything(after delay: Double = 0) {
        for engine in engines { engine.syncEverything(after: delay) }
    }

    /// Counts what mirroring would delete right now, and asks if that's anything.
    private func confirmDeletions(for pair: SyncPair, action: String) async -> Bool {
        let report = await worker.previewDeletions(for: pair)
        if report.failure != nil {
            Dialogs.show(
                "The folders couldn't be checked",
                "Nothing was changed. Make sure that both folders are available."
            )
            return false
        }
        let count = report.pendingDeletions
        guard count > 0 else { return true }
        let items = count == 1 ? "1 item" : "\(count.formatted()) items"
        let fate = pair.keepDeleted ? "They're kept in “Umbrafold Archive” for 30 days." : "This can't be undone."
        return Dialogs.confirm(
            "Delete \(items) from the copy?",
            "They're in \(Paths.abbreviated(pair.destination)), but not in \(Paths.abbreviated(pair.source)). \(fate)",
            button: action,
            isDestructive: true
        )
    }
}

extension SyncPair {
    func with(_ change: (inout SyncPair) -> Void) -> SyncPair {
        var pair = self
        change(&pair)
        return pair
    }
}

extension PairProblem {
    var isMissingFolder: Bool { if case .notAFolder = self { true } else { false } }
}

extension SyncEngine {
    /// Whether the user should look at it. A failure that's gone at the next try isn't worth it.
    var isStuck: Bool {
        switch state {
        case .needsApproval: true
        case .failed: failures >= 3
        default: false
        }
    }
}

extension SyncEngine.State {
    var needsAttention: Bool {
        switch self {
        case .needsApproval, .failed: true
        default: false
        }
    }

    var message: String? {
        switch self {
        case .waiting(let message), .needsApproval(let message), .failed(let message): message
        default: nil
        }
    }
}

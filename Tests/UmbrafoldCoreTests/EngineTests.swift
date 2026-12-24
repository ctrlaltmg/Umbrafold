import Foundation
import Testing

@testable import UmbrafoldCore

/// The engine with real file watching, as in the app.
@MainActor
@Suite struct EngineTests {
    private func wait(_ seconds: Double = 15, until condition: () -> Bool) async -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    private func started(_ test: Playground) async -> SyncEngine {
        let engine = SyncEngine(pair: test.pair, worker: worker)
        engine.start()
        _ = await wait { engine.lastSync != nil && engine.state != .syncing }
        return engine
    }

    @Test func followsEveryKindOfChange() async throws {
        let test = Playground()
        test.write("start")
        let engine = await started(test)
        defer { engine.stop() }
        #expect(test.hasCopy("start") && engine.state == .upToDate)

        test.write("deep/er/file", "v1")
        #expect(await wait { test.copy("deep/er/file") == "v1" })
        test.write("deep/er/file", "v2")
        #expect(await wait { test.copy("deep/er/file") == "v2" })
        try FileManager.default.moveItem(atPath: test.source + "/start", toPath: test.source + "/renamed")
        #expect(await wait { test.hasCopy("renamed") && !test.hasCopy("start") })
        try FileManager.default.moveItem(atPath: test.source + "/deep", toPath: test.source + "/moved")
        #expect(await wait { test.copy("moved/er/file") == "v2" && !test.hasCopy("deep") })
        test.remove("moved")
        #expect(await wait { !test.hasCopy("moved") })
        chmod(test.source + "/renamed", 0o600)
        #expect(await wait { info(test.destination + "/renamed").st_mode & 0o777 == 0o600 })
        test.write("node_modules/file")
        test.write("last")
        #expect(await wait { test.hasCopy("last") })
        #expect(!test.hasCopy("node_modules"))
    }

    @Test func keepsUpWithAFileThatNeverRests() async {
        let test = Playground()
        test.write("a/start")
        let engine = await started(test)
        defer { engine.stop() }
        let end = Date(timeIntervalSinceNow: 6)
        var copiedMeanwhile = false
        while Date() < end {
            test.write("a/busy", "\(Date())")
            try? await Task.sleep(for: .milliseconds(50))
            copiedMeanwhile = copiedMeanwhile || test.hasCopy("a/busy")
        }
        #expect(copiedMeanwhile)
    }

    @Test func waitsForMissingFoldersAndRecovers() async throws {
        let test = Playground()
        test.write("file")
        let engine = await started(test)
        defer { engine.stop() }
        let files = FileManager.default
        try files.moveItem(atPath: test.destination, toPath: test.destination + "-away")
        test.write("meanwhile")
        #expect(await wait { engine.state == .waiting("Waiting for “copy”") })
        #expect(!files.fileExists(atPath: test.destination), "it's never created again")
        try files.moveItem(atPath: test.destination + "-away", toPath: test.destination)
        #expect(await wait { test.hasCopy("meanwhile") && engine.state == .upToDate && engine.failures == 0 })

        try files.moveItem(atPath: test.source, toPath: test.source + "-away")
        #expect(await wait { engine.state == .waiting("Waiting for “source”") })
        try files.moveItem(atPath: test.source + "-away", toPath: test.source)
        #expect(await wait { engine.state == .upToDate })
        test.write("after", "watched again")
        #expect(await wait(3) { test.hasCopy("after") })
    }

    @Test func holdsDeletionsUntilApproved() async {
        let test = Playground()
        test.pair.maxDeletions = 5
        for number in 0..<10 { test.write("folder/\(number)") }
        test.write("keep")
        let engine = await started(test)
        defer { engine.stop() }
        test.remove("folder")
        #expect(await wait { engine.state == .needsApproval("11 deletions need your OK") })
        test.write("other/new")
        #expect(await wait { test.hasCopy("other/new") }, "copying goes on")
        #expect(await wait { engine.state == .needsApproval("11 deletions need your OK") })
        #expect(test.hasCopy("folder/9"))
        engine.approveDeletions()
        #expect(await wait { !test.hasCopy("folder") && engine.state == .upToDate })

        for name in ["keep", "other"] { test.remove(name) }
        #expect(await wait { engine.state == .needsApproval("The folder is empty, but its copy isn't") })
        #expect(test.hasCopy("keep"))
    }

    @Test func appliesSettingsRightAway() async {
        let test = Playground()
        test.write("file")
        let engine = await started(test)
        defer { engine.stop() }
        var pair = test.pair
        pair.isPaused = true
        engine.update(pair)
        #expect(engine.state == .paused)
        test.write("while-paused")
        _ = await wait(1.5) { false }
        #expect(!test.hasCopy("while-paused"))
        pair.isPaused = false
        pair.mirrorDeletions = false
        engine.update(pair)
        #expect(await wait { test.hasCopy("while-paused") && engine.state == .upToDate })
        test.remove("file")
        test.write("marker")
        #expect(await wait { test.hasCopy("marker") })
        #expect(test.hasCopy("file"))
        pair.mirrorDeletions = true
        engine.update(pair)
        #expect(await wait { !test.hasCopy("file") })
    }

    @Test func showsPausedEvenWhileCopying() async {
        let test = Playground()
        for number in 0..<2000 { test.write("\(number / 100)/\(number)") }
        let engine = SyncEngine(pair: test.pair, worker: worker)
        engine.start()
        #expect(await wait { engine.state == .syncing })
        var pair = test.pair
        pair.isPaused = true
        engine.update(pair)
        _ = await wait(1) { engine.state != .paused }
        #expect(engine.state == .paused)
    }

    /// An approval is for what was shown, not for whatever is there once a disk is back.
    @Test func forgetsAnApprovalWhenTheSyncFails() async throws {
        let test = Playground()
        test.pair.maxDeletions = 5
        for number in 0..<10 { test.write("folder/\(number)") }
        test.write("keep")
        let engine = await started(test)
        defer { engine.stop() }
        test.remove("folder")
        #expect(await wait { engine.state == .needsApproval("11 deletions need your OK") })
        try FileManager.default.moveItem(atPath: test.destination, toPath: test.destination + "-away")
        engine.approveDeletions()
        #expect(await wait { engine.state == .waiting("Waiting for “copy”") })
        try FileManager.default.moveItem(atPath: test.destination + "-away", toPath: test.destination)
        #expect(await wait { engine.state == .needsApproval("11 deletions need your OK") })
        #expect(test.hasCopy("folder/9"))
    }

    @Test func neverStartsARefusedPair() async {
        let test = Playground()
        test.write("file")
        let engine = SyncEngine(pair: test.pair, worker: worker)
        engine.refuse(because: "unsafe")
        engine.start()
        engine.syncEverything()
        engine.approveDeletions()
        var pair = test.pair
        pair.keepDeleted.toggle()
        engine.update(pair)
        _ = await wait(1) { test.hasCopy("file") }
        #expect(!test.hasCopy("file") && engine.state == .failed("unsafe"))
    }

    @Test func triesAgainAfterProblems() async {
        let test = Playground()
        test.write("secret")
        chmod(test.source + "/secret", 0)
        let engine = SyncEngine(pair: test.pair, worker: worker)
        engine.start()
        defer { engine.stop() }
        #expect(await wait { engine.state == .failed("1 item couldn't be copied") })
        chmod(test.source + "/secret", 0o600)
        #expect(await wait { test.hasCopy("secret") && engine.state == .upToDate })
    }

    @Test func copiesABurst() async {
        let test = Playground()
        test.write("start")
        let engine = await started(test)
        defer { engine.stop() }
        for number in 0..<3000 { test.write("burst/\(number / 100)/\(number)") }
        #expect(await wait(30) { (0..<3000).allSatisfy { test.hasCopy("burst/\($0 / 100)/\($0)") } })
    }
}

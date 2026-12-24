import Foundation
import Testing

@testable import UmbrafoldCore

/// Random changes on both sides, after which the copy must match exactly. Runs without the worker, so that the
/// memory and thread checkers see everything: swift test --sanitize thread --filter RandomTests
@Suite struct RandomTests {
    @Test(arguments: 1...12)
    func matchesAfterRandomChanges(seed: UInt64) throws {
        let test = Playground()
        var random = Generator(state: seed), log: [String] = []
        for round in 0..<25 {
            var changes: Set<String> = []
            for _ in 0..<Int.random(in: 1...30, using: &random) {
                let path = (0..<Int.random(in: 1...4, using: &random)).map { _ in
                    ["a", "b", "ü", "D e", "x.txt", "-f"].randomElement(using: &random)!
                }.joined(separator: "/")
                // Now and then the copy is changed behind the app's back. Only a full check finds that.
                let isTampering = Int.random(in: 0..<10, using: &random) == 0
                let action = Int.random(in: 0..<7, using: &random)
                change(path, in: isTampering ? test.destination : test.source, action, &random)
                if !isTampering { changes.insert(path) }
                log.append("\(round) \(isTampering ? "copy" : "source") \(action) \(path)")
            }
            var job = SyncJob(source: test.source, destination: test.destination)
            job.keepsDeleted = seed.isMultiple(of: 2)
            job.today = "2026-01-01"
            job.allowsEmptySource = true
            if round % 3 == 1 {
                job.changes = changes
                job.scope = ChangePlanner.scope(for: changes) {
                    info(test.source + "/" + $0).st_mode & S_IFMT == S_IFDIR
                }
                let report = sync(job)
                #expect(report.failure == nil && report.problemCount == 0, "\(report)")
                job.changes = []
                job.scope = .everything
            }
            let report = sync(job)
            #expect(report.failure == nil && report.problemCount == 0, "\(report)")
            try #require(listing(test.source) == listing(test.destination), "\(log.suffix(40))")
            let again = sync(job)
            try #require(again.copied == 0 && again.deleted == 0, "nothing left to do: \(again)")
        }
    }

    private func sync(_ job: SyncJob) -> SyncReport {
        while true {
            // A program that another test starts right now can briefly share the lock of this one.
            let report = Mirror.run(job)
            if report.failure != .busy { return report }
            usleep(10_000)
        }
    }

    private func change(_ path: String, in root: String, _ action: Int, _ random: inout Generator) {
        let full = root + "/" + path, files = FileManager.default
        switch action {
        case 0, 1, 2:
            try? files.createDirectory(
                atPath: (full as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true
            )
            let text = String(repeating: "z", count: Int.random(in: 0...3, using: &random)) + "\(random.next() % 9)"
            try? text.write(toFile: full, atomically: action == 1, encoding: .utf8)
        case 3: try? files.createDirectory(atPath: full, withIntermediateDirectories: true)
        case 4: try? files.removeItem(atPath: full)
        case 5: symlink(["a", "b/x.txt", "gone"].randomElement(using: &random)!, full)
        default:
            if info(full).st_mode & S_IFMT == S_IFREG {
                chmod(full, [0o600, 0o644, 0o755].randomElement(using: &random)!)
            }
        }
    }

    /// Everything that a copy must have in common with its original.
    private func listing(_ root: String) -> [String] {
        let paths = FileManager.default.enumerator(atPath: root)!.map { $0 as! String }
        return paths.filter { !$0.hasPrefix(Mirror.archiveName) }.sorted().map { path in
            let full = root + "/" + path, info = info(full)
            switch info.st_mode & S_IFMT {
            case S_IFLNK:
                let target = try? FileManager.default.destinationOfSymbolicLink(atPath: full)
                return "\(path) -> \(target ?? "")"
            case S_IFDIR: return "\(path)/ \(info.st_mode & 0o777)"
            default:
                let text = (try? String(contentsOfFile: full, encoding: .utf8)) ?? "unreadable"
                return
                    "\(path) \(info.st_mode & 0o777) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec) \(text)"
            }
        }
    }

    /// The same numbers every time, so that a failure can be repeated.
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }
}

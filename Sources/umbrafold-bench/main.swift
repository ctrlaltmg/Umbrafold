// Measures speed with made-up files in a temporary folder: swift run -c release umbrafold-bench
import Foundation

@testable import UmbrafoldCore

let files = FileManager.default
let root = Paths.resolved(NSTemporaryDirectory())! + "/umbrafold-bench"
let worker = WorkerProcess(
    executable: Bundle.main.executableURL!.deletingLastPathComponent().appending(path: "umbrafold-worker")
)

@MainActor
func folders(_ name: String) -> SyncPair {
    let pair = SyncPair(source: "\(root)/\(name)/source", destination: "\(root)/\(name)/copy", keepDeleted: false)
    for folder in [pair.source, pair.destination] {
        try! files.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }
    return pair
}

/// Files of 4 KB, 100 to a folder.
@MainActor
func makeFiles(_ count: Int, in path: String) {
    let data = Data(repeating: 0x61, count: 4096)
    for number in 0..<count {
        let folder = "\(path)/\(number / 1000)/\(number / 100 % 10)"
        if number % 100 == 0 { try! files.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        files.createFile(atPath: "\(folder)/\(number)", contents: data)
    }
}

@MainActor
func seconds(_ work: () async -> Void) async -> Double {
    let start = ContinuousClock.now
    await work()
    return (ContinuousClock.now - start) / .seconds(1)
}

@MainActor
func sync(_ pair: SyncPair, changes: Set<String>? = nil, runs: Int = 1) async -> Double {
    var times: [Double] = []
    for _ in 0..<runs {
        times.append(
            await seconds {
                let report = await worker.sync(pair, changes: changes)
                precondition(report.failure == nil && report.problemCount == 0, "\(report)")
            }
        )
    }
    return median(times)
}

func median(_ times: [Double]) -> Double { times.sorted()[times.count / 2] }
func text(_ seconds: Double) -> String {
    seconds < 1 ? String(format: "%.0f ms", seconds * 1000) : String(format: "%.2f s", seconds)
}

try? files.removeItem(atPath: root)

print("| Files | First copy | Nothing changed | One folder changed |\n|---:|---:|---:|---:|")
for count in [1_000, 10_000, 100_000] {
    let pair = folders("tree"), first: Double
    makeFiles(count, in: pair.source)
    first = await sync(pair)
    let unchanged = await sync(pair, runs: 5)
    files.createFile(atPath: pair.source + "/0/0/new", contents: Data("x".utf8))
    let targeted = await sync(pair, changes: ["0/0/new"], runs: 5)
    print("| \(count) | \(text(first)) | \(text(unchanged)) | \(text(targeted)) |")
    try files.removeItem(atPath: root)
}

do {
    let pair = folders("large"), size = 1 << 30
    let file = open(pair.source + "/large", O_WRONLY | O_CREAT, 0o600)
    var block = [UInt8](repeating: 0, count: 1 << 20)
    arc4random_buf(&block, block.count)
    for _ in 0..<(size >> 20) { write(file, block, block.count) }
    close(file)
    print("\nOne file of 1 GB: \(text(await sync(pair)))")
    try files.removeItem(atPath: root)
}

@MainActor
func measureEngine() async throws {
    let pair = folders("engine")
    makeFiles(10_000, in: pair.source)
    let engine = SyncEngine(pair: pair, worker: worker)
    engine.start()
    func wait(until condition: () -> Bool) async {
        while !condition() { try? await Task.sleep(for: .milliseconds(1)) }
    }
    await wait { engine.lastSync != nil && engine.state == .upToDate }

    var saves: [Double] = [], edits: [Double] = [], deletions: [Double] = []
    for number in 0..<15 {
        let path = "/\(number % 10)/\(number % 10)/live\(number)"
        let source = pair.source + path, copy = pair.destination + path
        saves.append(
            await seconds {
                try! "v1".write(toFile: source, atomically: true, encoding: .utf8)
                await wait { files.fileExists(atPath: copy) }
            }
        )
        await wait { engine.state == .upToDate }
        edits.append(
            await seconds {
                try! "v2".write(toFile: source, atomically: false, encoding: .utf8)
                await wait { files.contents(atPath: copy) == Data("v2".utf8) }
            }
        )
        await wait { engine.state == .upToDate }
        deletions.append(
            await seconds {
                unlink(source)
                await wait { !files.fileExists(atPath: copy) }
            }
        )
        await wait { engine.state == .upToDate }
    }
    let burst = await seconds {
        for number in 0..<5_000 {
            let folder = pair.source + "/burst/\(number / 100)"
            if number % 100 == 0 { try! files.createDirectory(atPath: folder, withIntermediateDirectories: true) }
            files.createFile(atPath: folder + "/\(number)", contents: Data("x".utf8))
        }
        await wait {
            (0..<50).allSatisfy {
                (try? files.contentsOfDirectory(atPath: pair.destination + "/burst/\($0)"))?.count == 100
            }
        }
    }
    engine.stop()
    print("\n| From change to copy | Median | Slowest |\n|---|---:|---:|")
    for (name, times) in [("New file", saves), ("Edit of the same size", edits), ("Deletion", deletions)] {
        print("| \(name) | \(text(median(times))) | \(text(times.max()!)) |")
    }
    print("| 5,000 new files at once | \(text(burst)) | |")
    try files.removeItem(atPath: root)
}
try await measureEngine()

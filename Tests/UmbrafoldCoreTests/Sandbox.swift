import Foundation
import Testing

@testable import UmbrafoldCore

/// Programs built along with the tests.
func program(_ name: String) -> URL {
    Bundle(for: Playground.self).bundleURL.deletingLastPathComponent().appending(path: name)
}

let worker = WorkerProcess(executable: program("umbrafold-worker"))

/// A source and a destination in a temporary folder, deleted with this object.
final class Playground {
    let root: String
    let source: String
    let destination: String
    var pair: SyncPair

    /// - Parameters:
    ///   - name: part of the path, to try unusual names.
    ///   - disk: where to put the destination, if not next to the source.
    init(_ name: String = "test", destinationOn disk: String? = nil, sourceOn sourceDisk: String? = nil) {
        root = Paths.resolved(NSTemporaryDirectory())! + "/umbrafold-tests/\(UUID().uuidString)/\(name)"
        source = (sourceDisk ?? root) + "/source"
        destination = (disk ?? root) + "/copy"
        pair = SyncPair(source: source, destination: destination, keepDeleted: false)
        for folder in [root, source, destination] {
            try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
    }

    deinit {
        let top = (root as NSString).deletingLastPathComponent
        _ = try? run("/bin/chmod", "-R", "u+rwx", top)
        _ = try? run("/usr/bin/chflags", "-R", "nouchg", top)
        try? FileManager.default.removeItem(atPath: top)
    }

    func write(_ path: String, _ text: String = "x", in folder: String? = nil) {
        let path = (folder ?? source) + "/" + path
        try! FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try! text.write(toFile: path, atomically: false, encoding: .utf8)
    }
    func writeCopy(_ path: String, _ text: String = "x") { write(path, text, in: destination) }
    func remove(_ path: String) { try! FileManager.default.removeItem(atPath: source + "/" + path) }

    func copy(_ path: String) -> String? { try? String(contentsOfFile: destination + "/" + path, encoding: .utf8) }
    func hasCopy(_ path: String) -> Bool {
        var info = stat()
        return lstat(destination + "/" + path, &info) == 0
    }
    /// Everything in the copy, without what macOS adds to disks.
    var copies: [String] {
        FileManager.default.enumerator(atPath: destination)!.map { $0 as! String }.sorted()
    }
    var archive: String { "\(Mirror.archiveName)/\(Date().formatted(.iso8601.year().month().day()))" }

    func sync(changes: Set<String>? = nil, allowsDeletions: Bool = false) async -> SyncReport {
        await worker.sync(pair, changes: changes, allowsDeletions: allowsDeletions)
    }
}

@discardableResult
func run(_ program: String, _ arguments: String...) throws -> String {
    let process = Process(), output = Pipe()
    process.executableURL = URL(filePath: program)
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = try output.fileHandleForReading.readToEnd() ?? Data()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

func info(_ path: String) -> stat {
    var info = stat()
    lstat(path, &info)
    return info
}

func setDate(_ path: String, _ seconds: Int, _ nanoseconds: Int = 0) {
    var dates = [timespec(tv_sec: seconds, tv_nsec: nanoseconds), timespec(tv_sec: seconds, tv_nsec: nanoseconds)]
    utimensat(AT_FDCWD, path, &dates, AT_SYMLINK_NOFOLLOW)
}

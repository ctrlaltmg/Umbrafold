import Foundation
import Testing

@testable import UmbrafoldCore

/// A disk image that's attached for as long as this object exists.
final class Disk {
    let path: String
    private let image: String

    init(_ format: String, megabytes: Int = 40) throws {
        let id = UUID().uuidString.prefix(8)
        image = NSTemporaryDirectory() + "umbrafold-\(id).dmg"
        path = "/private/tmp/umbrafold-disk-\(id)"
        try run("/usr/bin/hdiutil", "create", "-size", "\(megabytes)m", "-fs", format, "-volname", "T\(id)", image)
        try run("/usr/bin/hdiutil", "attach", "-nobrowse", "-mountpoint", path, image)
        try #require(info(path).st_dev != info("/private/tmp").st_dev, "the disk image must be attached")
    }

    func detach() { _ = try? run("/usr/bin/hdiutil", "detach", "-force", path) }

    deinit {
        detach()
        try? FileManager.default.removeItem(atPath: image)
    }
}

/// Real disks of other kinds, where files can't be cloned and dates, names and permissions behave differently.
@Suite struct DiskTests {
    @Test(arguments: ["ExFAT", "MS-DOS FAT32", "HFS+", "Case-sensitive APFS"])
    func syncsToOtherDisks(format: String) async throws {
        let disk = try Disk(format), test = Playground(destinationOn: disk.path)
        test.write("folder/Ünï", "one")
        test.write("tool")
        chmod(test.source + "/tool", 0o755)
        setDate(test.source + "/tool", 1_600_000_001, 987_654_321)
        setxattr(test.source + "/tool", "com.apple.metadata:_kMDItemUserTags", "tag", 3, 0, 0)
        try run("/bin/sh", "-c", "head -c 3000001 /dev/urandom > '\(test.source)/large'")

        var report = await test.sync()
        #expect(report.failure == nil && report.problemCount == 0 && report.copied == 3, "\(report)")
        #expect(FileManager.default.contentsEqual(atPath: test.source + "/large", andPath: test.destination + "/large"))
        report = await test.sync()
        #expect(report.copied == 0 && report.deleted == 0, "a second sync has nothing to do: \(report)")

        test.write("folder/Ünï", "two")
        report = await test.sync(changes: ["folder/Ünï"])
        #expect(test.copy("folder/Ünï") == "two", "an edit of the same size, right away")
        try FileManager.default.moveItem(atPath: test.source + "/tool", toPath: test.source + "/Tool")
        test.remove("large")
        _ = await test.sync()
        #expect(
            test.copies.filter { !$0.contains("._") }.map(\.precomposedStringWithCanonicalMapping) == [
                "Tool", "folder", "folder/Ünï",
            ]
        )
    }

    @Test func reportsNamesTheDiskCannotTellApart() async throws {
        let disk = try Disk("Case-sensitive APFS"), test = Playground(sourceOn: disk.path)
        test.write("Name", "1")
        test.write("name", "2")
        test.write("other")
        for _ in 0..<2 {
            let report = await test.sync()
            #expect(report.problemCount == 1 && report.deleted == 0)
            #expect(test.copies.count == 2)
        }
    }

    @Test func stopsWhenTheDiskIsFull() async throws {
        let disk = try Disk("HFS+", megabytes: 10), test = Playground(destinationOn: disk.path)
        test.writeCopy("old")
        test.write("small")
        try run("/bin/sh", "-c", "head -c 20000000 /dev/zero > '\(test.source)/large'")
        let report = await test.sync()
        #expect(report.failure == .other("The disk of the copy is full.") && test.hasCopy("old"))
        #expect(!test.copies.contains { $0.contains(".umbrafold-") }, "no partial file stays behind")
    }

    @Test func survivesADiskRemovedWhileCopying() async throws {
        let disk = try Disk("APFS", megabytes: 200), test = Playground(destinationOn: disk.path)
        for number in 0..<3000 { test.write("\(number % 30)/\(number)", String(repeating: "x", count: 20_000)) }
        async let result = test.sync()
        try await Task.sleep(for: .milliseconds(120))
        disk.detach()
        let report = await result
        #expect(report.failure != nil || report.problemCount > 0)
        #expect(await test.sync().failure == .destinationMissing)
    }

    @Test func survivesASourceDiskRemovedWhileCopying() async throws {
        let disk = try Disk("APFS", megabytes: 200), test = Playground(sourceOn: disk.path)
        for number in 0..<3000 { test.write("\(number % 30)/\(number)", String(repeating: "x", count: 20_000)) }
        _ = await test.sync()
        let copies = test.copies.count
        for number in 0..<3000 { test.write("\(number % 30)/\(number)", String(repeating: "y", count: 20_001)) }
        async let result = test.sync()
        try await Task.sleep(for: .milliseconds(60))
        disk.detach()
        _ = await result
        #expect(test.copies.count == copies, "nothing is deleted from the copy")
        #expect(await test.sync().failure == .sourceMissing)
    }
}

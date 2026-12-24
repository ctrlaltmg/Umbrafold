import Foundation
import Testing

@testable import UmbrafoldCore

@Suite struct CopyingTests {
    @Test(arguments: [
        "plain", "with \"quotes\" and \\ backslash", "(allow default) ; $(x)", "émoji 🗂 名前", "line\nbreak", "-rf",
        "100%",
    ])
    func copiesFromAndToUnusualNames(name: String) async {
        let test = Playground(name)
        test.write(name + ".txt", "hello")
        test.write("folder/" + name, "deep")
        let report = await test.sync()
        #expect(report.failure == nil && report.problemCount == 0 && report.copied == 2)
        #expect(test.copy(name + ".txt") == "hello" && test.copy("folder/" + name) == "deep")
        #expect(await test.sync().copied == 0, "a second sync has nothing to do")
    }

    @Test func keepsDatesPermissionsAndEmptyItems() async {
        let test = Playground()
        test.write("tool.sh", "#!/bin/sh\necho hi")
        chmod(test.source + "/tool.sh", 0o751)
        setDate(test.source + "/tool.sh", 1_600_000_000, 123_456_789)
        test.write("empty", "")
        mkdir(test.source + "/empty folder", 0o755)
        #expect(await test.sync().problemCount == 0)
        let copy = info(test.destination + "/tool.sh")
        #expect(copy.st_mode & 0o7777 == 0o751)
        #expect(copy.st_mtimespec.tv_sec == 1_600_000_000 && copy.st_mtimespec.tv_nsec == 123_456_789)
        #expect(test.copy("empty") == "" && test.hasCopy("empty folder"))
    }

    @Test func copiedProgramsStillRun() async throws {
        let test = Playground()
        test.write("tool.sh", "#!/bin/sh\necho works")
        chmod(test.source + "/tool.sh", 0o755)
        _ = await test.sync()
        #expect(try run(test.destination + "/tool.sh") == "works\n")
        #expect(getxattr(test.destination + "/tool.sh", "com.apple.quarantine", nil, 0, 0, 0) < 0)
    }

    @Test func updatesPermissionsAlone() async {
        let test = Playground()
        test.write("file")
        _ = await test.sync()
        chmod(test.source + "/file", 0o600)
        let report = await test.sync()
        #expect(report.copied == 0 && info(test.destination + "/file").st_mode & 0o777 == 0o600)
    }

    @Test func neverCopiesTheRightToRunAsAnotherUser() async {
        let test = Playground()
        test.write("tool")
        chmod(test.source + "/tool", 0o4755)
        _ = await test.sync()
        #expect(info(test.destination + "/tool").st_mode & 0o7777 == 0o755)
    }

    @Test func keepsTagsButNotTheDownloadAddress() async {
        let test = Playground()
        test.write("file")
        setxattr(test.source + "/file", "com.apple.metadata:_kMDItemUserTags", "tag", 3, 0, 0)
        setxattr(test.source + "/file", "com.apple.metadata:kMDItemWhereFroms", "https://secret", 14, 0, 0)
        setDate(test.source + "/file", 1_600_000_000, 5)
        chmod(test.source + "/file", 0o444)
        _ = await test.sync()
        let copy = test.destination + "/file"
        #expect(getxattr(copy, "com.apple.metadata:_kMDItemUserTags", nil, 0, 0, 0) == 3)
        #expect(getxattr(copy, "com.apple.metadata:kMDItemWhereFroms", nil, 0, 0, 0) < 0)
        #expect(info(copy).st_mode & 0o777 == 0o444 && info(copy).st_mtimespec.tv_nsec == 5)
        #expect(await test.sync().copied == 0)
    }

    @Test func handlesLockedAndReadOnlyItems() async {
        let test = Playground()
        test.write("locked", "1")
        test.write("read-only/inside", "1")
        chflags(test.source + "/locked", UInt32(UF_IMMUTABLE))
        chmod(test.source + "/read-only", 0o555)
        #expect(await test.sync().problemCount == 0)
        #expect(test.copy("locked") == "1" && test.copy("read-only/inside") == "1")
        #expect(info(test.destination + "/read-only").st_mode & 0o777 == 0o555)

        chflags(test.source + "/locked", 0)
        chflags(test.destination + "/locked", UInt32(UF_IMMUTABLE))
        test.write("locked", "22")
        chmod(test.source + "/read-only", 0o755)
        test.write("read-only/inside", "22")
        chmod(test.source + "/read-only", 0o555)
        #expect(await test.sync().problemCount == 0)
        #expect(test.copy("locked") == "22" && test.copy("read-only/inside") == "22")
        chmod(test.source + "/read-only", 0o755)
        test.remove("read-only")
        test.remove("locked")
        test.write("other")
        #expect(await test.sync().problemCount == 0)
        #expect(test.copies == ["other"])
    }

    @Test func seesEditsThatKeepSizeAndSecond() async {
        let test = Playground()
        test.write("file", "one")
        setDate(test.source + "/file", 1_600_000_000, 1)
        _ = await test.sync()
        test.write("file", "two")
        setDate(test.source + "/file", 1_600_000_000, 2)
        #expect(await test.sync().copied == 1)
        #expect(test.copy("file") == "two")
    }

    @Test func seesTouchedEditsThatKeepTheExactDate() async {
        let test = Playground()
        test.write("a/file", "one")
        setDate(test.source + "/a/file", 1_600_000_000, 1)
        _ = await test.sync()
        test.write("a/file", "two")
        setDate(test.source + "/a/file", 1_600_000_000, 1)
        _ = await test.sync(changes: ["a/file"])
        #expect(test.copy("a/file") == "two")
    }

    /// Some cloud drives drop the fraction of a second. That must not copy everything again each time.
    @Test func acceptsRoundedDatesOfSameContents() async {
        let test = Playground()
        test.write("file", "same")
        setDate(test.source + "/file", 1_600_000_000, 123_456_789)
        _ = await test.sync()
        setDate(test.destination + "/file", 1_600_000_000)
        #expect(await test.sync().copied == 0)
        #expect(info(test.destination + "/file").st_mtimespec.tv_nsec == 123_456_789)
    }

    @Test func skipsPipesAndSockets() async {
        let test = Playground()
        mkfifo(test.source + "/pipe", 0o600)
        test.write("file")
        let report = await test.sync()
        #expect(report.problemCount == 0 && test.copies == ["file"])
    }

    @Test func reportsUnreadableItemsAndCopiesTheRest() async {
        let test = Playground()
        test.write("secret")
        test.write("closed/file")
        test.write("fine")
        _ = await test.sync()
        test.write("fine", "new")
        chmod(test.source + "/closed", 0)
        chmod(test.source + "/secret", 0)
        setDate(test.source + "/secret", 5)
        let report = await test.sync()
        #expect(report.problemCount == 2 && test.copy("fine") == "new")
        #expect(test.hasCopy("closed/file"), "an unreadable folder isn't an empty one")
    }

    @Test func copiesDeepAndLongNames() async {
        let test = Playground()
        test.write(String(repeating: "n", count: 255))
        let deep = Array(repeating: "folder", count: 60).joined(separator: "/")
        test.write(deep + "/file", "deep")
        #expect(await test.sync().problemCount == 0)
        #expect(test.copy(deep + "/file") == "deep")
    }

    @Test func deletesVeryDeepFolders() async {
        let test = Playground()
        test.write("keep")
        test.writeCopy(Array(repeating: "d", count: 400).joined(separator: "/") + "/file")
        #expect(await worker.previewDeletions(for: test.pair).pendingDeletions == 401)
        let report = await test.sync()
        #expect(report.problemCount == 0 && test.copies == ["keep"], "\(report)")
    }

    @Test func copiesLargeFilesExactly() async throws {
        let test = Playground()
        try run("/bin/sh", "-c", "head -c 30000001 /dev/urandom > '\(test.source)/large'")
        _ = await test.sync()
        #expect(FileManager.default.contentsEqual(atPath: test.source + "/large", andPath: test.destination + "/large"))
    }

    @Test func cleansUpAfterAnInterruptedSync() async {
        let test = Playground()
        test.write("file")
        test.writeCopy(".umbrafold-0A.tmp")
        test.write(".umbrafold-0B.tmp")
        let report = await test.sync()
        #expect(test.copies == ["file"] && report.deleted == 0)
    }

    @Test func survivesConstantChanges() async {
        let test = Playground()
        for number in 0..<300 { test.write("f\(number % 10)/file\(number)") }
        let source = test.source
        let changing = Task.detached {
            var number = 0
            while !Task.isCancelled {
                number += 1
                let path = source + "/f\(number % 10)/file\(number % 300)"
                if number % 3 == 0 {
                    unlink(path)
                } else {
                    try? "\(number)".write(toFile: path, atomically: true, encoding: .utf8)
                }
            }
        }
        for _ in 0..<15 {
            let report = await test.sync()
            #expect(report.failure == nil && report.problemCount == 0, "\(report)")
        }
        changing.cancel()
        await changing.value
        _ = await test.sync()
        #expect(try! run("/usr/bin/diff", "-r", test.source, test.destination) == "")
    }
}

@Suite struct ScopeTests {
    @Test func syncsOnlyTheChangedFolder() async {
        let test = Playground()
        test.write("a/new")
        test.write("b/new")
        test.writeCopy("a/old")
        test.writeCopy("old")
        _ = await test.sync(changes: ["a/new"])
        #expect(test.copies == ["a", "a/new", "old"])
    }

    @Test func createsMissingParents() async {
        let test = Playground()
        test.write("a/b/c/file")
        _ = await test.sync(changes: ["a/b/c/file"])
        #expect(test.hasCopy("a/b/c/file"))
    }

    @Test func checksEverythingWhenAFolderBecameAFile() async {
        let test = Playground()
        test.write("a/b/file")
        test.writeCopy("a", "file in the way")
        #expect(await test.sync(changes: ["a/b/file"]).needsEverything)
        _ = await test.sync()
        #expect(test.hasCopy("a/b/file"))
    }
}

@Suite struct DeletingTests {
    @Test func mirrorsDeletions() async {
        let test = Playground()
        test.write("keep")
        test.writeCopy("old")
        test.writeCopy("folder/deep/old")
        #expect(await test.sync().deleted == 2)
        #expect(test.copies == ["keep"])
    }

    @Test func keepsEverythingWithoutMirroring() async {
        let test = Playground()
        test.pair.mirrorDeletions = false
        test.write("new")
        test.writeCopy("old")
        #expect(await test.sync().deleted == 0)
        #expect(test.copies == ["new", "old"])
    }

    @Test func archivesDeletedFiles() async {
        let test = Playground()
        test.pair.keepDeleted = true
        test.write("keep")
        for text in ["1", "2"] {
            test.writeCopy("folder/old", text)
            #expect(await test.sync(changes: nil).deleted == 1)
        }
        #expect(!test.hasCopy("folder"))
        #expect(test.copy(test.archive + "/folder/old") == "1")
        #expect(test.copy(test.archive + "/folder (2)/old") == "2")
        #expect(await test.sync().deleted == 0, "the archive itself is left alone")
    }

    @Test func archivesFilesAndFoldersOfTheSameName() async {
        let test = Playground()
        test.pair.keepDeleted = true
        test.write("keep")
        test.writeCopy("name", "file")
        _ = await test.sync()
        test.write("name/keep")
        test.writeCopy("name/old", "deep")
        #expect(await test.sync().problemCount == 0)
        #expect(test.copy(test.archive + "/name") == "file" && test.copy(test.archive + "/name (2)/old") == "deep")
    }

    @Test func emptiesOnlyOldArchives() async {
        let test = Playground()
        test.write("keep")
        let archive = Mirror.archiveName
        for day in ["2020-01-01", "2020-01-01 mine", "9999-01-01"] { test.writeCopy("\(archive)/\(day)/file") }
        test.writeCopy("\(archive)/2020-01-02")
        _ = await test.sync()
        #expect(!test.hasCopy("\(archive)/2020-01-01"))
        for kept in ["2020-01-01 mine", "9999-01-01", "2020-01-02"] { #expect(test.hasCopy("\(archive)/\(kept)")) }
    }

    @Test func holdsLargeDeletionsCompletely() async {
        let test = Playground()
        test.pair.maxDeletions = 5
        test.write("new")
        for number in 0..<3 { test.writeCopy("a/\(number)") }
        for number in 0..<3 { test.writeCopy("b/\(number)") }
        var report = await test.sync()
        #expect(report.pendingDeletions == 8 && report.deleted == 0 && test.hasCopy("new"))
        #expect(test.hasCopy("a/0") && test.hasCopy("b/2"), "nothing is deleted before approval")
        report = await test.sync(allowsDeletions: true)
        #expect(report.pendingDeletions == 0 && test.copies == ["new"])
    }

    @Test func holdsWhenTheSourceIsEmpty() async {
        let test = Playground()
        test.write(".DS_Store")
        test.writeCopy("precious")
        test.pair.maxDeletions = 0
        let report = await test.sync()
        #expect(report.isSourceEmpty && report.pendingDeletions == 1 && test.hasCopy("precious"))
        _ = await test.sync(allowsDeletions: true)
        #expect(!test.hasCopy("precious"))
    }

    @Test func previewsWithoutChangingAnything() async {
        let test = Playground()
        test.write("new")
        test.write("both/new")
        test.writeCopy("both/old")
        test.writeCopy("old/1")
        test.writeCopy("old/2")
        let before = test.copies
        let report = await worker.previewDeletions(for: test.pair)
        #expect(report.pendingDeletions == 4 && report.failure == nil && test.copies == before)
    }

    @Test func swapsFilesFoldersAndLinks() async {
        let test = Playground()
        test.pair.keepDeleted = true
        test.write("file-now/inside")
        test.write("folder-now", "file")
        test.write("link-now", "file")
        _ = await test.sync()
        for name in ["file-now", "folder-now", "link-now"] { test.remove(name) }
        test.write("file-now", "file")
        test.write("folder-now/inside", "deep")
        symlink("file-now", test.source + "/link-now")
        #expect(await test.sync().problemCount == 0)
        #expect(test.copy("file-now") == "file" && test.copy("folder-now/inside") == "deep")
        #expect(info(test.destination + "/link-now").st_mode & S_IFMT == S_IFLNK)
        #expect(test.hasCopy(test.archive + "/file-now/inside") && test.hasCopy(test.archive + "/folder-now"))
    }

    @Test func neverDeletesWhatIsInTheWayWithoutMirroring() async {
        let test = Playground()
        test.pair.mirrorDeletions = false
        test.write("name", "file")
        test.writeCopy("name/precious")
        _ = await test.sync()
        #expect(test.copy("name") == "file" && test.hasCopy(test.archive + "/name/precious"))
    }

    @Test func leavesExcludedItemsAlone() async {
        let test = Playground()
        test.write("node_modules/a")
        test.write("file")
        test.writeCopy("node_modules/mine")
        test.writeCopy(".DS_Store")
        _ = await test.sync()
        #expect(test.copies == [".DS_Store", "file", "node_modules", "node_modules/mine"])
    }
}

@Suite struct SafetyTests {
    /// Links are copied as links. What they point to is never read, written or deleted.
    @Test func neverFollowsLinks() async {
        let test = Playground(), outside = test.root + "/outside"
        test.write("secret", "secret", in: outside)
        symlink(outside, test.source + "/link")
        symlink("/nowhere", test.source + "/broken")
        test.write("trap/file", "new")
        symlink(outside, test.destination + "/trap")
        symlink(outside, test.destination + "/old")
        let report = await test.sync()
        #expect(report.problemCount == 0 && report.failure == nil)
        #expect(info(test.destination + "/link").st_mode & S_IFMT == S_IFLNK)
        #expect(try! FileManager.default.destinationOfSymbolicLink(atPath: test.destination + "/broken") == "/nowhere")
        #expect(info(test.destination + "/trap").st_mode & S_IFMT == S_IFDIR && test.copy("trap/file") == "new")
        #expect(try! FileManager.default.contentsOfDirectory(atPath: outside) == ["secret"])
    }

    @Test func neverArchivesThroughALink() async {
        let test = Playground(), outside = test.root + "/outside"
        test.pair.keepDeleted = true
        mkdir(outside, 0o755)
        test.write("file")
        test.writeCopy("old")
        symlink(outside, test.destination + "/" + Mirror.archiveName)
        let report = await test.sync()
        #expect(report.problemCount == 1 && test.hasCopy("old"))
        #expect(try! FileManager.default.contentsOfDirectory(atPath: outside).isEmpty)
    }

    /// Swaps a folder for a link to somewhere else, over and over, while syncing.
    @Test func winsRacesAgainstLinks() async {
        let test = Playground(), outside = test.root + "/outside"
        test.write("secret", "secret", in: outside)
        for number in 0..<50 { test.write("folder/\(number)", "fine") }
        let source = test.source, destination = test.destination
        let attack = Task.detached {
            while !Task.isCancelled {
                for side in [source, destination] {
                    rename(side + "/folder", side + "/away")
                    symlink(outside, side + "/folder")
                    unlink(side + "/folder")
                    rename(side + "/away", side + "/folder")
                }
            }
        }
        for _ in 0..<40 { _ = await test.sync() }
        attack.cancel()
        await attack.value
        #expect(try! FileManager.default.contentsOfDirectory(atPath: outside) == ["secret"])
        #expect(!test.copies.contains { $0.hasSuffix("secret") })
    }

    @Test(arguments: ["plain", "\") (allow default) (\"", "line\nbreak"])
    func locksTheWorkerIn(name: String) throws {
        let test = Playground(name), outside = test.root + "/outside"
        try "secret".write(toFile: outside, atomically: false, encoding: .utf8)
        try FileManager.default.copyItem(atPath: "/bin/ls", toPath: test.destination + "/tool")
        let probe = program("sandbox-probe").path
        #expect(try run(probe, test.source, test.destination, outside, "sync") == "read-source write-destination\n")
        #expect(try run(probe, test.source, test.destination, outside, "preview") == "read-source\n")
        #expect(try run(probe, test.source, test.source + "/inside", outside, "sync") == "refused\n")
    }

    @Test func syncsOnlyOnceAtATime() async throws {
        let test = Playground()
        test.write("file")
        let folder = open(test.destination, O_RDONLY)
        #expect(flock(folder, LOCK_EX) == 0)
        #expect(await test.sync().failure == .busy)
        close(folder)
        #expect(await test.sync().failure == nil)
    }

    /// The copy's folder is replaced by a link after it was added. Only made-up folders are used here.
    @Test func refusesAFolderThatBecameUnsafe() async {
        let test = Playground()
        test.write("folder/file")
        test.pair.destination = test.root + "/link"
        symlink(test.source, test.pair.destination)
        #expect(await test.sync().failure == .other("Both are the same folder."))
        unlink(test.pair.destination)
        symlink(test.source + "/folder", test.pair.destination)
        #expect(await test.sync().failure == .other("One folder is inside the other. Choose two separate folders."))
        #expect(info(test.source + "/folder/file").st_size == 1)
    }

    @Test func reportsMissingFolders() async {
        let test = Playground()
        test.pair.destination += "/gone"
        #expect(await test.sync().failure == .destinationMissing)
        #expect(!FileManager.default.fileExists(atPath: test.pair.destination), "it's never created")
        test.pair.source += "/gone"
        #expect(await test.sync().failure == .sourceMissing)
    }

    @Test func survivesABrokenWorker() async {
        let test = Playground()
        for program in ["/nowhere", "/usr/bin/true", "/bin/ls"] {
            let report = await WorkerProcess(executable: URL(filePath: program)).sync(test.pair, changes: nil)
            #expect(report.failure == .other("The copy stopped unexpectedly."))
        }
    }

    @Test func refusesBrokenJobs() throws {
        let worker = program("umbrafold-worker").path
        for job in ["", "{", "{\"source\":\"/\"}"] {
            let output = try run("/bin/sh", "-c", "printf '%s' \"$1\" | \"$2\"", "sh", job, worker)
            #expect(output.contains("couldn't be started safely"))
        }
    }
}

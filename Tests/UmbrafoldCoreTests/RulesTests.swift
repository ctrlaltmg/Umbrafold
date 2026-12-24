import Foundation
import Testing

@testable import UmbrafoldCore

@Suite struct RulesTests {
    @Test func plansTheFewestFolders() {
        let existing: Set = ["a", "a/b", "c"]
        func scope(_ changes: Set<String>) -> SyncScope { ChangePlanner.scope(for: changes) { existing.contains($0) } }
        #expect(scope(["a/b/file"]) == .folders(["a/b"]))
        #expect(scope(["file"]) == .everything)
        #expect(scope(["a/gone/x/file"]) == .folders(["a"]))
        #expect(scope(["a/file", "a/b/file", "c/file"]) == .folders(["a", "c"]))
        #expect(scope(["gone/file"]) == .everything)
        #expect(scope([]) == .everything)
        let many = Set((0..<100).map { "folder\($0)/file" })
        #expect(ChangePlanner.scope(for: many) { _ in true } == .everything)
        // Sorted, "a-b" comes between "a" and "a/b".
        #expect(ChangePlanner.scope(for: ["a/f", "a-b/f", "a/b/f"]) { _ in true } == .folders(["a", "a-b"]))
    }

    @Test func excludesByNameAndPattern() {
        func skips(_ exclude: String, _ path: String, folder: Bool = false) -> Bool {
            ExcludeRules([exclude]).skips(path, name: (path as NSString).lastPathComponent, isFolder: folder)
        }
        #expect(skips("target/", "app/target", folder: true))
        #expect(!skips("target/", "app/target"), "a file with the name of an excluded folder")
        #expect(!skips("target/", "app/targets", folder: true))
        #expect(skips("*.log", "deep/a.log") && !skips("*.log", "a.log.txt"))
        #expect(skips("/build", "build") && !skips("/build", "app/build"))
        #expect(skips("a/*.o", "x/a/b.o") && !skips("a/*.o", "a/b/c.o"))
        #expect(skips("a/**/c", "a/b/b/c"))
        #expect(!skips("", "a") && !skips("/", "a") && !skips("  ", "a"))
        #expect(!skips("[", "a"), "a broken pattern matches nothing")
        #expect(ExcludeRules(["node_modules/"]).skipsAnyPart(of: "app/node_modules/x/y.js"))
        #expect(ExcludeRules(["*.log"]).skipsAnyPart(of: "a/b.log"))
        #expect(!ExcludeRules(["target/"]).skipsAnyPart(of: "app/target"))
    }

    @Test func refusesUnsafePairs() throws {
        let test = Playground(), home = test.root + "/home"
        let folders = [
            "Documents", "Desktop", ".ssh", "Library/LaunchAgents", "Library/CloudStorage/Drive/Copies",
            "Library/Mobile Documents/iCloud/Copies", "Projects/app", "Copy/inside", "Other", "Applications/x",
        ]
        for folder in folders { test.write(folder + "/file", in: home) }
        symlink(home + "/Documents", home + "/Alias")
        func problem(_ source: String, _ destination: String, others: [SyncPair] = []) -> PairProblem? {
            do throws(PairProblem) {
                try PairValidator.check(
                    source: home + "/" + source,
                    destination: destination.hasPrefix("/") ? destination : home + "/" + destination,
                    others: others,
                    home: home
                )
                return nil
            } catch { return error }
        }
        for fine in [
            "Copy", "Documents/../Copy/inside", "Library/CloudStorage/Drive/Copies",
            "Library/Mobile Documents/iCloud/Copies",
        ] {
            #expect(problem("Projects", fine) == nil, "\(fine)")
        }
        #expect(problem("Projects", "Projects") == .same)
        #expect(problem("Projects", "Projects/app") == .nested && problem("Projects/app", "Projects") == .nested)
        #expect(problem("Projects", "") == .nested && problem("Projects", "/") == .nested, "holds the source")
        for unsafe in [
            "Documents", "Alias", ".ssh", "Library", "Library/LaunchAgents", "Library/CloudStorage",
            "Library/CloudStorage/Drive", "Library/Mobile Documents/iCloud", "Applications/x", "/usr/local",
            "/Users", "/private/tmp", "/Library",
        ] {
            guard case .unsafeDestination = problem("Projects", unsafe) else {
                Issue.record("\(unsafe) must be refused, got \(String(describing: problem("Projects", unsafe)))")
                continue
            }
        }
        guard case .notAFolder = problem("Projects", "Nowhere") else { throw FileError(0) }
        guard case .notAFolder = problem("Projects", "Copy/file") else { throw FileError(0) }

        let other = SyncPair(source: home + "/Other", destination: home + "/Copy")
        #expect(problem("Projects", "Other", others: [other]) == .overlapsOtherPair, "another pair's source")
        #expect(problem("Projects", "Copy", others: [other]) == .overlapsOtherPair, "another pair's destination")
        #expect(problem("Projects", "Copy/inside", others: [other]) == .overlapsOtherPair)
        #expect(problem("Copy", "Library/CloudStorage/Drive/Copies", others: [other]) == nil, "a copy of a copy")
    }
}

@Suite struct SettingsTests {
    @Test(arguments: [
        ("/Users/me/Library/CloudStorage/ProtonDrive-me@example.com-folder/Projects", "Proton Drive"),
        ("/Users/me/Library/CloudStorage/Dropbox/Projects", "Dropbox"),
        ("/Users/me/Library/Mobile Documents/com~apple~CloudDocs/Projects", "iCloud Drive"),
        ("/Volumes/Backup Disk/Projects", "Backup Disk"), ("/Users/me/Copies", "Copies"),
    ])
    func namesThePlaceWithoutTheAccount(destination: String, place: String) {
        #expect(SyncPair(source: "/a", destination: destination).place == place)
    }

    @Test func keepsSettingsPrivateAndComplete() throws {
        let test = Playground(), file = URL(filePath: test.root + "/app/settings.json"),
            store = SettingsStore(file: file)
        #expect(try store.load() == Settings())
        var settings = Settings()
        settings.pairs = [SyncPair(source: "/a", destination: "/b", maxDeletions: 7, excludes: ["é"], isPaused: true)]
        settings.notifies = false
        try store.save(settings)
        #expect(try store.load() == settings)
        #expect(info(file.path).st_mode & 0o777 == 0o600 && info(test.root + "/app").st_mode & 0o777 == 0o700)
    }

    @Test func fillsInSafeDefaults() throws {
        let test = Playground(), file = test.root + "/settings.json"
        test.write("settings.json", #"{"pairs":[{"source":"/a","destination":"/b","maxDeletions":-5}]}"#, in: test.root)
        let pair = try #require(SettingsStore(file: URL(filePath: file)).load().pairs.first)
        #expect(pair.mirrorDeletions && pair.keepDeleted && !pair.isPaused && pair.maxDeletions == 0)
        #expect(pair.excludes == SyncPair.defaultExcludes)
    }

    @Test(arguments: ["", "{ broken", "[]", #"{"pairs":[{"source":"/a"}]}"#])
    func refusesBrokenFiles(contents: String) {
        let test = Playground()
        test.write("settings.json", contents, in: test.root)
        #expect(throws: (any Error).self) {
            try SettingsStore(file: URL(filePath: test.root + "/settings.json")).load()
        }
    }

    @Test func logCannotBeForgedAndStaysSmall() throws {
        let test = Playground(), file = URL(filePath: test.root + "/logs/test.log")
        Log.write("name\n2026-01-01 00:00:00 forged\r\nentry", to: file)
        #expect(Log.read(from: file).split(separator: "\n").count == 1)
        #expect(info(file.path).st_mode & 0o777 == 0o600)
        try Data(count: Log.maxSize + 1).write(to: file)
        Log.write("next", to: file)
        #expect(Log.read(from: file).hasSuffix("next\n") && Log.read(from: file).count < 100)
        #expect(info(file.path + ".1").st_size > Log.maxSize)
    }
}

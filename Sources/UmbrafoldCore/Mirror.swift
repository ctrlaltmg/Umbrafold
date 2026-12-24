import Foundation
import os

/// Everything the worker needs to know for one sync.
public struct SyncJob: Codable, Sendable {
    /// Both without symbolic links.
    var source: String
    var destination: String
    var excludes: [String] = []
    var mirrorsDeletions = true
    var keepsDeleted = false
    /// nil allows any number.
    var maxDeletions: Int?
    var allowsEmptySource = false
    var scope = SyncScope.everything
    /// Files known to have changed, relative to the source.
    var changes: Set<String> = []
    /// Only counts what would be deleted.
    var isPreview = false
    /// The name of today's folder in the archive, and of the oldest one to keep.
    var today = ""
    var oldestKept = ""
}

/// What came out of a sync.
public struct SyncReport: Codable, Equatable, Sendable {
    public enum Failure: Codable, Equatable, Sendable {
        case sourceMissing, destinationMissing
        /// Another sync of this destination is still running.
        case busy
        case other(String)
    }

    public var failure: Failure?
    public var copied = 0
    public var deleted = 0
    /// Deletions that need approval, or that a preview found.
    public var pendingDeletions = 0
    /// Whether the source is empty but the copy isn't, which usually means that a disk or cloud isn't ready.
    public var isSourceEmpty = false
    /// The changed folders weren't as expected, so everything needs to be checked.
    public var needsEverything = false
    public var problemCount = 0
    /// The first few problems, to show.
    public var problems: [String] = []

    public init(failure: Failure? = nil) { self.failure = failure }
}

/// Makes the destination match the source. Runs in the worker.
///
/// Copying comes first and deleting last, once it's known how much would be deleted.
final class Mirror: Sendable {
    /// Holds deleted files at the top of the copy. Never copied, never mirrored.
    static let archiveName = "Umbrafold Archive"
    private static let maxListedProblems = 20
    /// Files this small are compared byte by byte if they were touched but look unchanged.
    private static let maxComparedSize = 64 << 20

    private struct Deletion {
        let folder: String
        let item: Item
        /// Whether the source has an item of another kind with this name, such as a file that's now a folder.
        let isReplaced: Bool
    }

    private struct State {
        var report = SyncReport()
        var checkedFolders = 0
        var deletions: [Deletion] = []
        /// Folders whose owner can't change them. Set at the end, as it would stop the copying.
        var restricted: [(path: String, permissions: mode_t)] = []
    }

    private let job: SyncJob
    private let rules: ExcludeRules
    private let source: Folder
    private let destination: Folder
    private let volume: Volume
    private let copier: FileCopier
    private let sourceIgnoresCase: Bool
    private let queue = WorkQueue<String>()
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    static func run(_ job: SyncJob) -> SyncReport {
        do {
            return try Mirror(job).run()
        } catch let failure as SyncReport.Failure {
            return SyncReport(failure: failure)
        } catch {
            return SyncReport(failure: .other(describe(error)))
        }
    }

    private init(_ job: SyncJob) throws {
        self.job = job
        rules = ExcludeRules(job.excludes)
        source = try Self.open(job.source, orFailWith: .sourceMissing)
        destination = try Self.open(job.destination, orFailWith: .destinationMissing)
        volume = try Volume(destination)
        copier = FileCopier(volume: volume)
        sourceIgnoresCase = fpathconf(source.descriptor, _PC_CASE_SENSITIVE) != 1
    }

    private static func open(_ path: String, orFailWith missing: SyncReport.Failure) throws -> Folder {
        do {
            return try Folder(path: path)
        } catch let error as FileError {
            switch error.code {
            case ENOENT, ENOTDIR: throw missing
            case EPERM, EACCES: throw SyncReport.Failure.other("macOS didn't allow access to \(path).")
            default: throw error
            }
        }
    }

    private func run() throws -> SyncReport {
        if !job.isPreview {
            if volume.isReadOnly { throw SyncReport.Failure.other("The disk of the copy is read-only.") }
            // Held until the worker ends. Some network disks have no locks, and then there's none.
            if flock(destination.descriptor, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK {
                throw SyncReport.Failure.busy
            }
        }
        if job.mirrorsDeletions, !job.allowsEmptySource, job.scope == .everything, try isOnlySourceEmpty() {
            var report = SyncReport()
            report.isSourceEmpty = true
            report.pendingDeletions = try destination.items().filter { !isSkipped($0, in: "") }
                .reduce(0) { try $0 + destination.count($1) }
            return report
        }

        switch job.scope {
        case .everything: queue.add("")
        case .folders(let folders):
            for folder in folders {
                do {
                    _ = try Folder(folder, in: source)
                    _ = try destination.makeFolders(folder)
                    queue.add(folder)
                } catch {
                    var report = SyncReport()
                    report.needsEverything = true
                    return report
                }
            }
        }
        queue.run(sync)
        let (report, checkedFolders) = state.withLockUnchecked { ($0.report, $0.checkedFolders) }
        if checkedFolders == 0, report.problemCount == 0, report.failure == nil {
            // Doing nothing must never look like success.
            throw SyncReport.Failure.other("The folder couldn't be checked.")
        }
        try delete()
        if !job.isPreview {
            for (path, permissions) in state.withLockUnchecked({ $0.restricted }).reversed() {
                if let folder = try? Folder(path, in: destination) { fchmod(folder.descriptor, permissions) }
            }
            if job.scope == .everything { emptyOldArchives() }
        }
        return state.withLockUnchecked { $0.report }
    }

    private func isOnlySourceEmpty() throws -> Bool {
        try !source.items().contains { !isSkipped($0, in: "") }
            && destination.items().contains { !isSkipped($0, in: "") }
    }

    private func isSkipped(_ item: Item, in folder: String) -> Bool {
        FileCopier.isTemporary(item.name) || (folder.isEmpty && item.name == Self.archiveName)
            || rules.skips(Paths.join(folder, item.name), name: item.name, isFolder: item.kind == .folder)
    }

    // MARK: - Copying

    /// Copies what's missing or different in one folder, and queues the folders in it.
    private func sync(_ path: String) {
        do {
            let from = try Folder(path, in: source), to = try Folder(path, in: destination)
            let sources = try from.items().filter { $0.kind != .other && !isSkipped($0, in: path) }
            var copies: [String: Item] = [:]
            for item in try to.items() {
                if FileCopier.isTemporary(item.name) {
                    // Left behind by a sync that was interrupted.
                    if !job.isPreview, item.kind != .folder { try? to.delete(item) }
                } else if !isSkipped(item, in: path) {
                    copies[item.name] = item
                }
            }
            state.withLockUnchecked { $0.checkedFolders += 1 }
            allowChanges(to: to, like: try from.info(), at: path)

            // Exact names go first. Only then can a name that differs in case be a renamed file.
            var unmatched: [Item] = []
            for item in sources {
                if let copy = copies.removeValue(forKey: item.name) {
                    sync(item, over: copy, from: from, to: to, in: path)
                } else {
                    unmatched.append(item)
                }
            }
            for item in withoutNameClashes(unmatched, among: sources, in: path) {
                let copy = renamedCopy(of: item, in: &copies, folder: to)
                sync(item, over: copy, from: from, to: to, in: path)
            }
            if job.mirrorsDeletions { try addDeletions(Array(copies.values), in: path, from: to) }
        } catch let error as FileError where error.code == ENOENT {
            // Deleted in the meantime, which is a change of its own.
        } catch {
            report(error, at: path)
        }
    }

    private func sync(_ item: Item, over copy: Item?, from: Folder, to: Folder, in folder: String) {
        let path = Paths.join(folder, item.name)
        do {
            if let copy, copy.kind != item.kind, copy.kind == .folder || item.kind == .folder {
                replace(copy, in: folder)
            } else if item.kind == .folder {
                // A preview only needs folders that exist on both sides.
                if copy == nil {
                    if job.isPreview { return }
                    if mkdirat(to.descriptor, item.name, item.permissions | 0o700) != 0, errno != EEXIST {
                        throw FileError()
                    }
                } else if !job.isPreview, volume.hasPermissions, let copy, copy.permissions != item.permissions {
                    fchmodat(to.descriptor, item.name, item.permissions | 0o700, AT_SYMLINK_NOFOLLOW)
                }
                queue.add(path)
            } else if !job.isPreview {
                try syncContents(item, over: copy, from: from, to: to, path: path)
            }
        } catch let error as FileError where error.code == ENOENT {
            // Deleted in the meantime.
        } catch {
            report(error, at: path)
        }
    }

    private func syncContents(_ item: Item, over copy: Item?, from: Folder, to: Folder, path: String) throws {
        if item.kind == .link {
            if let copy, copy.kind == .link, try from.linkTarget(item.name) == to.linkTarget(copy.name) { return }
            try copier.copyLink(item, from: from, to: to, replacing: copy)
        } else {
            if let copy, copy.kind == .file, try isUpToDate(copy, for: item, from: from, to: to, path: path) {
                if volume.hasPermissions, copy.permissions != item.permissions {
                    fchmodat(to.descriptor, copy.name, item.permissions, AT_SYMLINK_NOFOLLOW)
                }
                return
            }
            _ = try copier.copyFile(item, from: from, to: to, replacing: copy)
        }
        state.withLockUnchecked { $0.report.copied += 1 }
    }

    private func isUpToDate(_ copy: Item, for item: Item, from: Folder, to: Folder, path: String) throws -> Bool {
        guard item.info.st_size == copy.info.st_size else { return false }
        let date = item.info.st_mtimespec, copyDate = copy.info.st_mtimespec
        let isExact = date.tv_sec == copyDate.tv_sec && date.tv_nsec == copyDate.tv_nsec
        let isTouched = job.changes.contains(path)
        if isExact, !isTouched { return true }
        guard abs(date.tv_sec - copyDate.tv_sec) <= 2 else { return false }

        // The dates can't tell. Only reading can, unless that would download the copy.
        if copy.isInCloudOnly { return isExact || copyDate.tv_nsec == 0 }
        if !isTouched, !volume.hasExactDates { return true }
        if isExact, item.info.st_size > Self.maxComparedSize { return true }
        guard try copier.haveSameContents(item, in: from, and: copy, in: to) else { return false }
        if !isExact, volume.hasExactDates {
            var dates = [date, date]
            utimensat(to.descriptor, copy.name, &dates, AT_SYMLINK_NOFOLLOW)
        }
        return true
    }

    /// Makes sure that a folder of the copy can be changed, and remembers to restore its permissions.
    private func allowChanges(to folder: Folder, like info: stat, at path: String) {
        let permissions = info.st_mode & 0o777
        guard !job.isPreview, volume.hasPermissions, permissions & 0o700 != 0o700 else { return }
        fchmod(folder.descriptor, permissions | 0o700)
        state.withLockUnchecked { $0.restricted.append((path, permissions)) }
    }

    /// Leaves out files that differ only in case from another one, if the disk of the copy can't tell them apart.
    private func withoutNameClashes(_ items: [Item], among all: [Item], in folder: String) -> [Item] {
        guard volume.ignoresCase, !sourceIgnoresCase, !items.isEmpty else { return items }
        let unmatched = Set(items.map(\.name))
        var taken = Set(all.map(\.name).filter { !unmatched.contains($0) }.map { $0.lowercased() })
        return items.filter { item in
            if taken.insert(item.name.lowercased()).inserted { return true }
            addProblem("Another item's name differs only in upper and lower case", at: Paths.join(folder, item.name))
            return false
        }
    }

    /// Finds a copy whose name differs only in case, and renames it.
    private func renamedCopy(of item: Item, in copies: inout [String: Item], folder: Folder) -> Item? {
        guard volume.ignoresCase, !copies.isEmpty else { return nil }
        let name = item.name.lowercased()
        guard let old = copies.keys.first(where: { $0.lowercased() == name }), let copy = copies.removeValue(forKey: old)
        else { return nil }
        if job.isPreview { return copy }
        renameat(folder.descriptor, old, folder.descriptor, item.name)
        return Item(name: item.name, info: copy.info)
    }

    // MARK: - Deleting

    private func addDeletions(_ extras: [Item], in path: String, from folder: Folder) throws {
        let names = Set(extras.map(\.name))
        let deletions = try extras.filter { item in
            // On disks without extended attributes, "._name" belongs to "name".
            if !volume.hasAttributes, item.name.hasPrefix("._"), !names.contains(String(item.name.dropFirst(2))) {
                return false
            }
            // Skips what was just replaced under a name that the disk considers the same.
            return try folder.item(item.name).map { item.isSame(as: $0.info) } ?? false
        }.map { Deletion(folder: path, item: $0, isReplaced: false) }
        guard !deletions.isEmpty else { return }
        state.withLockUnchecked { $0.deletions += deletions }
    }

    private func replace(_ copy: Item, in folder: String) {
        state.withLockUnchecked { $0.deletions.append(Deletion(folder: folder, item: copy, isReplaced: true)) }
    }

    private func delete() throws {
        let deletions = state.withLockUnchecked { $0.deletions }
        guard !deletions.isEmpty, state.withLockUnchecked({ $0.report.failure }) == nil else { return }

        let count = try deletions.reduce(0) { try $0 + Folder($1.folder, in: destination).count($1.item) }
        // Without mirroring, only items that are in the way are moved, and always to the archive.
        if job.isPreview || (job.mirrorsDeletions && count > job.maxDeletions ?? .max) {
            state.withLockUnchecked { $0.report.pendingDeletions = count }
            return
        }
        // A disk that was removed while copying can look like an empty folder.
        guard try isStillThere(source, at: job.source) else { throw SyncReport.Failure.sourceMissing }
        guard try isStillThere(destination, at: job.destination) else { throw SyncReport.Failure.destinationMissing }

        for deletion in deletions {
            do {
                if try delete(deletion) { state.withLockUnchecked { $0.report.deleted += 1 } }
            } catch {
                report(error, at: Paths.join(deletion.folder, deletion.item.name))
            }
        }
        // Now there's room for what replaces them.
        let folders = Set(deletions.filter(\.isReplaced).map(\.folder))
        guard !folders.isEmpty else { return }
        state.withLockUnchecked { $0.deletions = [] }
        folders.forEach(queue.add)
        queue.run(sync)
    }

    private func delete(_ deletion: Deletion) throws -> Bool {
        let folder = try Folder(deletion.folder, in: destination), item = deletion.item
        // Only what was seen before is deleted, and only if the source still doesn't have it.
        guard let current = try folder.item(item.name), item.isSame(as: current.info) else { return false }
        if !deletion.isReplaced, try isInSource(item.name, in: deletion.folder) { return false }

        if job.keepsDeleted || !job.mirrorsDeletions {
            try archive(current, from: folder, path: deletion.folder)
        } else {
            try folder.delete(current)
        }
        return true
    }

    private func isInSource(_ name: String, in path: String) throws -> Bool {
        let folder = try Folder(path, in: source)
        guard try folder.item(name) != nil else { return false }
        // The source may also find it under a name that differs in case.
        return try !sourceIgnoresCase || folder.items().contains { $0.name == name }
    }

    // MARK: - Archive

    private func archive(_ item: Item, from folder: Folder, path: String) throws {
        var archive = try destination.makeFolders(Paths.join(Self.archiveName, job.today))
        for part in path.split(separator: "/").map(String.init) {
            // A file with the name of this folder may have been deleted earlier.
            let name = try freeName(for: part, in: archive) { $0.kind == .folder }
            archive = try archive.makeFolders(name)
        }
        if item.isLocked { folder.unlock(item.name) }
        // The same file can be deleted more than once a day.
        let name = try freeName(for: item.name, in: archive) { _ in false }
        try check(renameat(folder.descriptor, item.name, archive.descriptor, name))
    }

    /// The name itself or, if something else has it, one with a number.
    private func freeName(for name: String, in folder: Folder, orReuse canReuse: (Item) -> Bool) throws -> String {
        for number in 1...1000 {
            let candidate = number == 1 ? name : "\(name) (\(number))"
            guard let existing = try folder.item(candidate) else { return candidate }
            if canReuse(existing) { return candidate }
        }
        throw FileError(EEXIST)
    }

    private func emptyOldArchives() {
        guard !job.oldestKept.isEmpty, let archive = try? Folder(Self.archiveName, in: destination),
            let days = try? archive.items()
        else { return }
        for day in days where day.kind == .folder && Self.isDay(day.name) && day.name < job.oldestKept {
            do { try archive.delete(day) } catch { report(error, at: Paths.join(Self.archiveName, day.name)) }
        }
    }

    /// Whether a name looks like "2026-12-24". Anything else in the archive isn't ours to delete.
    static func isDay(_ name: String) -> Bool {
        name.utf8.count == 10
            && name.utf8.enumerated().allSatisfy { index, character in
                index == 4 || index == 7 ? character == UInt8(ascii: "-") : (48...57).contains(character)
            }
    }

    // MARK: - Problems

    private func isStillThere(_ folder: Folder, at path: String) throws -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        let opened = try folder.info()
        return info.st_ino == opened.st_ino && info.st_dev == opened.st_dev
    }

    private func report(_ error: Error, at path: String) {
        // These affect the whole copy, so going on would only repeat them.
        if let error = error as? FileError, [ENOSPC, EDQUOT, EROFS, ENXIO, ENODEV].contains(error.code) {
            state.withLockUnchecked { $0.report.failure = .other(Self.describe(error)) }
            queue.cancel()
        } else {
            addProblem(Self.describe(error), at: path)
        }
    }

    private func addProblem(_ message: String, at path: String) {
        state.withLockUnchecked {
            $0.report.problemCount += 1
            if $0.report.problems.count < Self.maxListedProblems {
                $0.report.problems.append("\(path.isEmpty ? "The folder" : path): \(message)")
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        guard let error = error as? FileError else { return error.localizedDescription }
        return error.code == ENOSPC ? "The disk of the copy is full." : error.message
    }
}

extension SyncReport.Failure: Error {}

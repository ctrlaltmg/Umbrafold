import Foundation
import os

/// Copies single files so that the copy is always complete: it's made under a temporary name, then swapped in.
struct FileCopier: Sendable {
    static let temporaryPrefix = ".umbrafold-", temporarySuffix = ".tmp"
    private static let downloadSource = "com.apple.metadata:kMDItemWhereFroms"
    private static let blockSize = 1 << 20

    let volume: Volume
    private let canClone = OSAllocatedUnfairLock(initialState: true)

    init(volume: Volume) { self.volume = volume }

    static func isTemporary(_ name: String) -> Bool {
        name.hasPrefix(temporaryPrefix) && name.hasSuffix(temporarySuffix)
    }

    /// Returns the size of the file.
    func copyFile(_ item: Item, from source: Folder, to destination: Folder, replacing old: Item?) throws -> Int64 {
        let input = try check(
            openat(source.descriptor, item.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC))
        defer { close(input) }
        var info = stat()
        try check(fstat(input, &info))
        // Swapped for something else since the folder was listed. That's a change of its own, handled next.
        guard info.st_mode & S_IFMT == S_IFREG else { throw FileError(ENOENT) }

        try swapIn(item.name, in: destination, replacing: old) { temporary in
            if try !clone(input, info, to: temporary, in: destination) {
                try write(input, info, to: temporary, in: destination)
            }
        }
        return info.st_size
    }

    func copyLink(_ item: Item, from source: Folder, to destination: Folder, replacing old: Item?) throws {
        let target = try source.linkTarget(item.name)
        try swapIn(item.name, in: destination, replacing: old) { temporary in
            try check(symlinkat(target, destination.descriptor, temporary))
        }
    }

    private func swapIn(
        _ name: String, in folder: Folder, replacing old: Item?, make: (String) throws -> Void
    ) throws {
        let temporary = Self.temporaryPrefix + UUID().uuidString + Self.temporarySuffix
        do {
            try make(temporary)
            if let old, old.isLocked { folder.unlock(old.name) }
            try check(renameat(folder.descriptor, temporary, folder.descriptor, name))
        } catch {
            unlinkat(folder.descriptor, temporary, 0)
            throw error
        }
    }

    /// Makes an instant copy that shares its storage with the original. Only works within one APFS disk.
    private func clone(_ input: Int32, _ info: stat, to name: String, in folder: Folder) throws -> Bool {
        guard canClone.withLock({ $0 }) else { return false }
        guard fclonefileat(input, folder.descriptor, name, UInt32(CLONE_NOOWNERCOPY)) == 0 else {
            guard [EXDEV, ENOTSUP, EINVAL].contains(errno) else { throw FileError() }
            canClone.withLock { $0 = false }
            return false
        }
        let isLocked = info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND) != 0
        let isPrivileged = info.st_mode & 0o7000 != 0
        let hasDownloadSource = fgetxattr(input, Self.downloadSource, nil, 0, 0, 0) >= 0
        guard isLocked || isPrivileged || hasDownloadSource else { return true }

        if isLocked { folder.unlock(name) }
        try check(fchmodat(folder.descriptor, name, 0o600, AT_SYMLINK_NOFOLLOW))
        let output = try check(openat(folder.descriptor, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC))
        defer { close(output) }
        try finish(output, info)
        return true
    }

    private func write(_ input: Int32, _ info: stat, to name: String, in folder: Folder) throws {
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        let output = try check(openat(folder.descriptor, name, flags, 0o600))
        var isOpen = true
        defer { if isOpen { close(output) } }

        let parts = volume.hasAttributes ? COPYFILE_DATA | COPYFILE_XATTR : COPYFILE_DATA
        try check(fcopyfile(input, output, nil, copyfile_flags_t(parts)))
        try finish(output, info)
        // Network disks report some write errors only here.
        isOpen = false
        try check(close(output))
    }

    /// Gives a copy the permissions and date of the original.
    private func finish(_ output: Int32, _ info: stat) throws {
        // The address a file was downloaded from is private, and the copy may be on its way to a cloud.
        fremovexattr(output, Self.downloadSource, 0)
        // Never carries over the right to run as another user.
        if volume.hasPermissions { fchmod(output, info.st_mode & 0o777) }
        var dates = [info.st_mtimespec, info.st_mtimespec]
        try check(futimens(output, &dates))
    }

    /// Whether two files hold the same bytes.
    func haveSameContents(_ item: Item, in source: Folder, and copy: Item, in destination: Folder) throws -> Bool {
        let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let one = try check(openat(source.descriptor, item.name, flags))
        defer { close(one) }
        let other = try check(openat(destination.descriptor, copy.name, flags))
        defer { close(other) }
        let blocks = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.blockSize * 2, alignment: 16_384)
        defer { blocks.deallocate() }
        let first = UnsafeMutableRawBufferPointer(rebasing: blocks[..<Self.blockSize])
        let second = UnsafeMutableRawBufferPointer(rebasing: blocks[Self.blockSize...])
        while true {
            let count = try readBlock(one, into: first)
            guard try readBlock(other, into: second) == count else { return false }
            if count == 0 { return true }
            if memcmp(first.baseAddress!, second.baseAddress!, count) != 0 { return false }
        }
    }

    /// Fills the block unless the file ends first.
    private func readBlock(_ file: Int32, into block: UnsafeMutableRawBufferPointer) throws -> Int {
        var total = 0
        while total < block.count {
            let count = read(file, block.baseAddress! + total, block.count - total)
            if count == 0 { break }
            if count < 0, errno != EINTR { throw FileError() }
            total += max(0, count)
        }
        return total
    }
}

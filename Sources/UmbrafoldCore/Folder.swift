import Foundation

/// A failed system call.
struct FileError: Error {
    let code: Int32
    init(_ code: Int32 = errno) { self.code = code }
    var message: String { String(cString: strerror(code)) }
}

/// Throws if a system call reported an error.
@discardableResult
func check(_ result: Int32) throws -> Int32 {
    guard result >= 0 else { throw FileError() }
    return result
}

struct Item {
    enum Kind { case file, folder, link, other }

    let name: String
    let info: stat

    var kind: Kind {
        switch info.st_mode & S_IFMT {
        case S_IFREG: .file
        case S_IFDIR: .folder
        case S_IFLNK: .link
        default: .other
        }
    }
    var permissions: mode_t { info.st_mode & 0o777 }
    var isLocked: Bool { info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND) != 0 }
    /// Whether the contents are only in the cloud, so that reading them would download them.
    var isInCloudOnly: Bool { info.st_flags & 0x4000_0000 != 0 }

    func isSame(as other: stat) -> Bool { info.st_ino == other.st_ino && info.st_dev == other.st_dev }
}

/// An open folder. Everything inside is reached from here and never through a symbolic link, so nothing that
/// changes on the way can lead outside.
final class Folder: Sendable {
    let descriptor: Int32

    init(path: String) throws {
        descriptor = try check(open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC))
    }

    /// Opens a folder below `root`. An empty path is `root` itself.
    init(_ path: String, in root: Folder) throws {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        descriptor = try check(openat(root.descriptor, path.isEmpty ? "." : path, flags))
    }

    deinit { close(descriptor) }

    func info() throws -> stat {
        var info = stat()
        try check(fstat(descriptor, &info))
        return info
    }

    func item(_ name: String) throws -> Item? {
        var info = stat()
        if fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return Item(name: name, info: info) }
        if errno == ENOENT { return nil }
        throw FileError()
    }

    func items() throws -> [Item] {
        // Reading moves the position of the descriptor, so it gets its own.
        let copy = try check(openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC))
        guard let stream = fdopendir(copy) else {
            let error = FileError()
            close(copy)
            throw error
        }
        defer { closedir(stream) }
        var items: [Item] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw FileError() }
                return items
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            }
            if name != ".", name != "..", let item = try item(name) { items.append(item) }
        }
    }

    func linkTarget(_ name: String) throws -> String {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let count = readlinkat(descriptor, name, &buffer, buffer.count)
        guard count >= 0 else { throw FileError() }
        return String(decoding: buffer[..<count], as: UTF8.self)
    }

    /// Creates the folders of a path that don't exist yet, and opens the last one.
    func makeFolders(_ path: String) throws -> Folder {
        var folder = try Folder("", in: self)
        for name in path.split(separator: "/").map(String.init) {
            if mkdirat(folder.descriptor, name, 0o700) != 0, errno != EEXIST { throw FileError() }
            folder = try Folder(name, in: folder)
        }
        return folder
    }

    /// Deletes an item and everything in it, without following links.
    func delete(_ item: Item) throws {
        if item.isLocked { unlock(item.name) }
        guard item.kind == .folder else {
            try check(unlinkat(descriptor, item.name, 0))
            return
        }
        let folder = try changeable(item)
        for child in try folder.items() { try folder.delete(child) }
        try check(unlinkat(descriptor, item.name, AT_REMOVEDIR))
    }

    /// The number of items that deleting this one would delete.
    func count(_ item: Item) throws -> Int {
        guard item.kind == .folder else { return 1 }
        let folder = try Folder(item.name, in: self)
        return try folder.items().reduce(1) { try $0 + folder.count($1) }
    }

    func unlock(_ name: String) {
        let file = openat(descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return }
        fchflags(file, 0)
        close(file)
    }

    /// Opens a folder of the copy for changes, even if it's read-only.
    private func changeable(_ item: Item) throws -> Folder {
        if item.permissions & 0o700 != 0o700 {
            fchmodat(descriptor, item.name, item.permissions | 0o700, AT_SYMLINK_NOFOLLOW)
        }
        return try Folder(item.name, in: self)
    }
}

/// What the disk of the copy can store.
struct Volume {
    let isReadOnly: Bool
    /// Whether file dates are exact. Other disks can round them by up to two seconds.
    let hasExactDates: Bool
    let hasPermissions: Bool
    /// Whether extended attributes, such as Finder tags, are part of the file. Elsewhere they become "._" files.
    let hasAttributes: Bool
    let ignoresCase: Bool

    init(_ folder: Folder) throws {
        var info = statfs()
        try check(fstatfs(folder.descriptor, &info))
        let type = withUnsafeBytes(of: info.f_fstypename) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        isReadOnly = info.f_flags & UInt32(MNT_RDONLY) != 0
        hasExactDates = type == "apfs"
        hasPermissions = ["apfs", "hfs", "nfs"].contains(type)
        hasAttributes = ["apfs", "hfs"].contains(type)
        ignoresCase = fpathconf(folder.descriptor, _PC_CASE_SENSITIVE) != 1
    }
}

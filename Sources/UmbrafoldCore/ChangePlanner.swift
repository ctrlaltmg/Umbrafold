import Foundation

/// What a sync covers.
public enum SyncScope: Codable, Equatable, Sendable {
    case everything
    /// These folders and what's in them, relative to the source.
    case folders([String])
}

/// Turns changed paths into the smallest set of folders that covers them.
enum ChangePlanner {
    /// Beyond this many separate folders, checking everything is simpler and about as fast.
    static let maxFolders = 64

    /// - Parameters:
    ///   - changes: changed paths, relative to the source.
    ///   - exists: whether a folder still exists in the source.
    static func scope(for changes: Set<String>, exists: (String) -> Bool) -> SyncScope {
        var folders: Set<String> = []
        for change in changes {
            // The folder that holds the change, so that additions, deletions and renames are all seen.
            var folder = (change as NSString).deletingLastPathComponent
            while !folder.isEmpty, !exists(folder) { folder = (folder as NSString).deletingLastPathComponent }
            if folder.isEmpty { return .everything }
            folders.insert(folder)
        }
        let topmost = folders.filter { folder in
            var parent = (folder as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                if folders.contains(parent) { return false }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return true
        }
        return topmost.isEmpty || topmost.count > maxFolders ? .everything : .folders(topmost.sorted())
    }
}

import Foundation

public enum Paths {
    /// The path with every symbolic link followed, or nil if nothing is there.
    public static func resolved(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    public static func isInside(_ child: String, _ parent: String) -> Bool {
        child.hasPrefix(parent.hasSuffix("/") ? parent : parent + "/")
    }

    public static func overlap(_ one: String, _ other: String) -> Bool {
        one == other || isInside(one, other) || isInside(other, one)
    }

    public static func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    /// Joins paths relative to a folder, where "" is the folder itself.
    static func join(_ folder: String, _ name: String) -> String {
        folder.isEmpty ? name : folder + "/" + name
    }
}

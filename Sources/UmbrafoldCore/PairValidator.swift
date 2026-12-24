import Foundation

public enum PairProblem: LocalizedError, Equatable {
    case notAFolder(String)
    case same, nested
    case unsafeDestination(String)
    case overlapsOtherPair

    public var errorDescription: String? {
        switch self {
        case .notAFolder(let path): "\(Paths.abbreviated(path)) isn't a folder."
        case .same: "Both are the same folder."
        case .nested: "One folder is inside the other. Choose two separate folders."
        case .unsafeDestination(let path):
            "\(Paths.abbreviated(path)) can't hold a copy. Choose or create a separate folder for it."
        case .overlapsOtherPair: "This overlaps a folder that's already being synced."
        }
    }
}

/// Refuses pairs that could overwrite or delete something unexpected.
public enum PairValidator {
    public static func check(
        source: String,
        destination: String,
        others: [SyncPair],
        home: String = NSHomeDirectory()
    ) throws(PairProblem) {
        let source = try folder(source), destination = try folder(destination)
        if source == destination { throw .same }
        if Paths.overlap(source, destination) { throw .nested }
        if !isSafe(destination, home: Paths.resolved(home) ?? home) { throw .unsafeDestination(destination) }

        for other in others {
            let otherSource = Paths.resolved(other.source) ?? other.source
            let otherDestination = Paths.resolved(other.destination) ?? other.destination
            // Copying into another pair's source would change the originals. Two pairs sharing a destination
            // would delete each other's files.
            if Paths.overlap(destination, otherSource) || Paths.overlap(destination, otherDestination) {
                throw .overlapsOtherPair
            }
        }
    }

    private static func folder(_ path: String) throws(PairProblem) -> String {
        var isFolder: ObjCBool = false
        guard let resolved = Paths.resolved(path),
            FileManager.default.fileExists(atPath: resolved, isDirectory: &isFolder), isFolder.boolValue
        else { throw .notAFolder(path) }
        return resolved
    }

    /// A copy needs a folder of its own, away from the system and from folders that other apps use.
    private static func isSafe(_ path: String, home: String) -> Bool {
        let system = [
            "/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/opt", "/cores", "/dev",
            "/private/etc", "/private/var/db", "/private/var/root", home + "/Applications",
        ]
        if system.contains(where: { path == $0 || Paths.isInside(path, $0) }) { return false }

        let library = home + "/Library", cloud = library + "/CloudStorage", iCloud = library + "/Mobile Documents"
        let parent = (path as NSString).deletingLastPathComponent
        if path == library || Paths.isInside(path, library) {
            // Inside a cloud drive is fine. Its top folder isn't.
            return (Paths.isInside(path, cloud) || Paths.isInside(path, iCloud)) && parent != cloud && parent != iCloud
        }

        let personal = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public"].map {
            home + "/" + $0
        }
        let hidden = Paths.isInside(path, home) && path.dropFirst(home.count + 1).hasPrefix(".")
        return !hidden && !personal.contains(path)
            && !["/", "/Users", "/Volumes", "/private", "/private/tmp", "/private/var", home].contains(path)
            && parent != "/Users" && parent != "/Volumes"
    }
}

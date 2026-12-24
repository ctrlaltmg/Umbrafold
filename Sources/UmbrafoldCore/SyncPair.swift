import Foundation

/// One folder and the place its copy is kept.
public struct SyncPair: Codable, Identifiable, Equatable, Sendable {
    public static let defaultExcludes = [
        ".DS_Store", "node_modules/", "target/", "__pycache__/", ".venv/", ".build/",
    ]
    public static let defaultMaxDeletions = 500

    public var id: UUID
    public var source: String
    public var destination: String
    /// Whether files deleted from the source are deleted from the copy too.
    public var mirrorDeletions: Bool
    /// Whether deleted files stay in the copy's archive folder for 30 days.
    public var keepDeleted: Bool
    /// Deleting more items than this at once needs the user's approval. 0 means never ask.
    public var maxDeletions: Int
    /// Names and patterns to skip. A trailing "/" matches folders only.
    public var excludes: [String]
    public var isPaused: Bool

    public init(
        id: UUID = UUID(),
        source: String,
        destination: String,
        mirrorDeletions: Bool = true,
        keepDeleted: Bool = true,
        maxDeletions: Int = defaultMaxDeletions,
        excludes: [String] = defaultExcludes,
        isPaused: Bool = false
    ) {
        self.id = id
        self.source = source
        self.destination = destination
        self.mirrorDeletions = mirrorDeletions
        self.keepDeleted = keepDeleted
        self.maxDeletions = maxDeletions
        self.excludes = excludes
        self.isPaused = isPaused
    }

    /// Missing values get the safe default, so a hand-edited settings file still loads.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
            source: values.decode(String.self, forKey: .source),
            destination: values.decode(String.self, forKey: .destination),
            mirrorDeletions: values.decodeIfPresent(Bool.self, forKey: .mirrorDeletions) ?? true,
            keepDeleted: values.decodeIfPresent(Bool.self, forKey: .keepDeleted) ?? true,
            maxDeletions: max(0, values.decodeIfPresent(Int.self, forKey: .maxDeletions) ?? Self.defaultMaxDeletions),
            excludes: values.decodeIfPresent([String].self, forKey: .excludes) ?? Self.defaultExcludes,
            isPaused: values.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        )
    }

    public var name: String { (source as NSString).lastPathComponent }

    /// Where the copy is, in a few words: the cloud drive, the disk or the folder.
    public var place: String {
        let parts = destination.split(separator: "/").map(String.init)
        if let index = parts.firstIndex(of: "CloudStorage"), index + 1 < parts.count {
            // Such as "ProtonDrive-name@example.com-folder". The account isn't shown.
            let drive = String(parts[index + 1].prefix { $0 != "-" })
            return drive.replacing(/([a-z])([A-Z])/) { "\($0.1) \($0.2)" }
        }
        if parts.contains("Mobile Documents") { return "iCloud Drive" }
        if parts.first == "Volumes", parts.count > 1 { return parts[1] }
        return parts.last ?? destination
    }
}

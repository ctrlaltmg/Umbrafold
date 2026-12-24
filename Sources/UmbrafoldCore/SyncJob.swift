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
    public enum Failure: Error, Codable, Equatable, Sendable {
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

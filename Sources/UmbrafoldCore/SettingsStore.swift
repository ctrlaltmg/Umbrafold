import Foundation

public struct Settings: Codable, Equatable, Sendable {
    public var pairs: [SyncPair] = []
    public var notifies = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        pairs = try values.decodeIfPresent([SyncPair].self, forKey: .pairs) ?? []
        notifies = try values.decodeIfPresent(Bool.self, forKey: .notifies) ?? true
    }
}

/// Reads and writes the settings file, which only the user can open.
public struct SettingsStore: Sendable {
    let file: URL

    public init(file: URL = AppFiles.settings) { self.file = file }

    /// Throws if the file exists but can't be used, so that it's never replaced by empty settings.
    public func load() throws -> Settings {
        guard FileManager.default.fileExists(atPath: file.path) else { return Settings() }
        return try JSONDecoder().decode(Settings.self, from: Data(contentsOf: file))
    }

    public func save(_ settings: Settings) throws {
        AppFiles.createPrivateFolder(file.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(settings).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

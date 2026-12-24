import Foundation

/// A small activity log. It stays on this Mac.
public enum Log {
    static let maxSize = 1_000_000
    private static let queue = DispatchQueue(label: "Umbrafold.log")

    public static func write(_ message: String) {
        // Tests and measurements use the same code, but aren't the app's activity.
        if Bundle.main.bundleIdentifier == AppFiles.identifier { write(message, to: AppFiles.log) }
    }

    static func write(_ message: String, to file: URL) {
        // File names can contain line breaks, which could fake an entry.
        let line = message.map { $0.isNewline ? " " : String($0) }.joined()
        let time = Date().formatted(
            .verbatim(
                "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                timeZone: .current,
                calendar: Calendar(identifier: .gregorian)
            )
        )
        queue.async { append(Data("\(time) \(line)\n".utf8), to: file) }
    }

    public static func read(from file: URL = AppFiles.log) -> String {
        queue.sync { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
    }

    /// Starts a new file above 1 MB and keeps the previous one.
    private static func append(_ data: Data, to file: URL) {
        AppFiles.createPrivateFolder(file.deletingLastPathComponent())
        var info = stat()
        if stat(file.path, &info) == 0, info.st_size > maxSize { rename(file.path, file.path + ".1") }
        let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try? handle.write(contentsOf: data)
    }
}

/// Everything the app stores. Both folders are named after its bundle identifier, so uninstallers recognize them.
public enum AppFiles {
    public static let identifier = "io.github.ctrlaltmg.umbrafold"
    public static let settings = library("Application Support").appending(path: "settings.json")
    public static let log = library("Logs").appending(path: "Umbrafold.log")

    private static func library(_ folder: String) -> URL {
        URL.libraryDirectory.appending(path: folder).appending(path: identifier)
    }

    static func createPrivateFolder(_ folder: URL) {
        try? FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }
}

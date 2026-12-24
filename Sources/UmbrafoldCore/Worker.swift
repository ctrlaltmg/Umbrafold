import Foundation

/// The program that does the copying. Before it touches a file, it gives up access to everything except the two
/// folders of one pair: no other files, no network, no other programs. That can't be undone.
public enum Worker {
    public static func main() -> Never {
        let report: SyncReport
        do {
            let job = try JSONDecoder().decode(SyncJob.self, from: FileHandle.standardInput.readToEnd() ?? Data())
            // Deleting opens a folder for each level, and the usual limit is only 256.
            var limit = rlimit(rlim_cur: 8192, rlim_max: 8192)
            setrlimit(RLIMIT_NOFILE, &limit)
            try lockDown(source: job.source, destination: job.destination, isPreview: job.isPreview)
            report = Mirror.run(job)
        } catch {
            report = SyncReport(failure: .other("The copy couldn't be started safely."))
        }
        let output = (try? JSONEncoder().encode(report)) ?? Data()
        try? FileHandle.standardOutput.write(contentsOf: output)
        exit(0)
    }

    /// The folders are passed as parameters, so their names can't change the meaning of the rules.
    private static let rules = """
        (version 1)
        (deny default)
        (allow file-read* (subpath (param "SOURCE")))
        (allow file-read* (subpath (param "DESTINATION")))
        """
    private static let writeRule = """
        (allow file-write* (subpath (param "DESTINATION")))
        """

    package static func lockDown(source: String, destination: String, isPreview: Bool) throws {
        guard source.hasPrefix("/"), destination.hasPrefix("/"), !Paths.overlap(source, destination)
        else { throw FileError(EINVAL) }

        let profile = isPreview ? rules : rules + "\n" + writeRule
        var parameters: [UnsafePointer<CChar>?] = ["SOURCE", source, "DESTINATION", destination].map {
            UnsafePointer(strdup($0))
        }
        parameters.append(nil)
        var message: UnsafeMutablePointer<CChar>?
        guard sandboxInit(profile, 0, parameters, &message) == 0 else { throw FileError(EPERM) }
    }
}

/// Apple's own sandbox, as used by browsers for their helper programs. It isn't in the public headers.
@_silgen_name("sandbox_init_with_parameters")
private func sandboxInit(
    _ profile: UnsafePointer<CChar>,
    _ flags: UInt64,
    _ parameters: UnsafePointer<UnsafePointer<CChar>?>,
    _ message: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32

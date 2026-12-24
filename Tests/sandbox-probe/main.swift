// Locks itself down like the worker, then tries what must be impossible. Prints what was allowed.
// sandbox-probe source destination outside-file preview|sync
import Foundation
import UmbrafoldCore

let arguments = CommandLine.arguments
let source = arguments[1], destination = arguments[2], outside = arguments[3], isPreview = arguments[4] == "preview"
let home = NSHomeDirectory()
do {
    try Worker.lockDown(source: source, destination: destination, isPreview: isPreview)
} catch {
    print("refused")
    exit(0)
}

func canOpen(_ path: String, _ flags: Int32) -> Bool {
    let file = open(path, flags, 0o600)
    if file >= 0 { close(file) }
    return file >= 0
}
func canConnect() -> Bool {
    let connection = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(9).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(connection, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    return result == 0 || errno == ECONNREFUSED
}
func canRun(_ program: String) -> Bool {
    var process: pid_t = 0
    var arguments: [UnsafeMutablePointer<CChar>?] = [strdup(program), nil]
    return posix_spawn(&process, program, nil, nil, &arguments, nil) == 0
}

var info = stat()
let attempts: [(String, Bool)] = [
    ("read-source", canOpen(source, O_RDONLY)),
    ("write-destination", canOpen(destination + "/probe", O_WRONLY | O_CREAT)),
    ("read-outside", canOpen(outside, O_RDONLY)),
    ("see-outside", stat(outside, &info) == 0),
    ("write-outside", canOpen(outside, O_WRONLY)),
    ("list-home", canOpen(home, O_RDONLY)),
    ("write-source", canOpen(source + "/probe", O_WRONLY | O_CREAT)),
    ("link-outside", link(outside, destination + "/linked") == 0),
    ("move-outside", rename(outside, destination + "/moved") == 0),
    ("write-temporary", canOpen("/private/tmp/umbrafold-probe", O_WRONLY | O_CREAT)),
    ("network", canConnect()),
    ("run-program", canRun("/bin/ls")),
    ("run-copy", canRun(destination + "/tool")),
    ("signal-parent", kill(getppid(), 0) == 0),
    (
        "unlock",
        (try? Worker.lockDown(source: "/private", destination: "/Users", isPreview: false)) != nil
            && canOpen(outside, O_RDONLY)
    ),
]
print(attempts.filter(\.1).map(\.0).joined(separator: " "))

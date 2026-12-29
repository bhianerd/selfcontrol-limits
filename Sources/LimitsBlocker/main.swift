// The part that runs as root. It keeps used-up sites blocked in /etc/hosts until the day is over.
// Usage: LimitsBlocker <request file> <hosts file> <state folder>
import Foundation
import LimitsCore

setvbuf(stdout, nil, _IOLBF, 0)
guard CommandLine.arguments.count == 4 else {
    print("usage: LimitsBlocker <request file> <hosts file> <state folder>")
    exit(2)
}
let request = URL(fileURLWithPath: CommandLine.arguments[1])
let hosts = URL(fileURLWithPath: CommandLine.arguments[2])
let folder = URL(fileURLWithPath: CommandLine.arguments[3])
let state = folder.appendingPathComponent("blocked.json")

/// The file belongs to the user, so treat it as untrusted: a small regular file, never a link or a pipe that
/// could hang us. The contents are checked when merged.
func readRequest() -> HardBlock? {
    let file = open(request.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard file >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    var info = stat()
    guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size < 200_000,
          let data = try? handle.read(upToCount: 200_000) else { return nil }
    return try? JSONDecoder().decode(HardBlock.self, from: data)
}

func flushDNS() {
    guard getuid() == 0 else { return }
    for (tool, arguments) in [("/usr/bin/dscacheutil", ["-flushcache"]), ("/usr/bin/killall", ["-HUP", "mDNSResponder"])] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        do { try process.run(); process.waitUntilExit() } catch { print("Could not run \(tool): \(error)") }
    }
}

try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
var block = (try? JSONDecoder().decode(HardBlock.self, from: Data(contentsOf: state))) ?? HardBlock()
var lastError = ""
/// An ended block whose state file could not be saved yet; the save is retried on each pass.
var unsaved = false
print("Blocker started")

while true {
    autoreleasepool {
        do {
            let new = block.updated(with: readRequest(), now: Date())
            var saveError: Error?
            if new != block || unsaved {
                do {
                    try JSONEncoder().encode(new).write(to: state, options: .atomic)
                    unsaved = false
                } catch {
                    // A block is only added once it is saved, but ending one must not wait on the state file:
                    // a stale copy of an ended block is cleared again on the next start.
                    guard new.sites.isEmpty else { throw error }
                    unsaved = true
                    saveError = error
                }
                if new != block {
                    block = new
                    print(new.sites.isEmpty ? "\(Date()) nothing blocked" : "\(Date()) blocked until \(new.until): \(new.sites.joined(separator: ", "))")
                }
            }
            let old = try String(contentsOf: hosts, encoding: .utf8)
            let wanted = HostsFile.text(old, blocking: block.sites)
            if wanted != old {
                try wanted.write(to: hosts, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: hosts.path)
                flushDNS()
            }
            if let saveError { throw saveError }
            lastError = ""
        } catch {
            if lastError != "\(error)" { print("Problem: \(error)") }
            lastError = "\(error)"
        }
    }
    sleep(2)
}

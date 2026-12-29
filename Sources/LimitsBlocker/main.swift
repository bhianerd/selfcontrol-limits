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

func readRequest() -> HardBlock? {
    // The file belongs to the user, so treat it as untrusted: regular, small, and checked when merged.
    guard let info = try? request.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
          info.isRegularFile == true, (info.fileSize ?? .max) < 200_000,
          let data = try? Data(contentsOf: request) else { return nil }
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
print("Blocker started")

while true {
    autoreleasepool {
        do {
            let new = block.updated(with: readRequest(), today: Tracker().dayKey(Date()))
            if new != block {
                try JSONEncoder().encode(new).write(to: state, options: .atomic)
                block = new
                print("\(new.day) blocked: \(new.sites.isEmpty ? "nothing" : new.sites.joined(separator: ", "))")
            }
            let old = try String(contentsOf: hosts, encoding: .utf8)
            let wanted = HostsFile.text(old, blocking: block.sites)
            if wanted != old {
                try wanted.write(to: hosts, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: hosts.path)
                flushDNS()
            }
            lastError = ""
        } catch {
            if lastError != "\(error)" { print("Problem: \(error)") }
            lastError = "\(error)"
        }
    }
    sleep(2)
}

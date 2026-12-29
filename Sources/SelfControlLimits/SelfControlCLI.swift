import Foundation

enum SelfControlCLI {
    static let path = "/Applications/SelfControl.app/Contents/MacOS/selfcontrol-cli"

    private static func run(_ arguments: [String]) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    static func isRunning() throws -> Bool {
        let output = try run(["is-running"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if output.hasSuffix("YES") { return true }
        if output.hasSuffix("NO") { return false }
        throw Probe.Failure(message: "unexpected is-running output")
    }

    /// Starts a block and waits for the password prompt. Returns the last line SelfControl printed.
    static func start(sites: [String], until end: Date, blocklist: URL) throws -> String {
        let plist: [String: Any] = ["BlockAsWhitelist": false, "HostBlacklist": sites]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: blocklist)
        let output = try run(["start", "--blocklist", blocklist.path, "--enddate", ISO8601DateFormatter().string(from: end)])
        return output.split(separator: "\n").last.map(String.init) ?? ""
    }
}

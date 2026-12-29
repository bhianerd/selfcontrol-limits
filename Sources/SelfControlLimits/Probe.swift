import AppKit
import LimitsCore

/// Reads what is in front: the app, and the active tab's host in Safari or Chrome.
enum Probe {
    static let urlScripts = [
        "com.apple.Safari": "URL of current tab of front window",
        "com.google.Chrome": "URL of active tab of front window",
    ]

    struct Failure: Error { let message: String }

    static func run(_ source: String) throws -> NSAppleEventDescriptor {
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error), error == nil else {
            throw Failure(message: error?[NSAppleScript.errorMessage] as? String ?? "script failed")
        }
        return result
    }

    static func tell(_ bundleID: String, _ command: String) throws -> NSAppleEventDescriptor {
        try run("with timeout of 3 seconds\ntell application id \"\(bundleID)\" to \(command)\nend timeout")
    }

    static func activeHost(_ bundleID: String) throws -> String? {
        guard let property = urlScripts[bundleID] else { return nil }
        let hasWindow = try tell(bundleID, "return (count of windows) > 0").booleanValue
        guard hasWindow, let url = try tell(bundleID, "get \(property)").stringValue else { return nil }
        return URL(string: url)?.host()?.lowercased()
    }

    static func blankActiveTab(_ bundleID: String) throws {
        guard let property = urlScripts[bundleID] else { return }
        _ = try tell(bundleID, "set \(property) to \"about:blank\"")
    }

    static func blockedHosts() -> Set<String> {
        guard let text = try? String(contentsOfFile: "/etc/hosts", encoding: .utf8) else { return [] }
        return Tracker.blockedHosts(inHostsFile: text)
    }

    static var screenIsOff: Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return true }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}

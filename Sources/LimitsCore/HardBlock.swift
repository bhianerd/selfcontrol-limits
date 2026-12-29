import Foundation

/// The sites blocked on one day. The helper writes one as a request; the root blocker keeps its own copy.
public struct HardBlock: Codable, Equatable {
    public var day: String // "2026-12-29"
    public var sites: [String]
    public init(day: String = "", sites: [String] = []) { self.day = day; self.sites = sites }

    static let maxSites = 1000

    /// Adds what is requested for today. Nothing is ever taken away before the day is over, and turning
    /// the clock back does not end a block.
    public func updated(with request: HardBlock?, today: String) -> HardBlock {
        var new = day < today ? HardBlock(day: today) : self
        guard let request, request.day == new.day else { return new }
        for site in request.sites.map({ $0.lowercased() }) where new.sites.count < Self.maxSites {
            if Config.isDomain(site), !new.sites.contains(site) { new.sites.append(site) }
        }
        return new
    }
}

/// Our section of /etc/hosts. SelfControl's section and everything else in the file are left alone.
public enum HostsFile {
    static let begin = "# BEGIN SELFCONTROL LIMITS BLOCK"
    static let end = "# END SELFCONTROL LIMITS BLOCK"

    /// A hosts file has no wildcards, so the usual subdomains are listed. The helper adds others as they are opened.
    static let prefixes = ["", "www.", "m.", "mobile.", "touch.", "old.", "new.", "web.", "app."]
    static let extras = [
        "youtube.com": ["youtu.be", "music.youtube.com", "tv.youtube.com"],
        "reddit.com": ["redd.it", "sh.reddit.com", "np.reddit.com"],
        "facebook.com": ["fb.com", "www.fb.com", "touch.facebook.com"],
    ]

    public static func names(for site: String) -> [String] {
        prefixes.map { $0 + site } + (extras[site] ?? [])
    }

    /// The file with our section replaced, or removed when there is nothing to block.
    public static func text(_ old: String, blocking sites: [String]) -> String {
        var inside = false
        var kept: [String] = []
        for line in old.components(separatedBy: "\n") {
            if line == begin { inside = true; continue }
            if line == end { inside = false; continue }
            // Only drop our own kind of line, so a damaged section cannot take others with it.
            if inside, line.hasPrefix("0.0.0.0\t") || line.hasPrefix("::\t") { continue }
            inside = false
            kept.append(line)
        }
        guard !sites.isEmpty else { return kept.joined(separator: "\n") }
        while kept.last == "" { kept.removeLast() }
        var seen: Set<String> = []
        let names = sites.flatMap(names).filter { seen.insert($0).inserted }
        let section = [begin] + names.flatMap { ["0.0.0.0\t\($0)", "::\t\($0)"] } + [end, ""]
        return (kept + section).joined(separator: "\n")
    }
}

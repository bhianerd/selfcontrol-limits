import Foundation

/// Sites blocked until a moment in time. The helper writes one as a request; the root blocker keeps its own copy.
/// The end is a fixed moment, not a day, so changing the time zone cannot end a block early.
public struct HardBlock: Codable, Equatable {
    public var until: Date
    public var sites: [String]
    public init(until: Date = .distantPast, sites: [String] = []) { self.until = until; self.sites = sites }

    static let maxSites = 1000
    /// The longest a block may have left: a day, plus room for a daylight saving change.
    static let longest: TimeInterval = 26 * 3600

    /// Adds what is requested. Nothing is ever taken away before the block is over.
    public func updated(with request: HardBlock?, now: Date) -> HardBlock {
        var new = until <= now ? HardBlock() : self
        // Further away than any real block: the clock was ahead and has been put right.
        let latest = now.addingTimeInterval(Self.longest)
        if new.until > latest { new.until = latest }
        guard let request, request.until > now, request.until <= latest else { return new }
        for site in request.sites.map({ $0.lowercased() }) where new.sites.count < Self.maxSites {
            if Config.isDomain(site), !new.sites.contains(site) { new.sites.append(site) }
        }
        if !new.sites.isEmpty { new.until = max(new.until, request.until) }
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

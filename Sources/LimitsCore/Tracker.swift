import Foundation

public struct Usage: Codable, Equatable {
    public var day: String
    /// Seconds used today. Keys are "site:youtube.com" or "app:com.example.App".
    public var seconds: [String: Double]
    public init(day: String = "", seconds: [String: Double] = [:]) {
        self.day = day
        self.seconds = seconds
    }
}

/// What is in front of the user at one check.
public struct Sample {
    public var bundleID: String
    public var host: String?
    /// Hosts that are blocked now. Time on their error pages is not counted.
    public var blockedHosts: Set<String>
    public init(bundleID: String, host: String? = nil, blockedHosts: Set<String> = []) {
        self.bundleID = bundleID
        self.host = host
        self.blockedHosts = blockedHosts
    }
}

/// A used-up limit, and the thing in front that has to go.
public struct OverLimit: Equatable {
    public enum Target: Equatable { case site(String), app(String) }
    public var target: Target
    /// The usage key of the limit: the site's, the app's, or their group's.
    public var key: String
    public var limit: Double

    public init(_ target: Target, key: String, limit: Double) {
        self.target = target
        self.key = key
        self.limit = limit
    }
}

public struct Tracker {
    /// The hour a new day starts, so a late night still counts toward the day before.
    static let resetHour = 8

    public private(set) var usage: Usage
    public var calendar: Calendar

    public init(usage: Usage = Usage(), calendar: Calendar = .autoupdatingCurrent) {
        self.usage = usage
        self.calendar = calendar
    }

    public static func matches(host: String, site: String) -> Bool {
        host == site || host.hasSuffix("." + site)
    }

    public func dayKey(_ date: Date) -> String {
        // By the clock, not by subtracting hours, so a daylight saving change does not move the reset.
        let early = calendar.component(.hour, from: date) < Self.resetHour
        let day = early ? calendar.date(byAdding: .day, value: -1, to: date)! : date
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public mutating func rollOver(now: Date) {
        let today = dayKey(now)
        if usage.day < today { usage = Usage(day: today) }
        usage.day = today // going back a day, by clock or time zone, is not a fresh allowance
    }

    public func endOfDay(_ date: Date) -> Date {
        calendar.nextDate(after: date, matching: DateComponents(hour: Self.resetHour, minute: 0, second: 0), matchingPolicy: .nextTime)!
    }

    public func minutes(_ key: String) -> Double { (usage.seconds[key] ?? 0) / 60 }

    /// Adds `elapsed` seconds to whatever the sample matches, and returns the limits that are used up
    /// for what is in front right now.
    public mutating func record(_ sample: Sample, elapsed: TimeInterval, config: Config, now: Date) -> [OverLimit] {
        rollOver(now: now)
        let open = limits(for: sample, config: config)
        for item in open { usage.seconds[item.key, default: 0] += elapsed }
        return open.filter { minutes($0.key) >= $0.limit }
    }

    /// Every limit that applies to what is in front, used up or not. Blocked sites are left out unless asked for.
    public func limits(for sample: Sample, config: Config, includingBlocked: Bool = false) -> [OverLimit] {
        let host = sample.host?.lowercased()
        func isOpen(_ site: String) -> Bool {
            guard let host, Self.matches(host: host, site: site) else { return false }
            return includingBlocked || (!sample.blockedHosts.contains(site) && !sample.blockedHosts.contains(host))
        }
        var found: [OverLimit] = []
        for limit in config.sites where isOpen(limit.site) {
            found.append(OverLimit(.site(limit.site), key: "site:\(limit.site)", limit: limit.minutes))
        }
        for limit in config.apps where limit.bundleID == sample.bundleID {
            found.append(OverLimit(.app(limit.bundleID), key: "app:\(limit.bundleID)", limit: limit.minutes))
        }
        // A group counts once per check, however many of its members match.
        for group in config.groups {
            if group.apps.contains(sample.bundleID) {
                found.append(OverLimit(.app(sample.bundleID), key: "group:\(group.name)", limit: group.minutes))
            } else if let site = group.sites.first(where: isOpen) {
                found.append(OverLimit(.site(site), key: "group:\(group.name)", limit: group.minutes))
            }
        }
        return found
    }

    /// The limit in front that runs out first, if it is time to warn: once half of it is used, then at 5 minutes
    /// and 1 minute left. `mark` is the warning reached, and `minutesLeft` the time that is really left.
    public func warning(for sample: Sample, config: Config) -> (item: OverLimit, mark: Double, minutesLeft: Double)? {
        let next = limits(for: sample, config: config)
            .map { (item: $0, left: $0.limit - minutes($0.key)) }
            .filter { $0.left > 0 }
            .min { $0.left < $1.left }
        guard let next else { return nil }
        let half = next.item.limit / 2
        // On short limits the half comes after the 5 or 1 minute mark, and replaces it.
        guard let mark = [half, 5, 1].filter({ $0 <= half && next.left <= $0 }).min() else { return nil }
        return (next.item, mark, next.left)
    }

    /// Every site whose own or group limit is used up today, so one block covers them all.
    public func sitesOverLimit(config: Config) -> [String] {
        let own = config.sites.filter { minutes("site:\($0.site)") >= $0.minutes }.map(\.site)
        let grouped = config.groups.filter { minutes("group:\($0.name)") >= $0.minutes }.flatMap(\.sites)
        var seen: Set<String> = []
        return (own + grouped).filter { seen.insert($0).inserted }
    }

    /// Domains blocked in /etc/hosts, by this app or by SelfControl.
    public static func blockedHosts(inHostsFile text: String) -> Set<String> {
        var inside = false
        var hosts: Set<String> = []
        for line in text.split(separator: "\n") {
            if line.contains("BEGIN SELFCONTROL") { inside = true; continue }
            if line.contains("END SELFCONTROL") { inside = false; continue }
            guard inside, !line.hasPrefix("#") else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2 { hosts.insert(parts[1].lowercased()) }
        }
        return hosts
    }
}

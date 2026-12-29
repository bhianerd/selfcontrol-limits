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
    /// Hosts SelfControl is blocking now. Time on their error pages is not counted.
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
    public private(set) var usage: Usage
    public var calendar: Calendar

    public init(usage: Usage = Usage(), calendar: Calendar = .current) {
        self.usage = usage
        self.calendar = calendar
    }

    public static func matches(host: String, site: String) -> Bool {
        host == site || host.hasSuffix("." + site)
    }

    public func dayKey(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public mutating func rollOver(now: Date) {
        let today = dayKey(now)
        if usage.day != today { usage = Usage(day: today) }
    }

    public func minutes(_ key: String) -> Double { (usage.seconds[key] ?? 0) / 60 }

    /// Adds `elapsed` seconds to whatever the sample matches, and returns the limits that are used up
    /// for what is in front right now.
    public mutating func record(_ sample: Sample, elapsed: TimeInterval, config: Config, now: Date) -> [OverLimit] {
        rollOver(now: now)
        var over: [OverLimit] = []
        func add(_ key: String, _ limit: Double, _ target: OverLimit.Target) {
            usage.seconds[key, default: 0] += elapsed
            if minutes(key) >= limit { over.append(OverLimit(target, key: key, limit: limit)) }
        }
        let host = sample.host?.lowercased()
        func isOpen(_ site: String) -> Bool {
            guard let host, Self.matches(host: host, site: site) else { return false }
            return !sample.blockedHosts.contains(site) && !sample.blockedHosts.contains(host)
        }
        for limit in config.sites where isOpen(limit.site) {
            add("site:\(limit.site)", limit.minutes, .site(limit.site))
        }
        for limit in config.apps where limit.bundleID == sample.bundleID {
            add("app:\(limit.bundleID)", limit.minutes, .app(limit.bundleID))
        }
        // A group counts once per check, however many of its members match.
        for group in config.groups {
            if group.apps.contains(sample.bundleID) {
                add("group:\(group.name)", group.minutes, .app(sample.bundleID))
            } else if let site = group.sites.first(where: isOpen) {
                add("group:\(group.name)", group.minutes, .site(site))
            }
        }
        return over
    }

    /// Every site whose own or group limit is used up today, so one block covers them all.
    public func sitesOverLimit(config: Config) -> [String] {
        let own = config.sites.filter { minutes("site:\($0.site)") >= $0.minutes }.map(\.site)
        let grouped = config.groups.filter { minutes("group:\($0.name)") >= $0.minutes }.flatMap(\.sites)
        var seen: Set<String> = []
        return (own + grouped).filter { seen.insert($0).inserted }
    }

    /// The end of a block starting now: the earliest of the cap, midnight and the next scheduled boundary.
    /// Nil when less than a minute is left.
    public func blockEnd(now: Date, config: Config) -> Date? {
        let cap = min(config.maxBlockMinutes, Config.hardMaxBlockMinutes)
        var end = now.addingTimeInterval(cap * 60)
        let startOfDay = calendar.startOfDay(for: now)
        if let midnight = calendar.date(byAdding: .day, value: 1, to: startOfDay) { end = min(end, midnight) }
        let weekday = calendar.component(.weekday, from: now) // 1 = Sunday, 7 = Saturday
        let isWeekday = (2...6).contains(weekday)
        for boundary in config.endBlocksBefore where isWeekday || !boundary.weekdaysOnly {
            guard let (h, m) = boundary.hourMinute,
                  let date = calendar.date(bySettingHour: h, minute: m, second: 0, of: now),
                  date > now else { continue }
            end = min(end, date)
        }
        return end.timeIntervalSince(now) >= 60 ? end : nil
    }

    /// Domains in SelfControl's section of /etc/hosts.
    public static func blockedHosts(inHostsFile text: String) -> Set<String> {
        var inside = false
        var hosts: Set<String> = []
        for line in text.split(separator: "\n") {
            if line.contains("BEGIN SELFCONTROL BLOCK") { inside = true; continue }
            if line.contains("END SELFCONTROL BLOCK") { inside = false; continue }
            guard inside, !line.hasPrefix("#") else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2 { hosts.insert(parts[1].lowercased()) }
        }
        return hosts
    }
}

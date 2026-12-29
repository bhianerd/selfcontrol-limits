import Foundation

/// The limits as they were at the start of a day. Nothing may be looser than these until the next day.
public struct DayStart: Codable, Equatable {
    public var day: String
    public var config: Config
    public init(day: String, config: Config) { self.day = day; self.config = config }
}

extension Config {
    /// These settings with anything looser than `start` put back. Stricter changes and additions are kept.
    public func held(to start: Config) -> Config {
        var held = self
        held.testMode = testMode && start.testMode
        held.maxBlockMinutes = max(maxBlockMinutes, start.maxBlockMinutes)
        // An added cut-off would end blocks sooner.
        held.endBlocksBefore = endBlocksBefore.filter(start.endBlocksBefore.contains)
        for old in start.sites {
            let matches = held.sites.indices.filter { held.sites[$0].site == old.site }
            if matches.isEmpty { held.sites.append(old) }
            for i in matches { held.sites[i].minutes = min(held.sites[i].minutes, old.minutes) }
        }
        for old in start.apps {
            let matches = held.apps.indices.filter { held.apps[$0].bundleID == old.bundleID }
            if matches.isEmpty { held.apps.append(old) }
            for i in matches { held.apps[i].minutes = min(held.apps[i].minutes, old.minutes) }
        }
        for old in start.groups {
            guard let i = held.groups.firstIndex(where: { $0.name == old.name }) else {
                held.groups.append(old)
                continue
            }
            held.groups[i].minutes = min(held.groups[i].minutes, old.minutes)
            held.groups[i].sites += old.sites.filter { !held.groups[i].sites.contains($0) }
            held.groups[i].apps += old.apps.filter { !held.groups[i].apps.contains($0) }
        }
        return held
    }

    /// What will loosen tomorrow, given the limits in force `today`.
    public func waitingChanges(today: Config, appName: (String) -> String = { $0 }) -> [String] {
        var changes: [String] = []
        func compare(_ name: String, _ now: Double, _ next: Double?) {
            if let next {
                if next != now { changes.append("\(name): \(Int(now)) min today, \(Int(next)) min from tomorrow") }
            } else { changes.append("\(name): \(Int(now)) min today, removed tomorrow") }
        }
        if testMode && !today.testMode { changes.append("Blocking stays on today, off from tomorrow") }
        for group in today.groups {
            let next = groups.first { $0.name == group.name }
            compare(group.name, group.minutes, next?.minutes)
            guard let next else { continue }
            let leaving = group.sites.filter { !next.sites.contains($0) }
                + group.apps.filter { !next.apps.contains($0) }.map(appName)
            for member in leaving { changes.append("\(member): leaves \(group.name) tomorrow") }
        }
        for limit in today.sites { compare(limit.site, limit.minutes, sites.first { $0.site == limit.site }?.minutes) }
        for limit in today.apps {
            compare(appName(limit.bundleID), limit.minutes, apps.first { $0.bundleID == limit.bundleID }?.minutes)
        }
        if maxBlockMinutes != today.maxBlockMinutes || endBlocksBefore != today.endBlocksBefore {
            changes.append("Shorter blocks start tomorrow")
        }
        return changes
    }
}

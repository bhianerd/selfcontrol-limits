import XCTest
@testable import LimitsCore

final class TrackerTests: XCTestCase {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        return c
    }()

    func date(_ day: Int, _ h: Int, _ m: Int, _ s: Int = 0) -> Date { // December 2026; the 17th is a Thursday
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }

    var config: Config = {
        var c = Config.starter
        c.sites = [.init(site: "youtube.com", minutes: 30)]
        return c
    }()

    func testLimitIsReachedOnlyAfterTheAllowance() {
        var t = Tracker(calendar: calendar)
        let s = Sample(bundleID: "com.google.Chrome", host: "www.youtube.com")
        for _ in 0..<179 { XCTAssertEqual(t.record(s, elapsed: 10, config: config, now: date(17, 20, 0)), []) }
        XCTAssertEqual(t.record(s, elapsed: 10, config: config, now: date(17, 20, 0)),
                       [OverLimit(.site("youtube.com"), key: "site:youtube.com", limit: 30)])
        XCTAssertEqual(t.sitesOverLimit(config: config), ["youtube.com"])
    }

    func testOnlyMatchingHostsCount() {
        var t = Tracker(calendar: calendar)
        for host in ["notyoutube.com", "youtube.com.evil.org", "github.com"] {
            _ = t.record(Sample(bundleID: "x", host: host), elapsed: 9999, config: config, now: date(17, 20, 0))
        }
        XCTAssertEqual(t.usage.seconds, [:])
        _ = t.record(Sample(bundleID: "x", host: "m.youtube.com"), elapsed: 60, config: config, now: date(17, 20, 0))
        XCTAssertEqual(t.minutes("site:youtube.com"), 1)
    }

    func testBlockedPagesDoNotCount() {
        var t = Tracker(calendar: calendar)
        let s = Sample(bundleID: "x", host: "www.youtube.com", blockedHosts: ["youtube.com"])
        XCTAssertEqual(t.record(s, elapsed: 9999, config: config, now: date(17, 12, 0)), [])
        XCTAssertEqual(t.usage.seconds, [:])
    }

    func testCountResetsAtEightInTheMorning() {
        var t = Tracker(calendar: calendar)
        let s = Sample(bundleID: "x", host: "youtube.com")
        XCTAssertFalse(t.record(s, elapsed: 1800, config: config, now: date(18, 7, 59, 50)).isEmpty)
        XCTAssertTrue(t.record(s, elapsed: 10, config: config, now: date(18, 8, 0, 0)).isEmpty)
        XCTAssertEqual(t.usage.seconds["site:youtube.com"], 10)
    }

    func testDayRunsFromEightToEight() {
        let t = Tracker(calendar: calendar)
        XCTAssertEqual(t.dayKey(date(18, 1, 30)), "2026-12-17")
        XCTAssertEqual(t.dayKey(date(18, 8, 0)), "2026-12-18")
        XCTAssertEqual(t.endOfDay(date(17, 23, 0)), date(18, 8, 0))
        XCTAssertEqual(t.endOfDay(date(18, 1, 30)), date(18, 8, 0))
        XCTAssertEqual(t.endOfDay(date(18, 8, 0)), date(19, 8, 0))
    }

    func testResetStaysAtEightWhenTheClocksChange() {
        let t = Tracker(calendar: calendar)
        for (month, day) in [(3, 14), (11, 7)] { // 2027
            func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date {
                calendar.date(from: DateComponents(year: 2027, month: month, day: d, hour: h, minute: m))!
            }
            XCTAssertEqual(t.endOfDay(at(day - 1, 22)), at(day, 8))
            XCTAssertEqual(t.dayKey(at(day, 7, 59)), t.dayKey(at(day - 1, 22)))
            XCTAssertNotEqual(t.dayKey(at(day, 8)), t.dayKey(at(day, 7, 59)))
        }
    }

    func testAppLimit() {
        config.apps = [.init(bundleID: "com.hnc.Discord", minutes: 1)]
        var t = Tracker(calendar: calendar)
        XCTAssertEqual(t.record(Sample(bundleID: "com.hnc.Discord"), elapsed: 60, config: config, now: date(17, 20, 0)),
                       [OverLimit(.app("com.hnc.Discord"), key: "app:com.hnc.Discord", limit: 1)])
    }

    func testGroupSharesOneAllowance() {
        config.groups = [.init(name: "Fun", minutes: 3, sites: ["reddit.com", "chess.com"], apps: ["com.hnc.Discord"])]
        var t = Tracker(calendar: calendar)
        let now = date(17, 20, 0)
        XCTAssertEqual(t.record(Sample(bundleID: "chrome", host: "www.reddit.com"), elapsed: 60, config: config, now: now), [])
        XCTAssertEqual(t.record(Sample(bundleID: "com.hnc.Discord"), elapsed: 60, config: config, now: now), [])
        XCTAssertEqual(t.sitesOverLimit(config: config), [])
        XCTAssertEqual(t.record(Sample(bundleID: "chrome", host: "chess.com"), elapsed: 60, config: config, now: now),
                       [OverLimit(.site("chess.com"), key: "group:Fun", limit: 3)])
        XCTAssertEqual(t.sitesOverLimit(config: config), ["reddit.com", "chess.com"])
        XCTAssertEqual(t.record(Sample(bundleID: "com.hnc.Discord"), elapsed: 1, config: config, now: now),
                       [OverLimit(.app("com.hnc.Discord"), key: "group:Fun", limit: 3)])
        // Blocked pages do not use up the group, and a member's own limit still counts separately.
        _ = t.record(Sample(bundleID: "chrome", host: "reddit.com", blockedHosts: ["reddit.com"]), elapsed: 60, config: config, now: now)
        XCTAssertEqual(t.usage.seconds, ["group:Fun": 181])
    }

    func testConfigWithoutGroupsStillLoads() throws {
        let old = #"{"testMode":true,"maxBlockMinutes":240,"sites":[],"apps":[],"endBlocksBefore":[]}"#
        XCTAssertEqual(try Config.parse(Data(old.utf8)).groups, [])
        config.groups = [.init(name: "A", minutes: 5), .init(name: "A", minutes: 5)]
        XCTAssertThrowsError(try Config.parse(config.encoded()))
    }

    func testConfigValidation() throws {
        let data = try JSONEncoder().encode(Config.starter)
        XCTAssertEqual(try Config.parse(data), Config.starter)
        XCTAssertTrue(Config.starter.testMode)
        var bad = Config.starter
        bad.sites[0].site = "https://youtube.com/"
        XCTAssertThrowsError(try Config.parse(JSONEncoder().encode(bad)))
        bad = Config.starter
        bad.sites[0].minutes = -1
        XCTAssertThrowsError(try Config.parse(JSONEncoder().encode(bad)))
        bad = Config.starter
        bad.sites[0].minutes = 1e20
        XCTAssertThrowsError(try Config.parse(JSONEncoder().encode(bad)))
        bad = Config.starter
        bad.sites.append(.init(site: "www.YouTube.com", minutes: 5))
        XCTAssertThrowsError(try Config.parse(JSONEncoder().encode(bad)))
        bad = Config.starter
        bad.apps = [.init(bundleID: "x", minutes: 5), .init(bundleID: "x", minutes: 9)]
        XCTAssertThrowsError(try Config.parse(JSONEncoder().encode(bad)))
    }

    func testDomainFromInput() {
        XCTAssertEqual(Config.domain(from: " https://www.Reddit.com/r/all?x=1 "), "reddit.com")
        XCTAssertEqual(Config.domain(from: "news.ycombinator.com"), "news.ycombinator.com")
        for bad in ["", "reddit", "not a site", "https://"] { XCTAssertNil(Config.domain(from: bad), bad) }
    }

    func testHostsFile() {
        let text = "127.0.0.1 localhost\n# BEGIN SELFCONTROL BLOCK\n0.0.0.0\tyoutube.com\n::\tyoutube.com\n# END SELFCONTROL BLOCK\n1.2.3.4 other.com"
        XCTAssertEqual(Tracker.blockedHosts(inHostsFile: text), ["youtube.com"])
    }

    func testLooserChangesWaitAndStricterOnesDoNot() {
        var start = config
        start.testMode = false
        start.sites = [.init(site: "a.com", minutes: 5), .init(site: "b.com", minutes: 5), .init(site: "c.com", minutes: 5)]
        start.apps = [.init(bundleID: "x", minutes: 5)]
        start.groups = [.init(name: "Social", minutes: 10, sites: ["a.com", "b.com"], apps: ["x"])]
        var wanted = start
        wanted.testMode = true
        wanted.sites = [.init(site: "a.com", minutes: 60), .init(site: "c.com", minutes: 2), .init(site: "new.com", minutes: 15)]
        wanted.apps = []
        wanted.groups = [.init(name: "Social", minutes: 90, sites: ["a.com", "d.com"])]

        let today = wanted.held(to: start)
        XCTAssertFalse(today.testMode)
        XCTAssertEqual(today.sites, [.init(site: "a.com", minutes: 5), .init(site: "c.com", minutes: 2),
                                     .init(site: "new.com", minutes: 15), .init(site: "b.com", minutes: 5)])
        XCTAssertEqual(today.apps, start.apps)
        XCTAssertEqual(today.groups, [.init(name: "Social", minutes: 10, sites: ["a.com", "d.com", "b.com"], apps: ["x"])])
        XCTAssertEqual(wanted.waitingChanges(today: today), [
            "Blocking stays on today, off from 8 AM",
            "Social: 10 min today, 90 min from 8 AM", "b.com: leaves Social at 8 AM", "x: leaves Social at 8 AM",
            "a.com: 5 min today, 60 min from 8 AM", "b.com: 5 min today, removed at 8 AM",
            "x: 5 min today, removed at 8 AM",
        ])
        // The next day starts from the saved settings.
        XCTAssertEqual(wanted.held(to: wanted), wanted)
        XCTAssertEqual(wanted.waitingChanges(today: wanted), [])
    }

    func testWarnsAtHalfThenFiveThenOne() {
        var c = config
        c.sites = [.init(site: "long.com", minutes: 30), .init(site: "short.com", minutes: 5), .init(site: "tiny.com", minutes: 1)]
        func warning(_ host: String, _ used: Double, blocked: Set<String> = []) -> [Double]? { // [mark, minutes left]
            let t = Tracker(usage: Usage(day: "2026-12-17", seconds: ["site:\(host)": used * 60]), calendar: calendar)
            return t.warning(for: Sample(bundleID: "x", host: host, blockedHosts: blocked), config: c).map { [$0.mark, $0.minutesLeft] }
        }
        XCTAssertNil(warning("long.com", 14.5))
        XCTAssertEqual(warning("long.com", 15), [15, 15])
        XCTAssertEqual(warning("long.com", 24), [15, 6])
        XCTAssertEqual(warning("long.com", 25), [5, 5])
        XCTAssertEqual(warning("long.com", 29.5), [1, 0.5])
        XCTAssertNil(warning("long.com", 30))
        // No warning at 5 minutes left when that is the whole limit.
        XCTAssertNil(warning("short.com", 0))
        XCTAssertEqual(warning("short.com", 2.5), [2.5, 2.5])
        XCTAssertEqual(warning("short.com", 4), [1, 1])
        XCTAssertNil(warning("tiny.com", 0.25))
        XCTAssertEqual(warning("tiny.com", 0.5), [0.5, 0.5])
        XCTAssertNil(warning("short.com", 4, blocked: ["short.com"]))
    }

    func testHardBlockOnlyGrowsUntilItEnds() {
        let now = date(17, 20, 0), midnight = date(18, 0, 0)
        var b = HardBlock().updated(with: .init(until: midnight, sites: ["Reddit.com", "bad site", "x.com\n1.2.3.4 evil"]), now: now)
        XCTAssertEqual(b, .init(until: midnight, sites: ["reddit.com"]))
        b = b.updated(with: .init(until: midnight, sites: ["chess.com"]), now: now)
        XCTAssertEqual(b.sites, ["reddit.com", "chess.com"])
        XCTAssertEqual(b.updated(with: nil, now: now), b)
        XCTAssertEqual(b.updated(with: .init(until: date(17, 21, 0)), now: now), b) // cannot be shortened
        XCTAssertEqual(b.updated(with: b, now: midnight), HardBlock())              // an old request is ignored
    }

    func testHardBlockRecoversFromAWrongClock() {
        let now = date(17, 20, 0), request = HardBlock(until: date(18, 0, 0), sites: ["b.com"])
        let b = HardBlock(until: date(17, 20, 0).addingTimeInterval(9_000_000), sites: ["a.com"]).updated(with: request, now: now)
        XCTAssertEqual(b.sites, ["a.com", "b.com"])
        XCTAssertEqual(b.until, now.addingTimeInterval(HardBlock.longest))
        XCTAssertEqual(HardBlock().updated(with: .init(until: .distantFuture, sites: ["a.com"]), now: now), HardBlock())
    }

    func testGoingBackADayKeepsUsage() {
        var t = Tracker(usage: Usage(day: "2026-12-18", seconds: ["site:youtube.com": 60]), calendar: calendar)
        t.rollOver(now: date(17, 23, 0))
        XCTAssertEqual(t.usage, Usage(day: "2026-12-17", seconds: ["site:youtube.com": 60]))
        t.rollOver(now: date(18, 8, 0))
        XCTAssertEqual(t.usage, Usage(day: "2026-12-18"))
    }

    func testHostsFileKeepsEverythingElse() {
        let original = "127.0.0.1\tlocalhost\n# BEGIN SELFCONTROL BLOCK\n0.0.0.0\tother.com\n# END SELFCONTROL BLOCK\n"
        let blocked = HostsFile.text(original, blocking: ["reddit.com"])
        XCTAssertTrue(blocked.hasPrefix(original))
        XCTAssertTrue(Tracker.blockedHosts(inHostsFile: blocked).isSuperset(of: ["other.com", "reddit.com", "www.reddit.com", "redd.it"]))
        XCTAssertEqual(HostsFile.text(blocked, blocking: ["reddit.com"]), blocked)
        XCTAssertEqual(HostsFile.sites(in: HostsFile.text(original, blocking: ["reddit.com", "a.fandom.com"])), ["reddit.com", "a.fandom.com"])
        XCTAssertEqual(HostsFile.text(blocked, blocking: []), original)
        // A section that lost its end marker does not swallow the lines after it.
        let damaged = "\(HostsFile.begin)\n0.0.0.0\treddit.com\n10.0.0.1 printer\n0.0.0.0\tmine.com\n"
        XCTAssertEqual(HostsFile.text(damaged, blocking: []), "10.0.0.1 printer\n0.0.0.0\tmine.com\n")
    }

    func testEmptyRequestDoesNotExtendABlock() {
        let b = HardBlock(until: date(18, 0, 0), sites: ["a.com"]), later = date(18, 17, 0)
        XCTAssertEqual(b.updated(with: .init(until: later), now: date(17, 23, 30)), b)
        XCTAssertEqual(b.updated(with: .init(until: later, sites: ["not valid"]), now: date(17, 23, 30)), b)
    }

    func testTrailingNewlineIsNotADomain() {
        XCTAssertFalse(Config.isDomain("a.com\n"))
        XCTAssertEqual(HardBlock().updated(with: .init(until: date(18, 0, 0), sites: ["a.com\n"]), now: date(17, 20, 0)), HardBlock())
    }

    func testCommentInsideTheSectionDoesNotLeaveSitesBlocked() {
        let blocked = HostsFile.text("127.0.0.1 localhost\n", blocking: ["a.com"])
        let edited = blocked.replacingOccurrences(of: "0.0.0.0\twww.a.com\n", with: "# note\n\n0.0.0.0\twww.a.com\n")
        XCTAssertEqual(HostsFile.text(edited, blocking: []), "127.0.0.1 localhost\n# note\n\n")
    }
}

import AppKit
import LimitsCore

@MainActor
final class Monitor: ObservableObject {
    static let shared = Monitor()

    @Published private(set) var lines: [String] = []
    @Published private(set) var status = "Starting"
    /// The settings as saved. Looser ones wait for the next day, see `today`.
    @Published private(set) var config: Config?
    /// The limits in force now.
    @Published private(set) var today: Config?
    /// Set while config.json is unreadable, so the window does not overwrite it.
    @Published private(set) var configProblem: String?
    @Published private(set) var usedSeconds: [String: Double] = [:]

    /// When the block this helper started ends. Kept across restarts, since a block outlives the helper.
    @Published private(set) var blockEnd = UserDefaults.standard.object(forKey: "blockEnd") as? Date

    static let interval: TimeInterval = 10
    static let retryDelay: TimeInterval = 300

    let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SelfControlLimits")
    var configURL: URL { folder.appendingPathComponent("config.json") }
    var logURL: URL { folder.appendingPathComponent("decisions.log") }
    private var usageURL: URL { folder.appendingPathComponent("usage.json") }
    private var dayStartURL: URL { folder.appendingPathComponent("day-start.json") }

    private var configData: Data?
    private var dayStart: DayStart?
    private var lastWaiting: [String] = []
    private var tracker = Tracker()
    private var lastCheck = Date()
    private var lastActed: [String: Date] = [:]
    private var lastProblem: [String: String] = [:]
    private var startingBlock = false
    private var warned: Set<String> = []
    /// The blocked site the user was last told about, so one visit gives one notice.
    private var explainedSite: String?
    private var timer: Timer?

    init() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: configURL.path) {
                try Config.starter.encoded().write(to: configURL)
            }
        } catch { log("Could not set up \(folder.path): \(error)") }
        if let data = try? Data(contentsOf: usageURL), let usage = try? JSONDecoder().decode(Usage.self, from: data) {
            tracker = Tracker(usage: usage)
        }
        if let data = try? Data(contentsOf: dayStartURL) { dayStart = try? JSONDecoder().decode(DayStart.self, from: data) }
        loadConfig()
        log("Helper started")
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        check()
    }

    /// Saves a change made in the window. config.json stays the only copy of the settings.
    func update(_ change: (inout Config) -> Void) {
        loadConfig() // pick up any edit made to the file since the last check
        guard var new = config, configProblem == nil else { return }
        change(&new)
        guard new != config else { return }
        do {
            let data = try new.encoded()
            _ = try Config.parse(data)
            try data.write(to: configURL, options: .atomic)
            problem("save", nil)
        } catch { problem("save", "Could not save limits: \(error)") }
        loadConfig()
        applyToday(Date())
        if let today { refresh(today) }
    }

    /// Works out today's limits: the saved settings, but never looser than they were when the day started.
    private func applyToday(_ now: Date) {
        let day = tracker.dayKey(now)
        if dayStart?.day != day, let config {
            let start = DayStart(day: day, config: config)
            dayStart = start
            do {
                try JSONEncoder().encode(start).write(to: dayStartURL, options: .atomic)
                problem("day", nil)
            } catch { problem("day", "Cannot save the day's starting limits: \(error)") }
        }
        guard let dayStart, dayStart.day == day else { return }
        let new = config?.held(to: dayStart.config) ?? dayStart.config
        if new != today { today = new }
        let waiting = config?.waitingChanges(today: new) ?? []
        if waiting != lastWaiting {
            lastWaiting = waiting
            if !waiting.isEmpty { log("Waiting until tomorrow: \(waiting.joined(separator: "; "))") }
        }
    }

    private func loadConfig() {
        guard let data = try? Data(contentsOf: configURL) else {
            return problem("config", "Cannot read config.json; keeping the last good limits")
        }
        guard data != configData else { return }
        configData = data
        do {
            let new = try Config.parse(data)
            config = new
            lastActed = lastActed.filter { $0.key == "block" } // keep the wait after a cancelled prompt
            problem("config", nil)
            log("Config loaded: test mode \(new.testMode ? "ON" : "OFF"), \(new.sites.count) site, \(new.apps.count) app and \(new.groups.count) group limits")
        } catch { problem("config", "config.json is invalid; keeping the last good limits. \(error)") }
    }

    private func check() {
        let now = Date()
        // Cap the gap so sleep or a stalled check never counts as use.
        let elapsed = min(max(now.timeIntervalSince(lastCheck), 0), Self.interval * 2)
        lastCheck = now
        loadConfig()
        tracker.rollOver(now: now)
        applyToday(now)
        guard let config = today else { status = "Config problem, see log"; return }
        defer { refresh(config) }
        guard !Probe.screenIsOff, let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return }

        var host: String?
        do {
            host = try Probe.activeHost(id)
            problem(id, nil)
        } catch { problem(id, "Cannot read the active tab in \(app.localizedName ?? id): \((error as? Probe.Failure)?.message ?? "\(error)")") }

        let sample = Sample(bundleID: id, host: host, blockedHosts: Probe.blockedHosts())
        let over = tracker.record(sample, elapsed: elapsed, config: config, now: now)
        save()
        if let end = blockEnd, end <= now { setBlockEnd(nil) }
        if over.isEmpty { warnIfClose(sample, config: config) }
        explainBlock(sample, config: config)
        // In live mode one action is enough, even when a member's own limit and its group's are both used up.
        for item in config.testMode ? over : Array(over.prefix(1)) { act(on: item, app: app, config: config, now: now) }
    }

    private func name(_ key: String) -> String {
        let name = String(key.drop { $0 != ":" }.dropFirst())
        return key.hasPrefix("app:") ? appName(name) : name
    }

    private func setBlockEnd(_ end: Date?) {
        blockEnd = end
        UserDefaults.standard.set(end, forKey: "blockEnd")
    }

    private func warnIfClose(_ sample: Sample, config: Config) {
        guard let (item, left) = tracker.warning(for: sample, config: config),
              warned.insert("\(tracker.usage.day) \(item.key) \(item.limit) \(left)").inserted else { return }
        log("Warned: \(item.key) has \(left) min left")
        Notice.show(.warning, left == 1 ? "About 1 minute left" : "\(left) minutes left",
                    "\(name(item.key)) is close to its \(Int(item.limit)) min limit for today.")
    }

    /// Says why a site does not load, when the reason is a used-up limit.
    private func explainBlock(_ sample: Sample, config: Config) {
        let item = tracker.limits(for: sample, config: config, includingBlocked: true).first {
            guard case .site(let site) = $0.target else { return false }
            return sample.blockedHosts.contains(site) && tracker.minutes($0.key) >= $0.limit
        }
        guard let item, case .site(let site) = item.target else { explainedSite = nil; return }
        guard explainedSite != site else { return }
        explainedSite = site
        Notice.show(.blocked, "\(site) is blocked", limitReached(item) + (blockEnd.map { " Block ends at \(Self.clock($0))." } ?? ""))
    }

    private func limitReached(_ item: OverLimit) -> String {
        "You've used today's \(Int(item.limit)) min for \(name(item.key))."
    }

    private func act(on item: OverLimit, app: NSRunningApplication, config: Config, now: Date) {
        let reason = "\(item.key): used \(String(format: "%.1f", tracker.minutes(item.key))) of \(Int(item.limit)) min"
        let appName = app.localizedName ?? app.bundleIdentifier ?? "app"
        if config.testMode {
            // Log each limit once a day, and each app it would quit.
            var logKey = item.key
            if case .app(let id) = item.target { logKey += " " + id }
            if let last = lastActed[logKey], tracker.dayKey(last) == tracker.dayKey(now) { return }
            lastActed[logKey] = now
            Notice.show(.warning, "Limit reached", limitReached(item) + " Test mode is on, so nothing is blocked.")
            switch item.target {
            case .site:
                let sites = tracker.sitesOverLimit(config: config).joined(separator: ", ")
                if let end = tracker.blockEnd(now: now, config: config) {
                    log("TEST: would block \(sites) until \(Self.clock(end)) (\(reason))")
                } else { log("TEST: over the limit, but under a minute is left before the next cut-off (\(reason))") }
            case .app:
                log("TEST: would quit \(appName) (\(reason))")
            }
            return
        }
        switch item.target {
        case .app:
            log("Asked \(appName) to quit: \(app.terminate() ? "sent" : "failed") (\(reason))")
            Notice.show(.blocked, "Closing \(appName)", limitReached(item))
        case .site(let site):
            startBlock(site: site, item: item, reason: reason, browser: app, config: config, now: now)
        }
    }

    private func startBlock(site: String, item: OverLimit, reason: String, browser: NSRunningApplication, config: Config, now: Date) {
        guard !startingBlock else { return }
        do {
            if try SelfControlCLI.isRunning() {
                // SelfControl cannot add sites to a running block from its command line, so clear the tab instead.
                if let id = browser.bundleIdentifier { try Probe.blankActiveTab(id) }
                log("Cleared the \(site) tab: another block is already running (\(reason))")
                Notice.show(.blocked, "\(site) was closed", limitReached(item))
                return
            }
        } catch { return log("Could not check or clear \(site): \(error)") }
        // After a cancelled or failed prompt, wait before asking again.
        if let last = lastActed["block"], now.timeIntervalSince(last) < Self.retryDelay { return }
        guard let end = tracker.blockEnd(now: now, config: config) else { return }
        lastActed["block"] = now
        startingBlock = true
        let sites = tracker.sitesOverLimit(config: config)
        let blocklist = folder.appendingPathComponent("current.selfcontrol")
        log("Starting a block of \(sites.joined(separator: ", ")) until \(Self.clock(end)) (\(reason))")
        let why = limitReached(item)
        Notice.show(.blocked, "Time's up on \(site)", why + " Enter your password to start the block.")
        Task.detached {
            var running = false
            let result: String
            do {
                let output = try SelfControlCLI.start(sites: sites, until: end, blocklist: blocklist)
                running = try SelfControlCLI.isRunning()
                result = running ? "Block is running" : "Block did NOT start: \(output)"
            } catch { result = "Block did NOT start: \(error)" }
            await MainActor.run { [running] in
                self.startingBlock = false
                if running {
                    self.setBlockEnd(end)
                    self.explainedSite = site
                    Notice.show(.blocked, "\(site) is blocked until \(Self.clock(end))", why)
                } else {
                    Notice.show(.warning, "The block didn't start", why + " You'll be asked again in 5 minutes.")
                }
                self.log(result)
            }
        }
    }

    private func refresh(_ config: Config) {
        let sites = config.sites.map { ($0.site, "site:\($0.site)", $0.minutes) }
        let apps = config.apps.map { ($0.bundleID, "app:\($0.bundleID)", $0.minutes) }
        let groups = config.groups.map { ($0.name, "group:\($0.name)", $0.minutes) }
        let used = (groups + sites + apps).filter { tracker.minutes($0.1) > 0 }
        let newLines = used.isEmpty
            ? ["No limited sites or apps used today"]
            : used.map { "\($0.0): \(Int(tracker.minutes($0.1))) of \(Int($0.2)) min" }
        if newLines != lines { lines = newLines }
        if tracker.usage.seconds != usedSeconds { usedSeconds = tracker.usage.seconds }
        let newStatus = !lastProblem.isEmpty ? "Problem, see log" 
            : config.testMode ? "Test mode: logging only"
            : blockEnd.map { "Limit reached: blocked until \(Self.clock($0))" } ?? "Blocking is on"
        if newStatus != status { status = newStatus }
    }

    private func save() {
        do {
            try JSONEncoder().encode(tracker.usage).write(to: usageURL, options: .atomic)
            problem("usage", nil)
        } catch { problem("usage", "Cannot save usage: \(error)") }
    }

    /// Logs a problem once, until it changes or clears.
    private func problem(_ key: String, _ message: String?) {
        if let message, lastProblem[key] != message { log(message) }
        if message == nil, let old = lastProblem[key] { log("Working again (was: \(old))") }
        lastProblem[key] = message
        if key == "config", configProblem != message { configProblem = message }
    }

    func log(_ message: String) {
        let line = Data("\(Self.stamp.string(from: Date())) \(message)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else { try? line.write(to: logURL) }
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
    private static let stamp = formatter("yyyy-MM-dd HH:mm:ss")
    private static func clock(_ date: Date) -> String { formatter("HH:mm").string(from: date) }
}

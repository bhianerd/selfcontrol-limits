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

    /// Sites blocked until 8 AM because their limit is used up.
    @Published private(set) var blockedSites: [String] = []

    static let interval: TimeInterval = 10

    let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SelfControlLimits")
    var configURL: URL { folder.appendingPathComponent("config.json") }
    var logURL: URL { folder.appendingPathComponent("decisions.log") }
    private var usageURL: URL { folder.appendingPathComponent("usage.json") }
    /// Read by the root blocker, which does the actual blocking.
    private var requestURL: URL { folder.appendingPathComponent("block-request.json") }
    private var dayStartURL: URL { folder.appendingPathComponent("day-start.json") }

    private var configData: Data?
    /// Whether `configData` parsed, so a read error that clears up on the same bytes can be cleared too.
    private var configDataValid = false
    private var dayStart: DayStart?
    /// The day's starting limits are captured but not yet on disk; the same snapshot is saved again until it is.
    private var dayStartUnsaved = false
    private var lastWaiting: [String] = []
    private var tracker = Tracker()
    private var lastCheck = Date()
    private var lastActed: [String: Date] = [:]
    private var lastProblem: [String: String] = [:]
    private var request = HardBlock()
    private var requestedAt = Date.distantPast
    private var warned: Set<String> = []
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
        if let data = try? Data(contentsOf: requestURL), let saved = try? JSONDecoder().decode(HardBlock.self, from: data) { request = saved }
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
    /// Returns false when the change could not be saved.
    @discardableResult
    func update(_ change: (inout Config) -> Void) -> Bool {
        loadConfig() // pick up any edit made to the file since the last check
        guard var new = config, configProblem == nil else { return false }
        change(&new)
        guard new != config else { return true }
        var saved = false
        do {
            let data = try new.encoded()
            _ = try Config.parse(data)
            try data.write(to: configURL, options: .atomic)
            problem("save", nil)
            saved = true
        } catch { problem("save", "Could not save limits: \(error)") }
        loadConfig()
        applyToday(Date())
        if let today { refresh(today) }
        return saved
    }

    /// Works out today's limits: the saved settings, but never looser than they were when the day started.
    private func applyToday(_ now: Date) {
        let day = tracker.dayKey(now)
        if dayStart?.day != day, let config {
            // Going back a day, by clock or time zone, does not free up the limits.
            let kept = dayStart.flatMap { $0.day > day ? $0.config : nil }
            dayStart = DayStart(day: day, config: kept ?? config)
            dayStartUnsaved = true
        }
        if dayStartUnsaved, let dayStart {
            do {
                try JSONEncoder().encode(dayStart).write(to: dayStartURL, options: .atomic)
                dayStartUnsaved = false
                problem("day", nil)
            } catch { problem("day", "Cannot save the day's starting limits: \(error)") }
        }
        guard let dayStart, dayStart.day == day else { return }
        let new = config?.held(to: dayStart.config) ?? dayStart.config
        if new != today { today = new }
        let waiting = config?.waitingChanges(today: new) ?? []
        if waiting != lastWaiting {
            lastWaiting = waiting
            if !waiting.isEmpty { log("Waiting until 8 AM: \(waiting.joined(separator: "; "))") }
        }
    }

    private func loadConfig() {
        guard let data = try? Data(contentsOf: configURL) else {
            return problem("config", "Cannot read config.json; keeping the last good limits")
        }
        guard data != configData else {
            if configDataValid { problem("config", nil) } // readable again, and still the last good limits
            return
        }
        configData = data
        configDataValid = false
        do {
            let new = try Config.parse(data)
            configDataValid = true
            config = new
            lastActed = [:]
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
        // Read from the file itself, so a block that outlasts today's request still shows.
        let hosts = Probe.hostsFile()
        let active = HostsFile.sites(in: hosts)
        if active != blockedSites { blockedSites = active }
        guard !Probe.screenIsOff, let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return }

        var host: String?
        do {
            host = try Probe.activeHost(id)
            problem(id, nil)
        } catch { problem(id, "Cannot read the active tab in \(app.localizedName ?? id): \((error as? Probe.Failure)?.message ?? "\(error)")") }

        let blocked = Tracker.blockedHosts(inHostsFile: hosts)
        let sample = Sample(bundleID: id, host: host, blockedHosts: blocked)
        _ = tracker.record(sample, elapsed: elapsed, config: config, now: now)
        save()
        // Includes sites that are already blocked, since a browser can keep an open page alive for a while.
        let over = tracker.limits(for: sample, config: config, includingBlocked: true).filter { tracker.minutes($0.key) >= $0.limit }
        let siteIsOver = over.contains { if case .site = $0.target { true } else { false } }
        if !config.testMode { requestBlock(config, front: siteIsOver ? host : nil, blocked: blocked, now: now) }
        if over.isEmpty { warnIfClose(sample, config: config) }
        // In live mode one action is enough, even when a member's own limit and its group's are both used up.
        for item in config.testMode ? over : Array(over.prefix(1)) { act(on: item, app: app, config: config, now: now) }
    }

    /// Asks the root blocker to block every site over its limit. It only ever adds sites, and clears them at 8 AM.
    private func requestBlock(_ config: Config, front: String?, blocked: Set<String>, now: Date) {
        let reset = tracker.endOfDay(now)
        var new = request.until == reset ? request : HardBlock(until: reset)
        for site in tracker.sitesOverLimit(config: config) where !new.sites.contains(site) { new.sites.append(site) }
        // The exact address in front covers subdomains the blocker does not know, like community.fandom.com.
        if let front, !new.sites.contains(where: { HostsFile.names(for: $0).contains(front) }) { new.sites.append(front) }
        if new != request {
            do {
                try JSONEncoder().encode(new).write(to: requestURL, options: .atomic)
                if !new.sites.isEmpty { log("Blocking until 8 AM: \(new.sites.joined(separator: ", "))") }
                request = new
                requestedAt = now
                problem("request", nil)
            } catch { problem("request", "Cannot ask for a block: \(error)") }
        }
        if new.sites.allSatisfy(blocked.contains) {
            problem("blocker", nil)
        } else if now.timeIntervalSince(requestedAt) > 15 {
            problem("blocker", "The system blocker is not running, so sites are only closed. Run scripts/install.sh")
        }
    }

    private func name(_ key: String) -> String {
        let name = String(key.drop { $0 != ":" }.dropFirst())
        return key.hasPrefix("app:") ? appName(name) : name
    }

    private func warnIfClose(_ sample: Sample, config: Config) {
        guard let (item, mark, left) = tracker.warning(for: sample, config: config),
              warned.insert("\(tracker.usage.day) \(item.key) \(item.limit) \(mark)").inserted else { return }
        log("Warned: \(item.key) has \(String(format: "%.1f", left)) min left")
        let shown = max(1, Int(left.rounded()))
        Notice.show(.warning, left < 0.75 ? "Less than a minute left" : shown == 1 ? "About 1 minute left" : "About \(shown) minutes left",
                    "That's what remains of today's \(Int(item.limit)) min for \(name(item.key)).")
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
                log("TEST: would block \(tracker.sitesOverLimit(config: config).joined(separator: ", ")) (\(reason))")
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
            var closed = false
            do {
                try Probe.blankActiveTab(app.bundleIdentifier ?? "")
                closed = true
                log("Closed \(site) (\(reason))")
            } catch { log("Could not close \(site): \(error)") }
            Notice.show(.blocked, lastProblem["blocker"] == nil ? "\(site) is blocked until 8 AM"
                        : closed ? "\(site) was closed" : "Limit reached", limitReached(item))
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
            : blockedSites.isEmpty ? "Blocking is on" : "Limit reached: \(blockedSites.count) blocked until 8 AM"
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
}

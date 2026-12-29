import AppKit
import LimitsCore

@MainActor
final class Monitor: ObservableObject {
    static let shared = Monitor()

    @Published private(set) var lines: [String] = []
    @Published private(set) var status = "Starting"
    @Published private(set) var config: Config?
    /// Set while config.json is unreadable, so the window does not overwrite it.
    @Published private(set) var configProblem: String?
    @Published private(set) var usedSeconds: [String: Double] = [:]

    static let interval: TimeInterval = 10
    static let retryDelay: TimeInterval = 300

    let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/SelfControlLimits")
    var configURL: URL { folder.appendingPathComponent("config.json") }
    var logURL: URL { folder.appendingPathComponent("decisions.log") }
    private var usageURL: URL { folder.appendingPathComponent("usage.json") }

    private var configData: Data?
    private var tracker = Tracker()
    private var lastCheck = Date()
    private var lastActed: [String: Date] = [:]
    private var lastProblem: [String: String] = [:]
    private var startingBlock = false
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
        if let config { refresh(config) }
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
        guard let config else { status = "Config problem, see log"; return }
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
        // In live mode one action is enough, even when a member's own limit and its group's are both used up.
        for item in config.testMode ? over : Array(over.prefix(1)) { act(on: item, app: app, config: config, now: now) }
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
        case .site(let site):
            startBlock(site: site, reason: reason, browser: app, config: config, now: now)
        }
    }

    private func startBlock(site: String, reason: String, browser: NSRunningApplication, config: Config, now: Date) {
        guard !startingBlock else { return }
        do {
            if try SelfControlCLI.isRunning() {
                // SelfControl cannot add sites to a running block from its command line, so clear the tab instead.
                if let id = browser.bundleIdentifier { try Probe.blankActiveTab(id) }
                log("Cleared the \(site) tab: another block is already running (\(reason))")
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
        Task.detached {
            let result: String
            do {
                let output = try SelfControlCLI.start(sites: sites, until: end, blocklist: blocklist)
                result = try SelfControlCLI.isRunning() ? "Block is running" : "Block did NOT start: \(output)"
            } catch { result = "Block did NOT start: \(error)" }
            await MainActor.run {
                self.startingBlock = false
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
        let newStatus = !lastProblem.isEmpty ? "Problem, see log" : config.testMode ? "Test mode: logging only" : "Blocking is on"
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

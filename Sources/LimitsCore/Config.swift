import Foundation

public struct Config: Codable, Equatable {
    public struct SiteLimit: Codable, Equatable {
        public var site: String
        public var minutes: Double
        public init(site: String, minutes: Double) { self.site = site; self.minutes = minutes }
    }
    public struct AppLimit: Codable, Equatable {
        public var bundleID: String
        public var minutes: Double
        public init(bundleID: String, minutes: Double) { self.bundleID = bundleID; self.minutes = minutes }
    }
    /// Sites and apps that share one daily allowance.
    public struct Group: Codable, Equatable {
        public var name: String
        public var minutes: Double
        public var sites: [String]
        public var apps: [String] // bundle IDs
        public init(name: String, minutes: Double, sites: [String] = [], apps: [String] = []) {
            self.name = name
            self.minutes = minutes
            self.sites = sites
            self.apps = apps
        }
    }
    public var testMode: Bool
    public var sites: [SiteLimit]
    public var apps: [AppLimit]
    public var groups: [Group]

    public static let defaultMinutes: Double = 5

    public static let starter = Config(
        testMode: true,
        sites: [SiteLimit(site: "youtube.com", minutes: defaultMinutes)],
        apps: []
    )

    public init(testMode: Bool, sites: [SiteLimit], apps: [AppLimit], groups: [Group] = []) {
        self.testMode = testMode
        self.sites = sites
        self.apps = apps
        self.groups = groups
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        testMode = try c.decode(Bool.self, forKey: .testMode)
        sites = try c.decode([SiteLimit].self, forKey: .sites)
        apps = try c.decode([AppLimit].self, forKey: .apps)
        groups = try c.decodeIfPresent([Group].self, forKey: .groups) ?? [] // files from before groups existed
    }

    public struct Invalid: Error, CustomStringConvertible {
        public let description: String
    }

    /// Turns what someone types or pastes ("https://www.reddit.com/r/all") into a plain domain, or nil.
    public static func domain(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let host = URL(string: text.contains("://") ? text : "https://" + text)?.host() else { return nil }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return isDomain(site) ? site : nil
    }

    static func isDomain(_ site: String) -> Bool {
        site.range(of: #"^([a-z0-9-]+\.)+[a-z0-9-]+\z"#, options: .regularExpression) != nil
    }

    /// Only plain domains: a URL or path would never match, silently disabling the limit.
    private static func plainDomain(_ text: String) throws -> String {
        let site = text.lowercased()
        guard isDomain(site) else { throw Invalid(description: "\"\(site)\" is not a plain domain like youtube.com") }
        return site.hasPrefix("www.") ? String(site.dropFirst(4)) : site
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func parse(_ data: Data) throws -> Config {
        var config = try JSONDecoder().decode(Config.self, from: data)
        for i in config.sites.indices {
            config.sites[i].site = try plainDomain(config.sites[i].site)
        }
        for i in config.groups.indices {
            config.groups[i].sites = try config.groups[i].sites.map(plainDomain)
        }
        guard !config.groups.contains(where: { $0.name.isEmpty }),
              Set(config.groups.map(\.name)).count == config.groups.count else {
            throw Invalid(description: "each group needs its own name")
        }
        guard config.sites.allSatisfy({ $0.minutes >= 0 }), config.apps.allSatisfy({ $0.minutes >= 0 }),
              config.groups.allSatisfy({ $0.minutes >= 0 }) else {
            throw Invalid(description: "minutes must not be negative")
        }
        return config
    }
}

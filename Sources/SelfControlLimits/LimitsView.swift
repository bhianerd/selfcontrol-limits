import LimitsCore
import SwiftUI
import UniformTypeIdentifiers

struct LimitsView: View {
    @ObservedObject var monitor: Monitor
    @State private var newSite = ""
    @State private var newMinutes = Config.defaultMinutes
    @State private var siteError: String?
    @State private var newGroup = ""
    @State private var search = ""
    @State private var confirmBlocking = false

    var body: some View {
        if let problem = monitor.configProblem {
            ContentUnavailableView {
                Label("The limits file has a mistake", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem).lineLimit(6)
            } actions: {
                Button("Open the file") { openInTextEdit(monitor.configURL) }
            }
            .frame(minWidth: 440, minHeight: 420)
        } else if let config = monitor.config, let today = monitor.today {
            form(config, today: today)
        } else {
            ProgressView().frame(minWidth: 440, minHeight: 420)
        }
    }

    private func form(_ config: Config, today: Config) -> some View {
        let waiting = config.waitingChanges(today: today, appName: appName)
        return Form {
            if !waiting.isEmpty {
                Section {
                    ForEach(waiting, id: \.self) { Text($0) }
                } header: {
                    Text("Waiting until tomorrow")
                } footer: {
                    Text("Limits can't be looser than they were at the start of today. These changes begin at midnight.")
                }
            }

            Section {
                Toggle(isOn: Binding(
                    get: { !config.testMode },
                    set: { on in
                        if on { confirmBlocking = true } else { monitor.update { $0.testMode = true } }
                    }
                )) {
                    Text("Block when time runs out")
                    Text(!today.testMode && config.testMode ? "Turns off at midnight. Blocking stays on today."
                         : config.testMode ? "Off: the helper only logs what it would block." : "On: sites are blocked and apps are quit.")
                }
            }

            Section {
                ForEach(config.groups, id: \.name) { group in
                    GroupRow(monitor: monitor, group: group,
                             todayMinutes: today.groups.first { $0.name == group.name }?.minutes ?? group.minutes,
                             limitedSites: config.sites.map(\.site).sorted())
                }
                HStack {
                    TextField("New group", text: $newGroup, prompt: Text("New group, like Social"))
                        .labelsHidden()
                        .onSubmit(addGroup)
                    Button("Create", action: addGroup).disabled(!canAddGroup)
                }
            } header: {
                Text("Groups")
            } footer: {
                Text("Everything in a group shares one daily limit. Separate limits below still apply, so whichever runs out first counts.")
            }

            Section("Add a site") {
                HStack {
                    TextField("Site", text: $newSite, prompt: Text("reddit.com"))
                        .labelsHidden()
                        .onSubmit(addSite)
                    MinutesField(name: "new site", minutes: newMinutes) { newMinutes = $0 }
                    Button("Add", action: addSite).disabled(newSite.isEmpty)
                }
                if let siteError { Text(siteError).foregroundStyle(.red) }
            }

            Section("Sites") {
                if config.sites.count > 8 || !search.isEmpty { // keep a filter that is in use visible
                    TextField("Search", text: $search, prompt: Text("Search sites")).labelsHidden()
                }
                let shown = config.sites.map(\.site).sorted().filter { search.isEmpty || $0.contains(search.lowercased()) }
                if shown.isEmpty { Text(search.isEmpty ? "No site limits" : "No matching sites").foregroundStyle(.secondary) }
                ForEach(shown, id: \.self) { site in
                    if let limit = config.sites.first(where: { $0.site == site }) {
                        row(site, key: "site:\(site)", minutes: limit.minutes,
                            today: today.sites.first { $0.site == site }?.minutes) { minutes in
                            monitor.update { c in
                                for i in c.sites.indices where c.sites[i].site == site { c.sites[i].minutes = minutes }
                            }
                        } remove: {
                            monitor.update { $0.sites.removeAll { $0.site == site } }
                        }
                    }
                }
            }

            Section("Apps") {
                ForEach(config.apps, id: \.bundleID) { limit in
                    row(appName(limit.bundleID), key: "app:\(limit.bundleID)", minutes: limit.minutes,
                        today: today.apps.first { $0.bundleID == limit.bundleID }?.minutes) { minutes in
                        monitor.update { c in
                            for i in c.apps.indices where c.apps[i].bundleID == limit.bundleID { c.apps[i].minutes = minutes }
                        }
                    } remove: {
                        monitor.update { $0.apps.removeAll { $0.bundleID == limit.bundleID } }
                    }
                }
                Button("Add an app…", action: addApp)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 440, minHeight: 420)
        .alert("Start blocking for real?", isPresented: $confirmBlocking) {
            Button("Start blocking") { monitor.update { $0.testMode = false } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Once a site's time is used up, it is blocked in every browser until midnight. That can't be undone early.")
        }
    }

    private func row(_ name: String, key: String, minutes: Double, today: Double?, set: @escaping (Double) -> Void, remove: @escaping () -> Void) -> some View {
        let used = (monitor.usedSeconds[key] ?? 0) / 60
        let reached = used >= (today ?? minutes)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                if used > 0 {
                    Text(reached ? "Limit reached: \(Int(used)) min used" : "\(Int(used)) min used today")
                        .font(.caption)
                        .foregroundStyle(reached ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
            }
            Spacer()
            MinutesField(name: name, minutes: minutes, set: set)
            removeButton(name, action: remove)
        }
    }

    private func addSite() {
        guard let site = Config.domain(from: newSite) else {
            siteError = "Enter a site like reddit.com"
            return
        }
        if monitor.config?.sites.contains(where: { $0.site == site }) == true {
            siteError = "\(site) already has a limit"
            return
        }
        let saved = monitor.update { $0.sites.append(.init(site: site, minutes: newMinutes)) }
        guard saved else { return } // keep what was typed; the log says why
        newSite = ""
        siteError = nil
    }

    private var trimmedGroup: String { newGroup.trimmingCharacters(in: .whitespaces) }
    private var canAddGroup: Bool {
        !trimmedGroup.isEmpty && monitor.config?.groups.contains { $0.name == trimmedGroup } == false
    }

    private func addGroup() {
        guard canAddGroup else { return }
        let name = trimmedGroup
        let saved = monitor.update { $0.groups.append(.init(name: name, minutes: Config.defaultMinutes)) }
        if saved { newGroup = "" }
    }

    private func addApp() {
        guard let id = pickApp() else { return }
        monitor.update { c in
            if !c.apps.contains(where: { $0.bundleID == id }) { c.apps.append(.init(bundleID: id, minutes: Config.defaultMinutes)) }
        }
    }

}

/// One group: its shared limit, and its members when expanded.
struct GroupRow: View {
    @ObservedObject var monitor: Monitor
    let group: Config.Group
    let todayMinutes: Double
    let limitedSites: [String]
    @State private var expanded = true
    @State private var newSite = ""

    var body: some View {
        let used = (monitor.usedSeconds["group:\(group.name)"] ?? 0) / 60
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(group.sites, id: \.self) { site in
                member(site) { $0.sites.removeAll { $0 == site } }
            }
            ForEach(group.apps, id: \.self) { id in
                member(appName(id)) { $0.apps.removeAll { $0 == id } }
            }
            HStack {
                TextField("Add a site to \(group.name)", text: $newSite, prompt: Text("Add a site"))
                    .labelsHidden()
                    .onSubmit(addSite)
                Menu("Add…") {
                    Button("An app…") {
                        if let id = pickApp() { change { if !$0.apps.contains(id) { $0.apps.append(id) } } }
                    }
                    let rest = limitedSites.filter { !group.sites.contains($0) }
                    if !rest.isEmpty {
                        Button("All my limited sites") { change { $0.sites += rest } }
                        Divider()
                        ForEach(rest, id: \.self) { site in Button(site) { change { $0.sites.append(site) } } }
                    }
                }
                .fixedSize()
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.name)
                    Text(used >= todayMinutes && used > 0 ? "Limit reached: \(Int(used)) min used"
                         : "\(Int(used)) min used today, \(group.sites.count + group.apps.count) in group")
                        .font(.caption)
                        .foregroundStyle(used >= todayMinutes && used > 0 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
                Spacer()
                MinutesField(name: group.name, minutes: group.minutes) { minutes in change { $0.minutes = minutes } }
                removeButton(group.name) { monitor.update { $0.groups.removeAll { $0.name == group.name } } }
            }
        }
    }

    private func member(_ name: String, remove: @escaping (inout Config.Group) -> Void) -> some View {
        HStack {
            Text(name)
            Spacer()
            removeButton("\(name) from \(group.name)") { change(remove) }
        }
    }

    @discardableResult
    private func change(_ edit: (inout Config.Group) -> Void) -> Bool {
        monitor.update { config in
            for i in config.groups.indices where config.groups[i].name == group.name { edit(&config.groups[i]) }
        }
    }

    private func addSite() {
        guard let site = Config.domain(from: newSite) else { return NSSound.beep() }
        let saved = change { if !$0.sites.contains(site) { $0.sites.append(site) } }
        if saved { newSite = "" }
    }
}

@MainActor
func removeButton(_ name: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: "minus.circle") }
        .buttonStyle(.borderless)
        .accessibilityLabel("Remove \(name)")
        .help("Remove \(name)")
}

/// Asks for an app and returns its bundle ID.
@MainActor
func pickApp() -> String? {
    let panel = NSOpenPanel()
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.allowedContentTypes = [.application]
    panel.prompt = "Add"
    guard panel.runModal() == .OK, let url = panel.url else { return nil }
    return Bundle(url: url)?.bundleIdentifier
}

@MainActor
func appName(_ bundleID: String) -> String {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
    return url.deletingPathExtension().lastPathComponent
}

/// Minutes per day: type a number or use the arrows.
struct MinutesField: View {
    let name: String
    let minutes: Double
    let set: (Double) -> Void

    var body: some View {
        let value = Binding(get: { minutes }, set: { set(min(max($0.rounded(), 0), 1440)) })
        HStack(spacing: 4) {
            TextField("Minutes for \(name)", value: value, format: .number.precision(.fractionLength(0)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 48)
            Stepper("Minutes for \(name)", value: value, in: 0...1440, step: 5).labelsHidden()
            Text("min").foregroundStyle(.secondary)
        }
    }
}

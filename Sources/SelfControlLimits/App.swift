import SwiftUI

@main
struct SelfControlLimitsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var monitor = Monitor.shared

    var body: some Scene {
        // A lock replaces the hourglass while a used-up limit is blocking sites.
        MenuBarExtra("SelfControl Limits", systemImage: monitor.blockEnd == nil ? "hourglass" : "lock.fill") {
            Text(monitor.status)
            Divider()
            ForEach(monitor.lines, id: \.self) { Text($0) }
            Divider()
            Button("Limits…") { LimitsWindow.show() }
            Button("Open log") { openInTextEdit(monitor.logURL) }
            Divider()
            Button("Quit") { NSApp.terminate(nil) }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Opening the app while it is already running shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated { LimitsWindow.show() }
        return false
    }
}

@MainActor
enum LimitsWindow {
    private static var window: NSWindow?
    private static var closeObserver: NSObjectProtocol?

    static func show() {
        if window == nil {
            let new = NSWindow(contentViewController: NSHostingController(rootView: LimitsView(monitor: .shared)))
            new.title = "SelfControl Limits"
            new.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            new.setContentSize(NSSize(width: 520, height: 640))
            new.isReleasedWhenClosed = false
            new.center()
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: new, queue: .main) { _ in
                MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.accessory) }
            }
            window = new
        }
        NSApp.setActivationPolicy(.regular) // in the Dock while the window is open
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
func openInTextEdit(_ url: URL) {
    let editor = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
    NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
}

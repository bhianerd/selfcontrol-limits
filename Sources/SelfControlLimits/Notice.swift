import AppKit
import SwiftUI

/// A small message in the top right corner. It needs no notification permission, shows over full-screen
/// apps, and never takes the keyboard.
@MainActor
enum Notice {
    enum Kind { case warning, blocked }
    private static var panel: NSPanel?
    private static var closing: Task<Void, Never>?

    static func show(_ kind: Kind, _ title: String, _ detail: String) {
        close()
        let view = NSHostingView(rootView: NoticeView(kind: kind, title: title, detail: detail, close: close))
        let size = view.fittingSize
        let new = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        new.contentView = view
        new.isOpaque = false
        new.backgroundColor = .clear
        new.hasShadow = true
        new.level = .statusBar
        new.hidesOnDeactivate = false
        new.isReleasedWhenClosed = false
        new.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let area = NSScreen.main?.visibleFrame {
            new.setFrameOrigin(NSPoint(x: area.maxX - size.width - 16, y: area.maxY - size.height - 16))
        }
        new.orderFrontRegardless()
        panel = new
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: "\(title). \(detail)", .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
        closing = Task {
            try? await Task.sleep(for: .seconds(kind == .warning ? 10 : 15))
            if !Task.isCancelled { close() }
        }
    }

    static func close() {
        closing?.cancel()
        panel?.close()
        panel = nil
    }
}

struct NoticeView: View {
    let kind: Notice.Kind
    let title: String
    let detail: String
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: kind == .warning ? "hourglass.bottomhalf.filled" : "lock.fill")
                .font(.title2)
                .foregroundStyle(kind == .warning ? .orange : .red)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: close) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close")
        }
        .padding(14)
        .frame(width: 340)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
    }
}

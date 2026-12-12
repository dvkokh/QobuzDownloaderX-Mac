import AppKit
import UserNotifications

@MainActor
enum SystemIntegration {
    static var hasAppBundle: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func requestNotificationPermission() {
        guard hasAppBundle else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func notify(title: String, body: String) {
        guard hasAppBundle else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard [.authorized, .provisional].contains(settings.authorizationStatus) else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    static func updateDock(remaining: Int, progress: Double?) {
        let tile = NSApplication.shared.dockTile
        tile.badgeLabel = remaining > 0 ? "\(remaining)" : nil
        let identifier = NSUserInterfaceItemIdentifier("dockProgress")
        if let progress {
            if tile.contentView == nil {
                let view = NSView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
                let bar = NSProgressIndicator(frame: NSRect(x: 14, y: 10, width: 100, height: 12))
                bar.style = .bar
                bar.isIndeterminate = false
                bar.minValue = 0
                bar.maxValue = 100
                bar.identifier = identifier
                view.addSubview(bar)
                tile.contentView = view
            }
            if let bar = tile.contentView?.subviews.first(where: { $0.identifier == identifier }) as? NSProgressIndicator {
                bar.doubleValue = min(100, max(0, progress * 100))
            }
        } else if tile.contentView != nil {
            tile.contentView = nil
        }
        tile.display()
    }
}

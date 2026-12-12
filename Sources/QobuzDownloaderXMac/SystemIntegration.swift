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

        if let progress {
            let view: DockProgressView
            if let existing = tile.contentView as? DockProgressView {
                view = existing
            } else {
                view = DockProgressView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
                tile.contentView = view
            }
            view.progress = progress
        } else if tile.contentView is DockProgressView {
            // Restore the normal Dock icon as soon as no download is running.
            tile.contentView = nil
        }
        tile.display()
    }
}

/// A custom Dock tile view must draw the application icon itself: assigning any
/// `contentView` replaces the icon, so a bare progress indicator makes the icon
/// disappear while a download is active.
@MainActor
final class DockProgressView: NSView {
    var progress: Double = 0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let icon = NSApplication.shared.applicationIconImage
            ?? NSImage(named: NSImage.applicationIconName)
        icon?.draw(in: bounds)

        let barHeight = bounds.height * 0.07
        let inset = bounds.width * 0.13
        let track = NSRect(x: inset, y: bounds.height * 0.13,
                           width: bounds.width - inset * 2, height: barHeight)
        let radius = barHeight / 2

        // A light track keeps the bar readable on the black app icon, while the
        // outline keeps it visible if the artwork is ever changed to a light one.
        let trackPath = NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius)
        NSColor.white.withAlphaComponent(0.30).setFill()
        trackPath.fill()
        NSColor.black.withAlphaComponent(0.25).setStroke()
        trackPath.lineWidth = 1
        trackPath.stroke()

        let fraction = min(1, max(0, progress))
        guard fraction > 0 else { return }

        var fill = track
        fill.size.width = max(barHeight, track.width * fraction)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius).fill()
    }
}

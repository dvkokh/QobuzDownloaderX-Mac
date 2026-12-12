import AppKit
import Testing
@testable import QobuzDownloaderXMac

@MainActor
struct DockProgressTests {
    @Test
    func dockProgressViewDrawsTheAppIconAndTheBar() throws {
        let previousIcon = NSApplication.shared.applicationIconImage
        defer { NSApplication.shared.applicationIconImage = previousIcon }

        let icon = NSImage(size: NSSize(width: 128, height: 128))
        icon.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 128, height: 128).fill()
        icon.unlockFocus()
        NSApplication.shared.applicationIconImage = icon

        let view = DockProgressView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
        view.progress = 0.5
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)

        // The icon occupies the whole tile. Without drawing it, a custom Dock
        // content view would be transparent and the Dock icon would disappear.
        let center = try rgb(bitmap, x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)
        #expect(center.alphaComponent > 0.9)

        // The bar is drawn near the bottom edge. Bitmap row order is not
        // guaranteed, so probe both edges and require one row to differ from
        // the plain icon.
        let nearBottom = try rgb(bitmap, x: bitmap.pixelsWide * 3 / 4, y: bitmap.pixelsHigh * 165 / 1000)
        let nearTop = try rgb(bitmap, x: bitmap.pixelsWide * 3 / 4, y: bitmap.pixelsHigh * 835 / 1000)
        let difference = max(colorDistance(nearBottom, center), colorDistance(nearTop, center))
        #expect(difference > 0.1)
    }

    private func rgb(_ bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> NSColor {
        let color = try #require(bitmap.colorAt(x: x, y: y))
        return try #require(color.usingColorSpace(.deviceRGB))
    }

    private func colorDistance(_ lhs: NSColor, _ rhs: NSColor) -> CGFloat {
        abs(lhs.redComponent - rhs.redComponent)
            + abs(lhs.greenComponent - rhs.greenComponent)
            + abs(lhs.blueComponent - rhs.blueComponent)
    }
}

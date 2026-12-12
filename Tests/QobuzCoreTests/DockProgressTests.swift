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
        // guaranteed, so probe both edges and require at least one dark row.
        let nearBottom = try rgb(bitmap, x: bitmap.pixelsWide * 3 / 4, y: bitmap.pixelsHigh / 10)
        let nearTop = try rgb(bitmap, x: bitmap.pixelsWide * 3 / 4, y: bitmap.pixelsHigh * 9 / 10)
        let barBrightness = min(maxComponent(nearBottom), maxComponent(nearTop))
        #expect(barBrightness < maxComponent(center) * 0.8)
    }

    private func rgb(_ bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> NSColor {
        let color = try #require(bitmap.colorAt(x: x, y: y))
        return try #require(color.usingColorSpace(.deviceRGB))
    }

    private func maxComponent(_ color: NSColor) -> CGFloat {
        max(color.redComponent, max(color.greenComponent, color.blueComponent))
    }
}

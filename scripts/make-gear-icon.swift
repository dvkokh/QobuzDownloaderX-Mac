import AppKit

// Builds two settings-style icons in the QBDLX visual language:
// AppIconGear (large white gear) and AppIconGearBadge (white badge with a
// black gear, matching the download badge of the main app icon).
//
// Usage: swift scripts/make-gear-icon.swift

let projectDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let resources = projectDir.appendingPathComponent("Resources", isDirectory: true)

func gearImage(white: Bool, size: CGFloat) -> NSImage? {
    guard let base = NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: nil),
          let symbol = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .regular)) else {
        return nil
    }
    guard white else { return symbol }
    return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        symbol.draw(in: rect)
        NSColor.white.set()
        rect.fill(using: .sourceIn)
        return true
    }
}

func render(variant: String, size: Int, to url: URL) throws {
    let side = CGFloat(size)
    let scale = side / 1024
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw NSError(domain: "icon", code: 1)
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

    let square = NSRect(x: 100 * scale, y: 100 * scale, width: 824 * scale, height: 824 * scale)
    let path = NSBezierPath(roundedRect: square, xRadius: 180 * scale, yRadius: 180 * scale)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.30)
    shadow.shadowBlurRadius = 32 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -12 * scale)
    shadow.set()
    NSColor.black.setFill()
    path.fill()
    context.setShadow(offset: .zero, blur: 0, color: nil)

    let center = CGPoint(x: side / 2, y: side / 2)
    if variant == "badge" {
        let radius = 255 * scale
        let badgeShadow = NSShadow()
        badgeShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        badgeShadow.shadowBlurRadius = 18 * scale
        badgeShadow.shadowOffset = NSSize(width: 0, height: -6 * scale)
        badgeShadow.set()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).fill()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        if let gear = gearImage(white: false, size: 330 * scale) {
            gear.draw(in: NSRect(x: center.x - 190 * scale, y: center.y - 190 * scale, width: 380 * scale, height: 380 * scale))
        }
    } else if let gear = gearImage(white: true, size: 560 * scale) {
        gear.draw(in: NSRect(x: center.x - 280 * scale, y: center.y - 280 * scale, width: 560 * scale, height: 560 * scale))
    }
    NSGraphicsContext.restoreGraphicsState()

    guard let image = context.makeImage() else { throw NSError(domain: "icon", code: 2) }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { throw NSError(domain: "icon", code: 3) }
    try data.write(to: url)
}

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

for (variant, name) in [("plain", "AppIconGear"), ("badge", "AppIconGearBadge")] {
    let iconset = resources.appendingPathComponent("\(name).iconset", isDirectory: true)
    try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    for (file, size) in sizes {
        try render(variant: variant, size: size, to: iconset.appendingPathComponent(file))
    }
    try render(variant: variant, size: 1024, to: resources.appendingPathComponent("\(name).png"))

    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("\(name).icns").path]
    try iconutil.run()
    iconutil.waitUntilExit()
    print("Wrote \(name).icns")
}

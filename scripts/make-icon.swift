import AppKit

// Builds the QBDLX app icon from the installed Qobuz app icon:
// the original artwork plus a white circle with a black download arrow below the wordmark.
// Usage: swift scripts/make-icon.swift [/Applications/Qobuz.app/Contents/Resources/icon.icns]

let arguments = CommandLine.arguments
let sourcePath = arguments.count > 1 ? arguments[1] : "/Applications/Qobuz.app/Contents/Resources/icon.icns"
let projectDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let resources = projectDir.appendingPathComponent("Resources", isDirectory: true)
let iconset = resources.appendingPathComponent("AppIcon.iconset", isDirectory: true)

guard let source = NSImage(contentsOfFile: sourcePath) else {
    FileHandle.standardError.write(Data("Cannot read Qobuz icon at \(sourcePath)\n".utf8))
    exit(1)
}
try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(size: Int, to url: URL) throws {
    let side = CGFloat(size)
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw NSError(domain: "icon", code: 1)
    }
    let graphics = NSGraphicsContext(cgContext: context, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    source.draw(in: NSRect(x: 0, y: 0, width: side, height: side),
                from: NSRect(x: 0, y: 0, width: source.size.width, height: source.size.height),
                operation: .sourceOver, fraction: 1)

    let scale = side / 1024
    let center = CGPoint(x: side / 2, y: 250 * scale)
    let radius = 122 * scale

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 14 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -5 * scale)
    shadow.set()
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).fill()
    NSGraphicsContext.current?.cgContext.setShadow(offset: .zero, blur: 0, color: nil)

    NSColor.black.setFill()
    let shaft = NSBezierPath(roundedRect: NSRect(x: center.x - 15 * scale, y: center.y - 12 * scale,
                                                 width: 30 * scale, height: 74 * scale),
                             xRadius: 8 * scale, yRadius: 8 * scale)
    shaft.fill()
    let head = NSBezierPath()
    head.move(to: CGPoint(x: center.x - 60 * scale, y: center.y - 2 * scale))
    head.line(to: CGPoint(x: center.x + 60 * scale, y: center.y - 2 * scale))
    head.line(to: CGPoint(x: center.x, y: center.y - 74 * scale))
    head.close()
    head.fill()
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
for (name, size) in sizes {
    try render(size: size, to: iconset.appendingPathComponent(name))
}
try render(size: 1024, to: resources.appendingPathComponent("AppIcon.png"))
try render(size: 256, to: resources.appendingPathComponent("SidebarIcon.png"))
print("Icon written to \(resources.path)")

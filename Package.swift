// swift-tools-version: 6.0
import Foundation
import PackageDescription

// SwiftPM otherwise stamps the deployment target (14.0) into LC_BUILD_VERSION
// instead of the SDK the binary is actually linked against. AppKit uses that
// field to decide between legacy and current window/control appearance.
let macOSDeploymentTarget = "14.0"
let macOSSDKVersion: String = {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["--show-sdk-version"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
        process.waitUntilExit()
        let value = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus == 0,
           value.range(of: #"^[0-9]+(\.[0-9]+)*$"#, options: .regularExpression) != nil {
            return value
        }
    } catch {}
    return macOSDeploymentTarget
}()

let package = Package(
    name: "QobuzDownloaderXMac",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "QobuzCore", targets: ["QobuzCore"]),
        .executable(name: "QobuzDownloaderX", targets: ["QobuzDownloaderXMac"])
    ],
    targets: [
        .target(name: "QobuzCore"),
        .executableTarget(
            name: "QobuzDownloaderXMac",
            dependencies: ["QobuzCore"],
            linkerSettings: [.unsafeFlags([
                "-Xlinker", "-platform_version", "-Xlinker", "macos",
                "-Xlinker", macOSDeploymentTarget, "-Xlinker", macOSSDKVersion
            ])]
        ),
        .testTarget(name: "QobuzCoreTests", dependencies: ["QobuzCore", "QobuzDownloaderXMac"])
    ]
)

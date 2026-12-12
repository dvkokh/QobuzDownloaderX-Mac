import AppKit
import QobuzCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        removeBundleQuarantine()
    }

    /// Ad-hoc builds are not notarized. If macOS has already allowed the app to
    /// start once, clear quarantine from the bundle so subsequent launches do
    /// not ask again. This cannot run before the first successful launch.
    private func removeBundleQuarantine() {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        process.arguments = ["-cr", bundle.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case system, dark, light
    var id: String { rawValue }
    var title: String {
        switch self { case .system: "Системная"; case .dark: "Тёмная"; case .light: "Светлая" }
    }
    var scheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
}

@main
struct QobuzDownloaderXApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup("QobuzDownloaderX", id: "main") {
            ContentView().environmentObject(store)
                .frame(minWidth: 920, minHeight: 640)
                .environment(\.locale, store.locale)
                .preferredColorScheme(store.theme.scheme)
                .alert("QobuzDownloaderX", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
                    Button("OK") { store.error = nil }
                } message: { Text(store.error ?? "") }
        }
        .defaultSize(width: 1120, height: 760)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .sidebar) {
                Button(store.columnVisibility == .detailOnly ? "Показать боковую панель" : "Скрыть боковую панель") {
                    store.toggleSidebar()
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(store.credentials == nil)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Настройки…") { store.section = .settings }
                    .keyboardShortcut(",", modifiers: .command)
                    .disabled(store.credentials == nil)
            }
            CommandMenu("Вид") {
                Menu("Сортировка") {
                    Picker("По", selection: $store.searchSort) {
                        ForEach(SearchSort.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
                    }
                    Divider()
                    Picker("Порядок", selection: $store.searchSortAscending) {
                        Text("По возрастанию").tag(true)
                        Text("По убыванию").tag(false)
                    }
                }
                .disabled(store.credentials == nil)
            }
            CommandMenu("Загрузки") {
                Button("Вставить ссылки из буфера") { store.pasteLinks() }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(store.credentials == nil || store.isResolving)
                Divider()
                Button("Начать") { store.start() }.keyboardShortcut("r").disabled(store.isRunning || store.waitingCount == 0)
                Button("Остановить") { store.stop() }.keyboardShortcut(".").disabled(!store.isRunning)
                Divider()
                Button("Очистить очередь") { store.clearQueue() }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
                    .disabled(store.jobs.isEmpty)
                Button("Показать папку") { store.showFolder() }.keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
    }
}

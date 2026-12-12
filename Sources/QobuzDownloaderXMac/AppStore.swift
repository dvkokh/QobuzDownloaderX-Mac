import AppKit
import Foundation
import QobuzCore
import SwiftUI
import UniformTypeIdentifiers

enum AppSection: String, CaseIterable, Identifiable {
    case search = "Поиск", favorites = "Избранное", queue = "Загрузки", log = "Журнал", settings = "Настройки"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .queue: "arrow.down.circle"
        case .search: "magnifyingglass"
        case .favorites: "heart"
        case .settings: "gearshape"
        case .log: "list.bullet.rectangle"
        }
    }
}

struct DownloadJob: Identifiable, Codable {
    enum Status: String, Codable {
        case waiting = "В очереди", downloading = "Загрузка", completed = "Готово"
        case skipped = "Уже существует", failed = "Ошибка", cancelled = "Остановлено"
        case unavailable = "Недоступно"
    }
    let id: UUID
    let item: ResolvedTrack
    var status: Status
    var progress: Double
    var speed: Double?
    var message: String?
    var file: URL?
    var key: String { "\(item.track.id)|\(item.playlistID ?? item.playlist ?? "")|\(item.position ?? 0)" }

    init(id: UUID = UUID(), item: ResolvedTrack, status: Status = .waiting, progress: Double = 0,
         speed: Double? = nil, message: String? = nil, file: URL? = nil) {
        self.id = id
        self.item = item
        self.status = status
        self.progress = progress
        self.speed = speed
        self.message = message
        self.file = file
    }
}

enum QueueRowID: Hashable, Identifiable {
    case job(UUID)
    case album(String)
    var id: String {
        switch self {
        case .job(let id): "job-\(id.uuidString)"
        case .album(let id): "album-\(id)"
        }
    }
}

struct AlbumQueueGroup: Identifiable {
    let id: String
    let album: Album?
    let artist: String
    let jobs: [DownloadJob]
    var doneCount: Int { jobs.filter { [.completed, .skipped, .unavailable].contains($0.status) }.count }
    var isDownloading: Bool { jobs.contains { $0.status == .downloading } }
    var progress: Double {
        guard !jobs.isEmpty else { return 0 }
        return jobs.map(\.progress).reduce(0, +) / Double(jobs.count)
    }
    var speed: Double { jobs.compactMap(\.speed).reduce(0, +) }
}

enum QueueEntry: Identifiable {
    case single(DownloadJob)
    case album(AlbumQueueGroup)
    var id: QueueRowID {
        switch self {
        case .single(let job): .job(job.id)
        case .album(let group): .album(group.id)
        }
    }
    static func build(from jobs: [DownloadJob], minimumAlbumTracks: Int = 3) -> [QueueEntry] {
        var byAlbum: [String: [DownloadJob]] = [:]
        for job in jobs {
            if let key = albumKey(job.item) { byAlbum[key, default: []].append(job) }
        }
        var emitted = Set<String>()
        var entries: [QueueEntry] = []
        for job in jobs {
            guard let key = albumKey(job.item), (byAlbum[key]?.count ?? 0) >= minimumAlbumTracks,
                  let groupJobs = byAlbum[key] else {
                entries.append(.single(job))
                continue
            }
            if emitted.insert(key).inserted {
                entries.append(.album(AlbumQueueGroup(id: key, album: job.item.album,
                                                       artist: job.item.track.artistName, jobs: groupJobs)))
            }
        }
        return entries
    }
    static func albumKey(_ item: ResolvedTrack) -> String? {
        guard item.playlist == nil else { return nil }
        if let id = item.album?.id.value { return id }
        guard item.track.album != nil else { return nil }
        return "\(item.track.album?.artist?.name ?? "")/\(item.album?.displayTitle ?? item.track.album?.displayTitle ?? "")"
    }
}

struct LogEntry: Identifiable {
    let id = UUID()
    let date = Date()
    let text: String
    let isError: Bool
}

@MainActor
final class AppStore: ObservableObject {
    @Published var savedAccounts: [Credentials] = []
    @Published var credentials: Credentials?
    @Published var section: AppSection = .queue
    @Published var columnVisibility: NavigationSplitViewVisibility = .all
    @Published var queueRevision = 0
    @Published var jobs: [DownloadJob] = []
    @Published var logs: [LogEntry] = []
    @Published var isRunning = false
    @Published var isResolving = false
    @Published var isSearching = false
    @Published var isLoadingMore = false
    @Published var isLoggingIn = false
    @Published var searchQuery = ""
    @Published var searchResults: SearchResults?
    @Published var searchSort: SearchSort = .name {
        didSet { UserDefaults.standard.set(searchSort.rawValue, forKey: "searchSort") }
    }
    @Published var searchSortAscending = true {
        didSet { UserDefaults.standard.set(searchSortAscending, forKey: "searchSortAscending") }
    }
    @Published var favoritesType: FavoritesType = .albums
    @Published var favorites: Favorites?
    @Published var isLoadingFavorites = false
    @Published var isLoadingMoreFavorites = false
    @Published var releaseLink: QobuzLink?
    @Published var error: String?
    @Published var quality: AudioQuality { didSet { UserDefaults.standard.set(quality.rawValue, forKey: "quality") } }
    @Published var downloadFolder: String { didSet { UserDefaults.standard.set(downloadFolder, forKey: "downloadFolder") } }
    @Published var skipExisting: Bool { didSet { UserDefaults.standard.set(skipExisting, forKey: "skipExisting") } }
    @Published var saveCover: Bool { didSet { UserDefaults.standard.set(saveCover, forKey: "saveCover") } }
    @Published var notificationsEnabled: Bool { didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "notificationsEnabled") } }
    @Published var options: DownloadOptions {
        didSet { if let data = try? JSONEncoder().encode(options) { UserDefaults.standard.set(data, forKey: "downloadOptions") } }
    }
    @Published var theme: AppTheme { didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme") } }
    @Published var language: AppLanguage = .automatic {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: "appLanguage")
            L10n.language = language
        }
    }
    private var runner: Task<Void, Never>?
    private var resolver: Task<Void, Never>?
    private var searcher: Task<Void, Never>?
    private var favoritesTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var lastSearchQuery = ""

    func isAlbumQueued(_ album: Album) -> Bool {
        let trackIDs = Set(jobs.compactMap { job in
            job.item.album?.id == album.id ? job.item.track.id.value : nil
        })
        guard !trackIDs.isEmpty else { return false }
        if let total = album.tracks_count, total > 0 { return trackIDs.count >= total }
        return true
    }

    func isTrackQueued(_ track: Track) -> Bool {
        jobs.contains { $0.item.track.id == track.id }
    }

    func isPlaylistQueued(_ playlist: Playlist) -> Bool {
        jobs.contains { $0.item.playlistID == playlist.id.value }
    }

    func removeAlbum(_ album: Album) {
        let before = jobs.count
        jobs.removeAll { job in
            let sameAlbum = job.item.album?.id == album.id || job.item.track.album?.id == album.id
            return sameAlbum && job.status != .downloading
        }
        if jobs.count != before { scheduleQueueSave() }
    }

    func removeTrack(_ track: Track) {
        let before = jobs.count
        jobs.removeAll { $0.item.track.id == track.id && $0.status != .downloading }
        if jobs.count != before { scheduleQueueSave() }
    }

    func removePlaylist(_ playlist: Playlist) {
        let before = jobs.count
        jobs.removeAll { $0.item.playlistID == playlist.id.value && $0.status != .downloading }
        if jobs.count != before { scheduleQueueSave() }
    }

    var locale: Locale { language.resolvedLocale }

    var waitingCount: Int { jobs.filter { $0.status == .waiting }.count }
    var doneCount: Int { jobs.filter { [.completed, .skipped].contains($0.status) }.count }
    var canRetry: Bool { jobs.contains { [.failed, .cancelled].contains($0.status) } }
    var totalSpeed: Double { jobs.compactMap(\.speed).reduce(0, +) }

    static var queueFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QobuzDownloaderX/queue.json")
    }

    init() {
        let defaults = UserDefaults.standard
        quality = AudioQuality(rawValue: defaults.string(forKey: "quality") ?? "27") ?? .hiRes192
        downloadFolder = defaults.string(forKey: "downloadFolder") ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Qobuz").path
        skipExisting = defaults.object(forKey: "skipExisting") as? Bool ?? true
        saveCover = defaults.object(forKey: "saveCover") as? Bool ?? true
        notificationsEnabled = defaults.object(forKey: "notificationsEnabled") as? Bool ?? true
        options = defaults.data(forKey: "downloadOptions").flatMap { try? JSONDecoder().decode(DownloadOptions.self, from: $0) } ?? DownloadOptions()
        theme = AppTheme(rawValue: defaults.string(forKey: "theme") ?? "system") ?? .system
        language = AppLanguage(rawValue: defaults.string(forKey: "appLanguage") ?? "automatic") ?? .automatic
        L10n.language = language
        searchSort = defaults.string(forKey: "searchSort").flatMap(SearchSort.init(rawValue:)) ?? .name
        searchSortAscending = defaults.object(forKey: "searchSortAscending") as? Bool ?? true
        if !ProcessInfo.processInfo.arguments.contains("--smoke-test") {
            do { credentials = try KeychainStore.read(); savedAccounts = try KeychainStore.accounts() }
            catch { self.error = error.localizedDescription }
            restoreQueue()
            if !jobs.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    self?.queueRevision += 1
                }
            }
        }
    }

    func login(email: String, password: String, token: String, appID: String, secret: String, remember: Bool, expectedUserID: String? = nil) async {
        guard !isLoggingIn else { return }
        isLoggingIn = true
        defer { isLoggingIn = false }
        do {
            let session = try await QobuzAPI.login(email: email, password: password, token: token,
                                                  appID: appID.trimmingCharacters(in: .whitespacesAndNewlines),
                                                  secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
            if let expectedUserID, session.userID != expectedUserID {
                throw QobuzError.message("Аккаунт веб-плеера не совпал с ответом Qobuz. Откройте новое окно входа.")
            }
            if remember { try KeychainStore.save(session) }
            else { try KeychainStore.delete() }
            credentials = session
            savedAccounts = try KeychainStore.accounts()
            addLog(L10n.format("Logged in: %@.", session.displayName))
        } catch { self.error = error.localizedDescription }
    }

    func useAccount(_ account: Credentials) async {
        await login(email: "", password: "", token: account.token, appID: account.appID,
                    secret: account.secrets.first ?? "", remember: true, expectedUserID: account.userID)
    }
    func forgetAccount(_ account: Credentials) {
        guard !isRunning, !isResolving else { return }
        do {
            try KeychainStore.forget(account.userID)
            savedAccounts = try KeychainStore.accounts()
            if credentials?.userID == account.userID { credentials = nil }
        } catch { self.error = error.localizedDescription }
    }

    func signOut() {
        stop()
        resolver?.cancel()
        searcher?.cancel()
        favoritesTask?.cancel()
        do {
            try KeychainStore.delete()
            credentials = nil
            searchResults = nil
            favorites = nil
            isSearching = false
            isLoadingFavorites = false
            isLoadingMoreFavorites = false
            addLog(L10n.string("Активная сессия закрыта. Сохранённые профили доступны на экране входа."))
        } catch { self.error = error.localizedDescription }
    }

    func addLinks(_ text: String, openQueue: Bool = true) {
        guard let credentials, !isResolving else { return }
        let links = text.components(separatedBy: .whitespacesAndNewlines).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",;\"'")) }.filter { !$0.isEmpty }
        guard !links.isEmpty else { return }
        isResolving = true
        if openQueue { section = .queue }
        resolver = Task {
            defer { isResolving = false }
            let api = QobuzAPI(credentials: credentials)
            var catalogLinks: [QobuzLink] = []
            for input in links {
                do {
                    let link = try QobuzLink(input)
                    if link.kind == .artist || link.kind == .label {
                        catalogLinks.append(link)
                        continue
                    }
                    let tracks = try await api.resolve(link)
                    try Task.checkCancellation()
                    let added = append(tracks)
                    addLog(L10n.format("Added tracks: %ld.", added))
                    if tracks.isEmpty { self.error = L10n.string("В релизе нет доступных треков.") }
                } catch is CancellationError { break }
                catch {
                    if Task.isCancelled { break }
                    self.error = error.localizedDescription
                    addLog(error.localizedDescription, isError: true)
                }
            }
            if !Task.isCancelled, let first = catalogLinks.first { releaseLink = first }
        }
    }

    @discardableResult
    private func append(_ tracks: [ResolvedTrack]) -> Int {
        var keys = Set(jobs.map(\.key))
        var added = 0
        for track in tracks {
            let job = DownloadJob(item: track)
            if keys.insert(job.key).inserted { jobs.append(job); added += 1 }
        }
        if added > 0 { scheduleQueueSave() }
        return added
    }

    func addAlbums(_ ids: [String], openQueue: Bool = true) {
        guard let credentials, !isResolving, !ids.isEmpty else { return }
        isResolving = true
        if openQueue { section = .queue }
        resolver = Task {
            defer { isResolving = false }
            do {
                let tracks = try await QobuzAPI(credentials: credentials).resolveAlbums(ids)
                try Task.checkCancellation()
                let added = append(tracks)
                addLog(L10n.format("Added tracks: %ld from albums: %ld.", added, ids.count))
            } catch is CancellationError {} catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func search(_ query: String) {
        searcher?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let credentials, !trimmed.isEmpty else {
            isSearching = false
            searchResults = nil
            lastSearchQuery = ""
            return
        }
        lastSearchQuery = trimmed
        isSearching = true
        searcher = Task {
            do {
                let result = try await QobuzAPI(credentials: credentials).search(trimmed)
                try Task.checkCancellation()
                searchResults = result
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { isSearching = false }
        }
    }

    func loadMore(_ type: CatalogSearchType) {
        guard let credentials, !isLoadingMore, let current = searchResults,
              current.canLoadMore(type) else { return }
        let query = lastSearchQuery
        let offset = current.pagination(for: type).count
        isLoadingMore = true
        Task {
            defer { isLoadingMore = false }
            do {
                let next = try await QobuzAPI(credentials: credentials).search(query, offset: offset, limit: 30, type: type.rawValue)
                try Task.checkCancellation()
                if query == lastSearchQuery { searchResults = current.merging(next) }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func setFavoritesType(_ type: FavoritesType) {
        guard type != favoritesType else { return }
        favoritesType = type
        favorites = nil
        isLoadingMoreFavorites = false
        loadFavorites()
    }

    func loadFavorites() {
        favoritesTask?.cancel()
        guard let credentials else { return }
        let type = favoritesType
        isLoadingFavorites = true
        favoritesTask = Task {
            do {
                let result = try await QobuzAPI(credentials: credentials).favorites(type)
                try Task.checkCancellation()
                if favoritesType == type { favorites = result }
            } catch is CancellationError {}
            catch {
                if !Task.isCancelled {
                    self.error = error.localizedDescription
                    addLog(L10n.string("Избранное") + ": " + error.localizedDescription, isError: true)
                }
            }
            if !Task.isCancelled { isLoadingFavorites = false }
        }
    }

    func loadMoreFavorites() {
        guard let credentials, !isLoadingMoreFavorites, !isLoadingFavorites,
              let current = favorites, current.canLoadMore(favoritesType) else { return }
        let type = favoritesType
        let offset = current.pagination(for: type).count
        isLoadingMoreFavorites = true
        Task {
            defer { isLoadingMoreFavorites = false }
            do {
                let next = try await QobuzAPI(credentials: credentials).favorites(type, offset: offset)
                try Task.checkCancellation()
                if type == favoritesType, let latest = favorites { favorites = latest.merging(next) }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func addAllFavorites() {
        guard let credentials, !isResolving, favoritesType == .albums || favoritesType == .tracks else { return }
        let type = favoritesType
        isResolving = true
        section = .queue
        resolver = Task {
            defer { isResolving = false }
            do {
                let tracks = try await QobuzAPI(credentials: credentials).resolveFavorites(type)
                try Task.checkCancellation()
                let added = append(tracks)
                addLog(L10n.format("Favorites (%@): added %ld tracks.", L10n.string(type.title), added))
                if tracks.isEmpty { self.error = L10n.string("В избранном нет доступных треков.") }
            } catch is CancellationError {} catch {
                if !Task.isCancelled {
                    self.error = error.localizedDescription
                    addLog(L10n.string("Избранное") + ": " + error.localizedDescription, isError: true)
                }
            }
        }
    }

    func start() {
        guard let credentials, !isRunning, waitingCount > 0 else { return }
        if notificationsEnabled { SystemIntegration.requestNotificationPermission() }
        isRunning = true
        let root = URL(fileURLWithPath: downloadFolder, isDirectory: true)
        let quality = quality
        let skip = skipExisting
        let cover = saveCover
        let options = options
        scheduleQueueSave()
        runner = Task { [self] in
            defer { isRunning = false; runner = nil }
            let downloader = TrackDownloader(api: QobuzAPI(credentials: credentials))
            while !Task.isCancelled, let index = jobs.firstIndex(where: { $0.status == .waiting }) {
                let id = jobs[index].id
                let item = jobs[index].item
                jobs[index].status = .downloading
                jobs[index].message = nil
                scheduleQueueSave()
                do {
                    let result = try await downloader.download(item, root: root, quality: quality, skipExisting: skip, saveCover: cover, options: options) { [weak self] info in
                        Task { @MainActor in
                            guard let self, let index = self.jobs.firstIndex(where: { $0.id == id }), self.jobs[index].status == .downloading else { return }
                            self.jobs[index].progress = info.fraction
                            self.jobs[index].speed = info.bytesPerSecond
                        }
                    }
                    guard let current = jobs.firstIndex(where: { $0.id == id }) else { continue }
                    jobs[current].speed = nil
                    switch result {
                    case .saved(let url): jobs[current].status = .completed; jobs[current].file = url
                    case .skipped(let url): jobs[current].status = .skipped; jobs[current].file = url
                    case .missing(let url): jobs[current].status = .unavailable; jobs[current].file = url
                    }
                    jobs[current].progress = 1
                    addLog(L10n.string(jobs[current].status.rawValue) + ": " + item.track.displayTitle)
                    for warning in await downloader.takeWarnings() { addLog(warning, isError: true) }
                    scheduleQueueSave()
                } catch {
                    guard let current = jobs.firstIndex(where: { $0.id == id }) else { break }
                    jobs[current].speed = nil
                    jobs[current].status = Task.isCancelled ? .cancelled : .failed
                    jobs[current].message = Task.isCancelled ? "Загрузка остановлена." : error.localizedDescription
                    addLog(jobs[current].message ?? L10n.string("Ошибка загрузки."), isError: !Task.isCancelled)
                    scheduleQueueSave()
                    if Task.isCancelled { break }
                    if case QobuzError.legacyEndpoint = error {
                        self.error = error.localizedDescription
                        break
                    }
                    if case QobuzError.http(let code, _) = error, [401, 429].contains(code) {
                        self.error = error.localizedDescription
                        break
                    }
                }
            }
            if !Task.isCancelled && waitingCount == 0 { notifyQueueFinished() }
        }
    }

    func stop() {
        runner?.cancel()
        for index in jobs.indices where jobs[index].status == .downloading {
            jobs[index].status = .cancelled
            jobs[index].speed = nil
            jobs[index].message = "Загрузка остановлена."
        }
        isRunning = false
        scheduleQueueSave()
    }
    func retry() {
        guard !isRunning else { return }
        for index in jobs.indices where [.failed, .cancelled].contains(jobs[index].status) {
            jobs[index].status = .waiting
            jobs[index].progress = 0
            jobs[index].speed = nil
            jobs[index].message = nil
        }
        scheduleQueueSave()
        start()
    }
    func clearFinished() {
        jobs.removeAll { [.completed, .skipped].contains($0.status) }
        scheduleQueueSave()
    }
    func clearQueue() {
        stop()
        resolver?.cancel()
        jobs.removeAll()
        saveQueueNow()
    }
    func remove(_ job: DownloadJob) {
        guard job.status != .downloading else { return }
        jobs.removeAll { $0.id == job.id }
        scheduleQueueSave()
    }
    func removeSelection(_ selection: Set<QueueRowID>) {
        var ids = Set<UUID>()
        for entry in selection {
            switch entry {
            case .job(let id): ids.insert(id)
            case .album(let albumID):
                for job in jobs where QueueEntry.albumKey(job.item) == albumID { ids.insert(job.id) }
            }
        }
        let before = jobs.count
        jobs.removeAll { ids.contains($0.id) && $0.status != .downloading }
        if jobs.count != before { scheduleQueueSave() }
    }
    func removableCount(in selection: Set<QueueRowID>) -> Int {
        let selected = Set(jobs.filter { job in
            selection.contains(.job(job.id)) || QueueEntry.albumKey(job.item).map { selection.contains(.album($0)) } == true
        }.filter { $0.status != .downloading }.map(\.id))
        return selected.count
    }
    func pasteLinks() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        addLinks(text)
    }
    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard credentials != nil, !isResolving else { return false }
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { [weak self] item, _ in
                    let url = (item as? URL) ?? (item as? String).flatMap(URL.init(string:))
                    guard let url else { return }
                    Task { @MainActor in self?.addLinks(url.absoluteString) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { [weak self] item, _ in
                    let text = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                    guard let text else { return }
                    Task { @MainActor in self?.addLinks(text) }
                }
            }
        }
        return accepted
    }
    func handleIncomingURL(_ url: URL) {
        if url.scheme == "qbdLX" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let target = components.queryItems?.first(where: { $0.name == "url" })?.value {
                addLinks(target)
            } else {
                let raw = url.path.isEmpty ? (url.host ?? "") : String(url.path.dropFirst())
                addLinks(raw.removingPercentEncoding ?? raw)
            }
        } else if url.isFileURL {
            if url.pathExtension == "webloc",
               let data = try? Data(contentsOf: url),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let link = plist["URL"] as? String {
                addLinks(link)
            } else if let text = try? String(contentsOf: url, encoding: .utf8) {
                addLinks(text)
            }
        } else {
            addLinks(url.absoluteString)
        }
    }
    func toggleSidebar() {
        withAnimation(.easeInOut(duration: 0.25)) {
            columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: downloadFolder, isDirectory: true)
        panel.prompt = "Выбрать"
        if panel.runModal() == .OK, let url = panel.url { downloadFolder = url.path }
    }
    func showFolder() {
        let url = URL(fileURLWithPath: downloadFolder, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        } catch { self.error = error.localizedDescription }
    }
    func addLog(_ text: String, isError: Bool = false) {
        logs.append(LogEntry(text: text, isError: isError))
        if logs.count > 500 { logs.removeFirst(logs.count - 500) }
    }

    private func notifyQueueFinished() {
        guard notificationsEnabled else { return }
        let saved = jobs.filter { $0.status == .completed }.count
        let skipped = jobs.filter { $0.status == .skipped }.count
        let failed = jobs.filter { $0.status == .failed }.count
        guard saved + skipped + failed > 0 else { return }
        var parts = [L10n.format("Saved: %ld", saved)]
        if skipped > 0 { parts.append(L10n.format("skipped: %ld", skipped)) }
        if failed > 0 { parts.append(L10n.format("errors: %ld", failed)) }
        SystemIntegration.notify(title: L10n.string("QobuzDownloaderX — очередь завершена"), body: parts.joined(separator: ", "))
    }

    private func restoreQueue() {
        guard let data = try? Data(contentsOf: Self.queueFileURL),
              let saved = try? JSONDecoder().decode([DownloadJob].self, from: data) else { return }
        jobs = saved.map { job in
            var copy = job
            copy.speed = nil
            if copy.status == .downloading
                || ([.completed, .skipped].contains(copy.status) && copy.file.map { !FileManager.default.fileExists(atPath: $0.path) } == true) {
                copy.status = .waiting
                copy.progress = 0
            }
            return copy
        }
    }

    private func scheduleQueueSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.saveQueueNow()
        }
    }

    private func saveQueueNow() {
        saveTask?.cancel()
        let snapshot = jobs.map { job -> DownloadJob in
            var copy = job
            copy.speed = nil
            return copy
        }
        let url = Self.queueFileURL
        Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: url, options: .atomic)
            } catch {}
        }
    }
}

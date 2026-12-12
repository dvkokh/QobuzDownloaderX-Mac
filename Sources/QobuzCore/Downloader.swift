import Foundation

public enum DownloadResult: Sendable { case saved(URL), skipped(URL), missing(URL) }

public struct TransferProgress: Sendable {
    public let fraction: Double
    public let bytesPerSecond: Double?
    public init(fraction: Double, bytesPerSecond: Double? = nil) {
        self.fraction = fraction
        self.bytesPerSecond = bytesPerSecond
    }
}

final class SpeedTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var windowStart = Date().timeIntervalSince1970
    private var windowBytes: Int64 = 0
    private var lastSpeed: Double?

    func update(bytes: Int64) -> Double? {
        lock.withLock {
            let now = Date().timeIntervalSince1970
            let elapsed = now - windowStart
            let interval = lastSpeed == nil ? 0.15 : 0.5
            if elapsed >= interval {
                let current = Double(bytes - windowBytes) / elapsed
                if current >= 0 { lastSpeed = lastSpeed.map { $0 * 0.5 + current * 0.5 } ?? current }
                windowStart = now
                windowBytes = bytes
            }
            return lastSpeed
        }
    }
}

public enum FileNaming {
    public static func component(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:\u{0}").union(.controlCharacters)
        var result = name.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
            .precomposedStringWithCanonicalMapping
        while result.utf8.count > 160 { result.removeLast() }
        return result.isEmpty ? "Untitled" : result
    }

    public static func destination(for item: ResolvedTrack, root: URL, quality: AudioQuality, options: DownloadOptions = DownloadOptions()) -> URL {
        let tags = AudioTags(item)
        var folder = root
        if let playlist = item.playlist {
            folder = root.appendingPathComponent("Playlists", isDirectory: true)
                .appendingPathComponent(collectionName(playlist, id: item.playlistID), isDirectory: true)
        } else if options.folderTemplate == DownloadOptions().folderTemplate {
            folder = root.appendingPathComponent(component(tags.albumArtist), isDirectory: true)
                .appendingPathComponent(collectionName(tags.album, id: item.album?.id.value), isDirectory: true)
        } else {
            let path = NameTemplate.render(options.folderTemplate, item: item, quality: quality)
            for component in path.split(separator: "/") { folder.appendPathComponent(String(component), isDirectory: true) }
        }
        if options.discSubfolders, (item.album?.media_count ?? 1) > 1 {
            folder.appendPathComponent(String(format: "CD %02d", tags.disc), isDirectory: true)
        }
        let template = item.playlist != nil ? "{track:03} - {artist} - {title}" : options.fileTemplate
        let name = NameTemplate.render(template, item: item, quality: quality, maxBytes: options.maxNameBytes)
        return folder.appendingPathComponent("\(name).\(quality.fileExtension)")
    }

    private static func collectionName(_ name: String, id: String?) -> String {
        guard let id else { return component(name) }
        var safeID = component(id)
        while safeID.utf8.count > 48 { safeID.removeLast() }
        // Keep the ID even when a long title is truncated, avoiding collisions between editions.
        return "\(component(name)) [\(safeID)]"
    }
}

public actor TrackDownloader {
    let api: QobuzAPI
    let session: URLSession
    var coverCache: [URL: Data] = [:]
    let modern: ModernStreamClient
    var completedGoodies = Set<QobuzID>()
    private var warnings: [String] = []
    public func takeWarnings() -> [String] { defer { warnings.removeAll() }; return warnings }

    public init(api: QobuzAPI, session: URLSession = .shared) {
        self.api = api
        self.session = session
        modern = ModernStreamClient(api: api)
    }

    public func download(_ item: ResolvedTrack, root: URL, quality: AudioQuality, skipExisting: Bool,
                         saveCover: Bool, options: DownloadOptions = DownloadOptions(),
                         progress: @escaping @Sendable (TransferProgress) -> Void) async throws -> DownloadResult {
        try Task.checkCancellation()
        try NameTemplate.validate(options.folderTemplate, folder: true)
        try NameTemplate.validate(options.fileTemplate, folder: false)
        let desired = FileNaming.destination(for: item, root: root, quality: quality, options: options)
        if item.track.streamable == false {
            guard options.missingMarkers else { throw QobuzError.message("Трек недоступен для этого аккаунта или региона.") }
            let marker = desired.deletingPathExtension().appendingPathExtension("missing")
            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("Qobuz track \(item.track.id): \(item.track.displayTitle)\nТрек недоступен для аккаунта.\n".utf8).write(to: marker, options: .atomic)
            return .missing(marker)
        }
        if skipExisting && FileManager.default.fileExists(atPath: desired.path) {
            try await saveExtras(for: item, destination: desired, saveCover: saveCover, options: options)
            return .skipped(desired)
        }
        let asset = try await asset(item: item, quality: quality, mode: options.streamProtocol)
        let actual = asset.quality
        let destination = FileNaming.destination(for: item, root: root, quality: actual, options: options)
        if skipExisting && FileManager.default.fileExists(atPath: destination.path) {
            try await saveExtras(for: item, destination: destination, saveCover: saveCover, options: options)
            return .skipped(destination)
        }
        let folder = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary: URL
        switch asset.source {
        case .direct(let url): temporary = try await downloadDirect(url, progress: progress)
        case .segmented(let descriptor):
            let staging = folder.appendingPathComponent(".\(UUID().uuidString).cmaf-partial")
            do { try await modern.assemble(descriptor, session: session, destination: staging, progress: progress) }
            catch { try? FileManager.default.removeItem(at: staging); throw error }
            temporary = staging
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        let audio = try FileHandle(forReadingFrom: temporary)
        let signature = try audio.read(upToCount: 4) ?? Data()
        try audio.close()
        guard actual == .mp3 ? (signature.prefix(3) == Data("ID3".utf8) || AudioTagger.isMP3(signature)) : signature == Data("fLaC".utf8) else {
            throw QobuzError.message("Формат загруженного файла не совпадает с форматом Qobuz. Файл не сохранён.")
        }
        let cover = (saveCover || options.tags.enabled.contains(.image)) ? try await fetchCover(for: item.album?.image, options: options) : nil
        let staging = folder.appendingPathComponent(".\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: staging) }
        try AudioTagger.write(source: temporary, destination: staging, tags: AudioTags(item, options: options.tags), cover: cover)
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: destination.path) {
            if skipExisting {
                try await saveExtras(for: item, destination: destination, saveCover: saveCover, options: options, cover: cover)
                return .skipped(destination)
            }
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
        } else { try FileManager.default.moveItem(at: staging, to: destination) }
        try await saveExtras(for: item, destination: destination, saveCover: saveCover, options: options, cover: cover)
        let marker = destination.deletingPathExtension().appendingPathExtension("missing")
        if FileManager.default.fileExists(atPath: marker.path) { try? FileManager.default.removeItem(at: marker) }
        progress(TransferProgress(fraction: 1))
        return .saved(destination)
    }

    private func saveExtras(for item: ResolvedTrack, destination: URL, saveCover: Bool,
                            options: DownloadOptions, cover: Data? = nil) async throws {
        try Task.checkCancellation()
        let folder = destination.deletingLastPathComponent()
        let artworkFolder = options.discSubfolders && (item.album?.media_count ?? 1) > 1 ? folder.deletingLastPathComponent() : folder
        try FileManager.default.createDirectory(at: artworkFolder, withIntermediateDirectories: true)
        if saveCover {
            let data: Data?
            if let cover { data = cover } else { data = try await fetchCover(for: item.album?.image, options: options) }
            if let data {
                let coverFile = artworkFolder.appendingPathComponent(AudioTagger.imageMIME(data) == "image/png" ? "cover.png" : "cover.jpg")
                if !FileManager.default.fileExists(atPath: coverFile.path) { try? data.write(to: coverFile, options: .atomic) }
            }
        }
        if options.saveGoodies, let album = item.album, !completedGoodies.contains(album.id) {
            do {
                try await downloadGoodies(album, folder: artworkFolder)
                completedGoodies.insert(album.id)
            } catch {
                try Task.checkCancellation()
                warnings.append("Буклет не загружен: \(album.displayTitle).")
            }
        }
    }

    private func fetchCover(for image: Cover?, options: DownloadOptions) async throws -> Data? {
        guard let image, let url = options.coverSize.url(for: image) else { return nil }
        if let cached = coverCache[url] { return cached }
        do {
            var (data, response) = try await session.data(from: url)
            if (response as? HTTPURLResponse)?.statusCode != 200, let fallback = image.url, fallback != url {
                (data, response) = try await session.data(from: fallback)
            }
            try Task.checkCancellation()
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 15_000_000, AudioTagger.imageMIME(data) != nil else { return nil }
            if coverCache.count >= 8 { coverCache.removeAll() }
            coverCache[url] = data
            return data
        } catch is CancellationError { throw CancellationError() }
        catch { try Task.checkCancellation(); return nil } // Artwork failure must not discard a complete audio download.
    }
    private enum Source { case direct(URL), segmented(ModernStreamClient.Descriptor) }
    private struct Asset { let source: Source; let quality: AudioQuality }
    private func asset(item: ResolvedTrack, quality: AudioQuality, mode: StreamProtocol) async throws -> Asset {
        func checkDuration(_ duration: Double?) throws {
            if let duration, let full = item.track.duration, full > 45, duration + 5 < Double(full) { throw QobuzError.previewOnly }
        }
        func actual(_ format: Int?) throws -> AudioQuality {
            guard let format else { return quality }
            guard let quality = AudioQuality(rawValue: String(format)) else { throw QobuzError.message("Qobuz вернул неподдерживаемый формат \(format).") }
            return quality
        }
        func legacy() async throws -> Asset {
            let stream = try await api.stream(for: item.track.id.value, quality: quality)
            try checkDuration(stream.duration)
            return Asset(source: .direct(stream.url!), quality: try actual(stream.format_id))
        }
        func current() async throws -> Asset {
            let descriptor = try await modern.descriptor(trackID: item.track.id.value, quality: quality)
            try checkDuration(descriptor.manifest.duration)
            let format = try actual(descriptor.manifest.format_id)
            if let url = descriptor.manifest.url, descriptor.manifest.url_template == nil {
                guard url.scheme == "https" else { throw CMAF.invalid }
                return Asset(source: .direct(url), quality: format)
            }
            return Asset(source: .segmented(descriptor), quality: format)
        }
        switch mode {
        case .legacy: return try await legacy()
        case .modern: return try await current()
        case .automatic:
            if quality == .mp3 {
                do { return try await legacy() }
                catch QobuzError.legacyEndpoint { return try await current() }
            }
            do { return try await current() }
            catch QobuzError.http(let code, _) where [404, 410, 501].contains(code) { return try await legacy() }
        }
    }
    private func downloadDirect(_ url: URL, progress: @escaping @Sendable (TransferProgress) -> Void) async throws -> URL {
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                let (temporary, response) = try await session.download(for: request, delegate: DownloadProgress(progress))
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard !(200..<300).contains(status) else { return temporary }
                try? FileManager.default.removeItem(at: temporary)
                if [429, 500, 502, 503, 504].contains(status), attempt < 2 {
                    try await Task.sleep(for: .seconds(attempt + 1))
                    continue
                }
                throw QobuzError.message("Сервер аудиофайлов не выполнил загрузку (HTTP \(status)).")
            } catch let error as URLError where QobuzAPI.retryableNetworkCodes.contains(error.code) && attempt < 2 {
                try await Task.sleep(for: .seconds(attempt + 1))
            }
        }
        throw QobuzError.message("Не удалось загрузить аудиофайл.")
    }
    private func downloadGoodies(_ album: Album, folder: URL) async throws {
        for (index, goodie) in (album.goodies ?? []).enumerated() {
            try Task.checkCancellation()
            guard let url = goodie.url, url.scheme == "https" else { continue }
            let (temporary, response) = try await session.download(from: url)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                warnings.append("Буклет «\(goodie.name ?? goodie.description ?? "Booklet")» не загружен: HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0).")
                continue
            }
            let mime = response.mimeType ?? ""
            let handle = try FileHandle(forReadingFrom: temporary)
            let signature = try handle.read(upToCount: 8) ?? Data()
            try handle.close()
            let ext = signature.starts(with: Data("%PDF-".utf8)) ? "pdf"
                : AudioTagger.imageMIME(signature) == "image/jpeg" ? "jpg"
                : AudioTagger.imageMIME(signature) == "image/png" ? "png" : nil
            guard let ext else { continue }
            guard mime != "text/html" else { continue }
            let target = folder.appendingPathComponent("\(index + 1) - \(FileNaming.component(goodie.name ?? goodie.description ?? "Booklet")).\(ext)")
            if !FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.moveItem(at: temporary, to: target)
            }
        }
    }

}

final class DownloadProgress: NSObject, URLSessionDownloadDelegate, Sendable {
    let progress: @Sendable (TransferProgress) -> Void
    let tracker = SpeedTracker()
    init(_ progress: @escaping @Sendable (TransferProgress) -> Void) { self.progress = progress }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let speed = tracker.update(bytes: totalBytesWritten)
        guard totalBytesExpectedToWrite > 0 else {
            progress(TransferProgress(fraction: 0, bytesPerSecond: speed))
            return
        }
        progress(TransferProgress(fraction: min(0.99, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)),
                                  bytesPerSecond: speed))
    }
}

import Foundation

public enum TagField: String, CaseIterable, Identifiable, Codable, Sendable {
    case title, artist, album, albumArtist, track, trackTotal, disc, discTotal, genre, composer
    case date, year, isrc, upc, copyright, label, producer, involvedPeople, explicit, mediaType, url, comment, image
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .title: "Название трека"; case .artist: "Исполнители"; case .album: "Альбом"; case .albumArtist: "Исполнитель альбома"
        case .track: "Номер трека"; case .trackTotal: "Всего треков"; case .disc: "Номер диска"; case .discTotal: "Всего дисков"
        case .genre: "Жанр"; case .composer: "Композиторы"; case .date: "Дата релиза"; case .year: "Год"
        case .isrc: "ISRC"; case .upc: "UPC / Barcode"; case .copyright: "Copyright"; case .label: "Лейбл"
        case .producer: "Продюсеры"; case .involvedPeople: "Участники и роли"; case .explicit: "Explicit"
        case .mediaType: "Тип релиза"; case .url: "Ссылка Qobuz"; case .comment: "Комментарий"; case .image: "Встроенная обложка"
        }
    }
}

public enum CoverSize: String, CaseIterable, Identifiable, Codable, Sendable {
    case thumbnail, small, large, max, original
    public var id: String { rawValue }
    public var title: String { self == .original ? "Оригинал" : self == .max ? "Максимальная" : rawValue }
    public func url(for cover: Cover) -> URL? {
        switch self {
        case .thumbnail: return cover.thumbnail.flatMap(URL.init(string:)) ?? cover.url
        case .small: return cover.small.flatMap(URL.init(string:)) ?? cover.url
        case .large: return cover.url
        case .max, .original:
            guard let base = cover.url else { return nil }
            let replacement = self == .max ? "_max.jpg" : "_org.jpg"
            return URL(string: base.absoluteString.replacingOccurrences(of: #"_(\d+|max|org)\.jpg$"#, with: replacement, options: .regularExpression))
        }
    }
}

public struct TagOptions: Codable, Equatable, Sendable {
    public var enabled = Set(TagField.allCases)
    public var mergePerformers = false
    public var listSeparator = "; "
    public var lastSeparator = " & "
    public var comment = ""
    public init() {}
}

public struct DownloadOptions: Codable, Equatable, Sendable {
    public var streamProtocol: StreamProtocol = .automatic
    public var folderTemplate = "{albumArtist}/{album} [{albumID}]"
    public var fileTemplate = "{disc}-{track:02} - {title}"
    public var maxNameBytes = 160
    public var discSubfolders = false
    public var tags = TagOptions()
    public var coverSize: CoverSize = .max
    public var saveGoodies = false
    public var missingMarkers = true
    public var showDetails = true
    public init() {}
    public static let folderPresets = [
        "{albumArtist}/{album} [{albumID}]",
        "{albumArtist} - {album} - {quality}",
        "{albumArtist} - {album} - {quality} - {year}",
        "{albumArtist}/{album}/{quality}"
    ]
    public static let filePresets = ["{disc}-{track:02} - {title}", "{track:02} - {title}", "{track:02} {title}", "{track:02} - {artist} - {title}"]
}

public enum NameTemplate {
    public static let tokens = ["albumArtist", "artist", "album", "albumID", "title", "track", "track:02", "track:03", "disc", "disc:02", "year", "quality"]
    public static func validate(_ template: String, folder: Bool) throws {
        guard !template.isEmpty, template.utf8.count <= 1000, !template.hasPrefix("/"), !template.contains("\\") else { throw invalid }
        let components = template.split(separator: "/", omittingEmptySubsequences: false)
        guard folder || components.count == 1, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw invalid }
        var remainder = template
        for token in tokens { remainder = remainder.replacingOccurrences(of: "{\(token)}", with: "") }
        guard !remainder.contains("{"), !remainder.contains("}") else { throw invalid }
    }
    static var invalid: QobuzError { .message("Некорректный шаблон имени. Используйте поддерживаемые {поля} и относительные пути без «..».") }
    public static func render(_ template: String, item: ResolvedTrack, quality: AudioQuality, maxBytes: Int = 160) -> String {
        let tags = AudioTags(item)
        let track = item.position ?? tags.track
        let values = ["albumArtist": tags.albumArtist, "artist": tags.artist, "album": tags.album,
                      "albumID": item.album?.id.value ?? item.track.id.value, "title": tags.title,
                      "track": String(track), "track:02": String(format: "%02d", track), "track:03": String(format: "%03d", track),
                      "disc": String(tags.disc), "disc:02": String(format: "%02d", tags.disc), "year": String(tags.date?.prefix(4) ?? ""),
                      "quality": quality == .mp3 ? "MP3 320" : quality == .cd ? "FLAC 16-44.1" : quality == .hiRes96 ? "FLAC 24-96" : "FLAC 24-192"]
        return template.split(separator: "/", omittingEmptySubsequences: false).map { component in
            var value = String(component)
            for token in tokens {
                value = value.replacingOccurrences(of: "{\(token)}", with: FileNaming.component(values[token] ?? ""))
            }
            value = FileNaming.component(value)
            let limit = min(220, max(32, maxBytes))
            while value.utf8.count > limit { value.removeLast() }
            return value
        }.joined(separator: "/")
    }
}

public enum PerformerCredits {
    public static func parse(_ text: String?) -> [(name: String, roles: [String])] {
        (text ?? "").components(separatedBy: " - ").flatMap { block in
            block.split(separator: ";").compactMap { record in
                let values = record.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard values.count > 1, !values[0].isEmpty else { return nil }
                return (values[0], Array(values.dropFirst()))
            }
        }
    }
    static func joined(_ values: [String], options: TagOptions) -> [String] {
        var seen = Set<String>()
        let unique = values.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard options.mergePerformers, unique.count > 1 else { return unique }
        return [unique.dropLast().joined(separator: options.listSeparator) + options.lastSeparator + unique.last!]
    }
}

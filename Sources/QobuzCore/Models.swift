import Foundation

public struct QobuzID: Codable, Hashable, Sendable, CustomStringConvertible {
    public let value: String
    public var description: String { value }
    public init(_ value: String) { self.value = value }
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) { value = string }
        else { value = String(try container.decode(Int64.self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

public enum AudioQuality: String, CaseIterable, Identifiable, Codable, Sendable {
    case mp3 = "5", cd = "6", hiRes96 = "7", hiRes192 = "27"
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .mp3: "MP3 · 320 kbps"
        case .cd: "FLAC · 16-bit / 44.1 kHz"
        case .hiRes96: "FLAC · до 24-bit / 96 kHz"
        case .hiRes192: "FLAC · до 24-bit / 192 kHz"
        }
    }
    public var fileExtension: String { self == .mp3 ? "mp3" : "flac" }
}

public struct QobuzLink: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case album, track, playlist, artist, label, favorites }
    public let kind: Kind
    public let id: String

    public init(_ input: String) throws {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.lowercased().hasPrefix("http://"), !text.lowercased().hasPrefix("https://") {
            text = "https://" + text
        }
        guard let url = URL(string: text),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased(), host == "qobuz.com" || host.hasSuffix(".qobuz.com"),
              url.user == nil, url.password == nil, url.port == nil else {
            throw QobuzError.message("Нужна ссылка на qobuz.com: трек, альбом, плейлист, исполнитель, лейбл или избранное.")
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        // play.qobuz.com/user/library/favorites[/<type>] opens the account's favorites.
        if let index = parts.firstIndex(of: "favorites"), index >= 2,
           parts[index - 1] == "library", parts[index - 2] == "user" {
            let requested = index + 1 < parts.count ? parts[index + 1].lowercased() : FavoritesType.albums.rawValue
            guard let type = FavoritesType(rawValue: requested) else {
                throw QobuzError.message("Неизвестный раздел избранного Qobuz. Поддерживаются альбомы, треки, исполнители и лейблы.")
            }
            self.kind = .favorites
            self.id = type.rawValue
            return
        }
        guard let index = parts.firstIndex(where: { Kind(rawValue: $0) != nil || $0 == "interpreter" }),
              index + 1 < parts.count, let kind = Kind(rawValue: parts[index] == "interpreter" ? "artist" : parts[index]),
              let id = parts.last, !id.isEmpty,
              id.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else {
            throw QobuzError.message("Не удалось определить тип и ID в ссылке Qobuz.")
        }
        self.kind = kind
        self.id = id
    }

    public var favoritesType: FavoritesType? {
        kind == .favorites ? FavoritesType(rawValue: id) : nil
    }
}

public enum FavoritesType: String, CaseIterable, Identifiable, Codable, Sendable {
    case albums, tracks, artists, labels
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .albums: "Альбомы"
        case .tracks: "Треки"
        case .artists: "Исполнители"
        case .labels: "Лейблы"
        }
    }
}

public struct Person: Codable, Identifiable, Hashable, Sendable {
    public let id: QobuzID?
    public let name: String?
    public let image: Cover?
}

public struct Cover: Codable, Hashable, Sendable {
    public let large: String?
    public let small: String?
    public let thumbnail: String?
    public var url: URL? { (large ?? small ?? thumbnail).flatMap(URL.init(string:)) }
}

public struct ItemPage<T: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    public let items: [T]
    public let total: Int?
    public let offset: Int?
    public let limit: Int?
}

public struct Album: Codable, Identifiable, Hashable, Sendable {
    public let id: QobuzID
    public let title: String
    public let version: String?
    public let artist: Person?
    public let image: Cover?
    public let tracks_count: Int?
    public let media_count: Int?
    public let release_date_original: String?
    public let genre: Person?
    public let label: Person?
    public let copyright: String?
    public let upc: String?
    public let release_type: String?
    public let goodies: [Goodie]?
    public let tracks: ItemPage<Track>?
    public var displayTitle: String { versionedTitle(title, version) }

    func withoutTrackList() -> Album {
        Album(id: id, title: title, version: version, artist: artist, image: image,
              tracks_count: tracks_count, media_count: media_count, release_date_original: release_date_original,
              genre: genre, label: label, copyright: copyright, upc: upc, release_type: release_type,
              goodies: goodies, tracks: nil)
    }
}

public struct Track: Codable, Identifiable, Hashable, Sendable {
    public let id: QobuzID
    public let title: String
    public let version: String?
    public let performer: Person?
    public let composer: Person?
    public let album: Album?
    public let track_number: Int?
    public let media_number: Int?
    public let duration: Int?
    public let streamable: Bool?
    public let isrc: String?
    public let copyright: String?
    public let performers: String?
    public let parental_warning: Bool?
    public var displayTitle: String { versionedTitle(title, version) }
    public var artistName: String { performer?.name ?? album?.artist?.name ?? "Unknown Artist" }
}

public struct Goodie: Codable, Hashable, Sendable {
    public let name: String?
    public let description: String?
    public let url: URL?
    public let file_format_id: Int?
}

public struct Playlist: Codable, Identifiable, Hashable, Sendable {
    public let id: QobuzID
    public let name: String
    public let tracks_count: Int?
    public let tracks: ItemPage<Track>?
}

public enum CatalogSearchType: String, CaseIterable, Identifiable, Codable, Sendable {
    case albums, tracks, playlists, artists, labels
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .albums: "Альбомы"
        case .tracks: "Треки"
        case .playlists: "Плейлисты"
        case .artists: "Исполнители"
        case .labels: "Лейблы"
        }
    }
}

public struct SearchResults: Codable, Sendable {
    public let albums: ItemPage<Album>?
    public let tracks: ItemPage<Track>?
    public let playlists: ItemPage<Playlist>?
    public let artists: ItemPage<Person>?
    public let labels: ItemPage<Person>?

    public var isEmpty: Bool {
        CatalogSearchType.allCases.allSatisfy { pagination(for: $0).count == 0 }
    }

    public func pagination(for type: CatalogSearchType) -> (count: Int, total: Int) {
        switch type {
        case .albums: (albums?.items.count ?? 0, albums?.total ?? 0)
        case .tracks: (tracks?.items.count ?? 0, tracks?.total ?? 0)
        case .playlists: (playlists?.items.count ?? 0, playlists?.total ?? 0)
        case .artists: (artists?.items.count ?? 0, artists?.total ?? 0)
        case .labels: (labels?.items.count ?? 0, labels?.total ?? 0)
        }
    }

    public func canLoadMore(_ type: CatalogSearchType) -> Bool {
        let page = pagination(for: type)
        return page.count > 0 && page.count < page.total
    }

    public func merging(_ other: SearchResults) -> SearchResults {
        SearchResults(albums: albums?.merged(with: other.albums) ?? other.albums,
                      tracks: tracks?.merged(with: other.tracks) ?? other.tracks,
                      playlists: playlists?.merged(with: other.playlists) ?? other.playlists,
                      artists: artists?.merged(with: other.artists) ?? other.artists,
                      labels: labels?.merged(with: other.labels) ?? other.labels)
    }
}

public enum SearchSort: String, CaseIterable, Identifiable, Codable, Sendable {
    case name, releaseDate
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .name: "По алфавиту"
        case .releaseDate: "По дате релиза"
        }
    }
}

extension SearchResults {
    public func sorted(by sort: SearchSort, ascending: Bool = true) -> SearchResults {
        func ordered<T>(_ page: ItemPage<T>?, title: (T) -> String, date: (T) -> String?) -> ItemPage<T>? {
            guard let page else { return nil }
            let items = page.items.sorted { lhs, rhs in
                let comparison: ComparisonResult
                if sort == .releaseDate {
                    let left = date(lhs) ?? ""
                    let right = date(rhs) ?? ""
                    if !left.isEmpty, !right.isEmpty, left != right {
                        comparison = left.localizedStandardCompare(right)
                    } else {
                        comparison = title(lhs).localizedStandardCompare(title(rhs))
                    }
                } else {
                    comparison = title(lhs).localizedStandardCompare(title(rhs))
                }
                if comparison == .orderedSame {
                    return title(lhs).localizedStandardCompare(title(rhs)) == .orderedAscending
                }
                return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
            }
            return ItemPage(items: items, total: page.total, offset: page.offset, limit: page.limit)
        }
        return SearchResults(
            albums: ordered(albums, title: { $0.displayTitle }, date: { $0.release_date_original }),
            tracks: ordered(tracks, title: { $0.displayTitle }, date: { $0.album?.release_date_original }),
            playlists: ordered(playlists, title: { $0.name }, date: { _ in nil }),
            artists: ordered(artists, title: { $0.name ?? "" }, date: { _ in nil }),
            labels: ordered(labels, title: { $0.name ?? "" }, date: { _ in nil })
        )
    }
}

public struct Favorites: Codable, Sendable {
    public let albums: ItemPage<Album>?
    public let tracks: ItemPage<Track>?
    public let artists: ItemPage<Person>?
    public let labels: ItemPage<Person>?

    public init(albums: ItemPage<Album>? = nil, tracks: ItemPage<Track>? = nil,
                artists: ItemPage<Person>? = nil, labels: ItemPage<Person>? = nil) {
        self.albums = albums
        self.tracks = tracks
        self.artists = artists
        self.labels = labels
    }

    public func pagination(for type: FavoritesType) -> (count: Int, total: Int) {
        switch type {
        case .albums: (albums?.items.count ?? 0, albums?.total ?? 0)
        case .tracks: (tracks?.items.count ?? 0, tracks?.total ?? 0)
        case .artists: (artists?.items.count ?? 0, artists?.total ?? 0)
        case .labels: (labels?.items.count ?? 0, labels?.total ?? 0)
        }
    }

    public func canLoadMore(_ type: FavoritesType) -> Bool {
        let page = pagination(for: type)
        return page.count > 0 && page.count < page.total
    }

    public func merging(_ other: Favorites) -> Favorites {
        Favorites(albums: albums?.merged(with: other.albums) ?? other.albums,
                  tracks: tracks?.merged(with: other.tracks) ?? other.tracks,
                  artists: artists?.merged(with: other.artists) ?? other.artists,
                  labels: labels?.merged(with: other.labels) ?? other.labels)
    }
}

extension ItemPage {
    func merged(with other: ItemPage<T>?) -> ItemPage<T> {
        guard let other else { return self }
        var seen = Set<T>()
        let combined = (items + other.items).filter { seen.insert($0).inserted }
        return ItemPage(items: combined, total: other.total ?? total, offset: offset, limit: other.limit ?? limit)
    }
}

public struct ResolvedTrack: Codable, Hashable, Sendable {
    public let track: Track
    public let album: Album?
    public let playlist: String?
    public let playlistID: String?
    public let position: Int?
    public let discTrackTotal: Int?
    public init(track: Track, album: Album? = nil, playlist: String? = nil, playlistID: String? = nil, position: Int? = nil, discTrackTotal: Int? = nil) {
        self.track = track
        self.album = album ?? track.album
        self.playlist = playlist
        self.playlistID = playlistID
        self.position = position
        self.discTrackTotal = discTrackTotal
    }

    private enum CodingKeys: String, CodingKey { case track, album, playlist, playlistID, position, discTrackTotal }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let track = try container.decode(Track.self, forKey: .track)
        let album = try container.decodeIfPresent(Album.self, forKey: .album)
        self.init(track: track, album: album,
                  playlist: try container.decodeIfPresent(String.self, forKey: .playlist),
                  playlistID: try container.decodeIfPresent(String.self, forKey: .playlistID),
                  position: try container.decodeIfPresent(Int.self, forKey: .position),
                  discTrackTotal: try container.decodeIfPresent(Int.self, forKey: .discTrackTotal))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(track, forKey: .track)
        if let album { try container.encode(album.withoutTrackList(), forKey: .album) }
        try container.encodeIfPresent(playlist, forKey: .playlist)
        try container.encodeIfPresent(playlistID, forKey: .playlistID)
        try container.encodeIfPresent(position, forKey: .position)
        try container.encodeIfPresent(discTrackTotal, forKey: .discTrackTotal)
    }
}

public struct Credentials: Codable, Sendable {
    public var appID: String
    public var secrets: [String]
    public var token: String
    public var userID: String
    public var displayName: String
    public init(appID: String, secrets: [String], token: String, userID: String = "", displayName: String = "Qobuz") {
        self.appID = appID
        self.secrets = secrets
        self.token = token
        self.userID = userID
        self.displayName = displayName
    }
}

public enum QobuzError: Error, LocalizedError, Sendable {
    case message(String)
    case http(Int, String)
    case legacyEndpoint
    case previewOnly
    public var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .http(let code, let message): "Qobuz: HTTP \(code). \(message)"
        case .legacyEndpoint:
            "Qobuz отключил track/getFileUrl (HTTP 410). Загрузка через API исходного проекта недоступна. Требуется отдельная поддержка нового протокола Qobuz."
        case .previewOnly:
            "Qobuz вернул только превью. Проверьте подписку, доступность релиза и права аккаунта. Превью не сохранено как полный трек."
        }
    }
}

func versionedTitle(_ title: String, _ version: String?) -> String {
    guard let version, !version.isEmpty else { return title }
    return "\(title) (\(version))"
}

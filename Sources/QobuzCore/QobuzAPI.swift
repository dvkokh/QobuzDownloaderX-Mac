import CryptoKit
import Foundation

public struct QobuzAPI: Sendable {
    private struct Failure: Decodable { let message: String?; let status: String? }
    public let credentials: Credentials
    let session: URLSession
    let baseURL: URL

    public init(credentials: Credentials, session: URLSession = .shared,
                baseURL: URL = URL(string: "https://www.qobuz.com/api.json/0.2/")!) {
        self.credentials = credentials
        self.session = session
        self.baseURL = baseURL
    }

    public static func login(email: String, password: String, token: String,
                             appID: String, secret: String, session: URLSession = .shared) async throws -> Credentials {
        guard !token.isEmpty || (!email.isEmpty && !password.isEmpty) else {
            throw QobuzError.message("Откройте страницу входа Qobuz или укажите непустой токен.")
        }
        let application: (String, [String])
        if appID.isEmpty {
            application = try await WebPlayerCredentials.discover(session: session)
        } else {
            guard !secret.isEmpty else { throw QobuzError.message("Укажите App Secret вместе с App ID.") }
            application = (appID, [secret])
        }
        let api = QobuzAPI(credentials: Credentials(appID: application.0, secrets: application.1, token: token), session: session)
        struct User: Decodable {
            let id: QobuzID
            let display_name: String?
            let login: String?
        }
        var result = api.credentials
        if token.isEmpty {
            struct Login: Decodable { let user_auth_token: String; let user: User }
            let response: Login = try await api.request("user/login", parameters: ["email": email, "password": password], post: true)
            result.token = response.user_auth_token
            result.userID = response.user.id.value
            result.displayName = response.user.display_name ?? response.user.login ?? "Qobuz"
        } else {
            let user: User = try await api.request("user/get", parameters: [:])
            result.userID = user.id.value
            result.displayName = user.display_name ?? user.login ?? "Qobuz"
        }
        return result
    }

    public func search(_ query: String, offset: Int = 0, limit: Int = 30, type: String? = nil) async throws -> SearchResults {
        var parameters = ["query": query, "limit": String(limit), "offset": String(offset)]
        if let type { parameters["type"] = type }
        return try await request("catalog/search", parameters: parameters)
    }

    /// Account library favorites. Qobuz can require a signed request for this
    /// endpoint, so every configured secret is tried before an unsigned fallback.
    public func favorites(_ type: FavoritesType, offset: Int = 0, limit: Int = 100) async throws -> Favorites {
        var parameters = ["type": type.rawValue, "limit": String(limit), "offset": String(offset)]
        if !credentials.userID.isEmpty { parameters["user_id"] = credentials.userID }
        return try await signedRequest("favorite/getUserFavorites", parameters: parameters)
    }

    public func resolveFavorites(_ type: FavoritesType) async throws -> [ResolvedTrack] {
        switch type {
        case .albums:
            var ids: [String] = []
            var offset = 0
            repeat {
                try Task.checkCancellation()
                let page = try await favorites(.albums, offset: offset)
                let items = page.albums?.items ?? []
                guard !items.isEmpty else { break }
                ids += items.map(\.id.value)
                offset += items.count
                if offset >= (page.albums?.total ?? offset) { break }
            } while true
            return try await resolveAlbums(ids)
        case .tracks:
            var result: [ResolvedTrack] = []
            var offset = 0
            repeat {
                try Task.checkCancellation()
                let page = try await favorites(.tracks, offset: offset)
                let items = page.tracks?.items ?? []
                guard !items.isEmpty else { break }
                result += items.map { ResolvedTrack(track: $0) }
                offset += items.count
                if offset >= (page.tracks?.total ?? offset) { break }
            } while true
            return result
        case .artists, .labels:
            var links: [QobuzLink] = []
            var offset = 0
            repeat {
                try Task.checkCancellation()
                let page = try await favorites(type, offset: offset)
                let items = type == .artists ? (page.artists?.items ?? []) : (page.labels?.items ?? [])
                guard !items.isEmpty else { break }
                links += items.compactMap { person in
                    person.id.flatMap { try? QobuzLink("https://play.qobuz.com/\(type == .artists ? "artist" : "label")/\($0)") }
                }
                offset += items.count
                let total = type == .artists ? (page.artists?.total ?? offset) : (page.labels?.total ?? offset)
                if offset >= total { break }
            } while true
            var albumIDs: [String] = []
            for link in links {
                var releaseOffset = 0
                repeat {
                    try Task.checkCancellation()
                    let page = try await releases(for: link, offset: releaseOffset)
                    let albums = page.albums.items
                    guard !albums.isEmpty else { break }
                    albumIDs += albums.map(\.id.value)
                    releaseOffset += albums.count
                    if releaseOffset >= (page.albums.total ?? releaseOffset) { break }
                } while true
            }
            return try await resolveAlbums(albumIDs)
        }
    }

    public struct ReleasePage: Sendable {
        public let name: String
        public let albums: ItemPage<Album>
    }

    public func releases(for link: QobuzLink, offset: Int = 0, limit: Int = 100) async throws -> ReleasePage {
        guard link.kind == .artist || link.kind == .label else {
            throw QobuzError.message("Предпросмотр релизов доступен только для исполнителя или лейбла.")
        }
        struct Releases: Decodable { let name: String?; let albums: ItemPage<Album>? }
        let endpoint = link.kind == .artist ? "artist/get" : "label/get"
        let idKey = link.kind == .artist ? "artist_id" : "label_id"
        let page: Releases = try await request(endpoint, parameters: [
            idKey: link.id, "extra": "albums", "limit": String(limit), "offset": String(offset)
        ])
        return ReleasePage(name: page.name ?? (link.kind == .artist ? "Исполнитель" : "Лейбл"),
                           albums: page.albums ?? ItemPage(items: [], total: 0, offset: offset, limit: limit))
    }

    public func resolveAlbums(_ ids: [String], maxConcurrent: Int = 4) async throws -> [ResolvedTrack] {
        var seen = Set<String>()
        let unique = ids.filter { seen.insert($0).inserted }
        return try await withThrowingTaskGroup(of: (Int, [ResolvedTrack]).self) { group in
            var next = 0
            var loaded: [(Int, [ResolvedTrack])] = []
            func enqueue(_ index: Int) {
                group.addTask {
                    let tracks = try? await self.resolveAlbum(unique[index])
                    return (index, tracks ?? [])
                }
            }
            for _ in 0..<min(max(1, maxConcurrent), unique.count) {
                enqueue(next); next += 1
            }
            while let result = try await group.next() {
                try Task.checkCancellation()
                loaded.append(result)
                if next < unique.count { enqueue(next); next += 1 }
            }
            return loaded.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
    }

    public func resolve(_ link: QobuzLink) async throws -> [ResolvedTrack] {
        switch link.kind {
        case .track:
            let track: Track = try await request("track/get", parameters: ["track_id": link.id])
            return [ResolvedTrack(track: track)]
        case .album: return try await resolveAlbum(link.id)
        case .playlist:
            var result: [ResolvedTrack] = []
            var offset = 0
            repeat {
                try Task.checkCancellation()
                let playlist: Playlist = try await request("playlist/get", parameters: [
                    "playlist_id": link.id, "extra": "tracks", "limit": "100", "offset": String(offset)
                ])
                let items = playlist.tracks?.items ?? []
                result += items.enumerated().map { ResolvedTrack(track: $0.element, playlist: playlist.name, playlistID: link.id, position: offset + $0.offset + 1) }
                offset += items.count
                if items.isEmpty || offset >= (playlist.tracks?.total ?? playlist.tracks_count ?? offset) { break }
            } while true
            return result
        case .favorites:
            guard let type = link.favoritesType else {
                throw QobuzError.message("Не удалось определить раздел избранного Qobuz.")
            }
            return try await resolveFavorites(type)
        case .artist, .label:
            var albums: [Album] = []
            var offset = 0
            var total = Int.max
            repeat {
                try Task.checkCancellation()
                let page = try await releases(for: link, offset: offset)
                total = page.albums.total ?? (offset + page.albums.items.count)
                guard !page.albums.items.isEmpty else { break }
                albums += page.albums.items
                offset += page.albums.items.count
            } while offset < total
            return try await resolveAlbums(albums.map(\.id.value))
        }
    }

    private func resolveAlbum(_ id: String) async throws -> [ResolvedTrack] {
        var result: [ResolvedTrack] = []
        var offset = 0
        repeat {
            try Task.checkCancellation()
            let album: Album = try await request("album/get", parameters: ["album_id": id, "limit": "100", "offset": String(offset)])
            let items = album.tracks?.items ?? []
            result += items.map { ResolvedTrack(track: $0, album: album) }
            offset += items.count
            if items.isEmpty || offset >= (album.tracks?.total ?? album.tracks_count ?? offset) { break }
        } while true
        let discCounts = Dictionary(grouping: result, by: { $0.track.media_number ?? 1 }).mapValues(\.count)
        return result.map { ResolvedTrack(track: $0.track, album: $0.album, discTrackTotal: discCounts[$0.track.media_number ?? 1]) }
    }

    public struct Stream: Decodable, Sendable {
        public let url: URL?
        public let format_id: Int?
        public let sample: Bool?
        public let file_type: String?
        public let duration: Double?
    }

    public func stream(for trackID: String, quality: AudioQuality) async throws -> Stream {
        guard !credentials.secrets.isEmpty else { throw QobuzError.message("Не найден App Secret.") }
        for (index, secret) in credentials.secrets.enumerated() {
            let timestamp = String(Int(Date().timeIntervalSince1970))
            do {
                let result: Stream = try await request("track/getFileUrl", parameters: [
                    "track_id": trackID, "format_id": quality.rawValue, "intent": "stream", "request_ts": timestamp,
                    "request_sig": Self.signature(trackID: trackID, formatID: quality.rawValue, timestamp: timestamp, secret: secret)
                ])
                guard result.sample != true, result.file_type != "sample", result.file_type != "preview" else { throw QobuzError.previewOnly }
                guard let url = result.url, url.scheme == "https" else {
                    throw QobuzError.message("Qobuz не вернул HTTPS-ссылку на полный аудиофайл.")
                }
                return result
            } catch QobuzError.http(let code, let message) where code == 400 && index < credentials.secrets.count - 1 && message.lowercased().contains("signature") {
                continue
            }
        }
        throw QobuzError.message("Не удалось подписать запрос Qobuz.")
    }

    public static func signature(trackID: String, formatID: String, timestamp: String, secret: String) -> String {
        let text = "trackgetFileUrlformat_id\(formatID)intentstreamtrack_id\(trackID)\(timestamp)\(secret)"
        return Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func favoritesSignature(timestamp: String, secret: String) -> String {
        let text = "favoritegetUserFavorites\(timestamp)\(secret)"
        return Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func signedRequest<T: Decodable>(_ path: String, parameters: [String: String]) async throws -> T {
        guard !credentials.secrets.isEmpty else { return try await request(path, parameters: parameters) }
        var signatureFailure: QobuzError?
        for secret in credentials.secrets {
            var signed = parameters
            let timestamp = String(Int(Date().timeIntervalSince1970))
            signed["request_ts"] = timestamp
            signed["request_sig"] = Self.favoritesSignature(timestamp: timestamp, secret: secret)
            do {
                return try await request(path, parameters: signed)
            } catch QobuzError.http(let code, let message)
                        where code == 400 && message.lowercased().contains("signature") {
                signatureFailure = .http(code, message)
            }
        }
        do { return try await request(path, parameters: parameters) }
        catch { throw signatureFailure ?? error }
    }

    func request<T: Decodable>(_ path: String, parameters: [String: String], post: Bool = false, headers: [String: String] = [:]) async throws -> T {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        let items = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request: URLRequest
        if post {
            request = URLRequest(url: components.url!)
            request.httpMethod = "POST"
            components.queryItems = items
            // Form encoding must escape literal '+' in email addresses and passwords.
            request.httpBody = Data((components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        } else {
            components.queryItems = items
            request = URLRequest(url: components.url!)
        }
        request.timeoutInterval = 45
        request.setValue(credentials.appID, forHTTPHeaderField: "X-App-Id")
        if !credentials.token.isEmpty {
            let delegated = credentials.token.hasPrefix("eyJ") && credentials.token.split(separator: ".").count == 3
            request.setValue(delegated ? "Bearer \(credentials.token)" : credentials.token,
                             forHTTPHeaderField: delegated ? "Authorization" : "X-User-Auth-Token")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var networkAttempts = 0
        var serverAttempts = 0
        while true {
            try Task.checkCancellation()
            let data: Data
            let http: HTTPURLResponse
            do {
                let (body, response) = try await session.data(for: request)
                try Task.checkCancellation()
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw QobuzError.message("Некорректный ответ Qobuz.")
                }
                data = body
                http = httpResponse
            } catch let error as URLError where networkAttempts < 2 && Self.retryableNetworkCodes.contains(error.code) {
                networkAttempts += 1
                try await Task.sleep(for: .seconds(Double(networkAttempts)))
                continue
            }
            if http.statusCode == 410 && path == "track/getFileUrl" { throw QobuzError.legacyEndpoint }
            if serverAttempts < 3, [429, 502, 503, 504].contains(http.statusCode) {
                serverAttempts += 1
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                let backoff = 0.5 * pow(2, Double(serverAttempts - 1))
                let delay = min(15, max(0.2, retryAfter ?? backoff))
                try await Task.sleep(for: .seconds(delay))
                continue
            }
            let failure = try? JSONDecoder().decode(Failure.self, from: data)
            guard (200..<300).contains(http.statusCode), failure?.status != "error" else {
                // Only the API's error message is surfaced. Request URLs, tokens and passwords are never logged.
                throw QobuzError.http(http.statusCode, "\(path): \(failure?.message ?? "Запрос не выполнен.")")
            }
            do { return try JSONDecoder().decode(T.self, from: data) }
            catch { throw QobuzError.message("Формат ответа Qobuz изменился (\(path)).") }
        }
    }

    static let retryableNetworkCodes: Set<URLError.Code> = [
        .timedOut, .networkConnectionLost, .cannotConnectToHost
    ]
}

public enum WebPlayerCredentials {
    public static func discover(session: URLSession = .shared) async throws -> (String, [String]) {
        let root = URL(string: "https://play.qobuz.com")!
        let (html, response) = try await session.data(from: root.appendingPathComponent("login"))
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let page = String(data: html, encoding: .utf8),
              let path = matches(#"[\"']([^\"']*/resources/[^\"']*/bundle\.js)[\"']"#, in: page).first?.first,
              let url = URL(string: path, relativeTo: root)?.absoluteURL,
              url.scheme == "https", url.host == root.host else { throw discoveryError }
        let (data, bundleResponse) = try await session.data(from: url)
        guard (bundleResponse as? HTTPURLResponse)?.statusCode == 200,
              let bundle = String(data: data, encoding: .utf8) else { throw discoveryError }
        return try parse(bundle)
    }

    public static func parse(_ bundle: String) throws -> (String, [String]) {
        guard let id = matches(#"production\s*:\s*\{\s*api\s*:\s*\{\s*appId\s*:\s*\"([0-9]+)\""#, in: bundle).first?.first
                ?? matches(#"appId\s*:\s*\"([0-9]+)\""#, in: bundle).first?.first else { throw discoveryError }
        let seeds = matches(#"\.initialSeed\(\"([^\"]+)\",\s*window\.utimezone\.([A-Za-z]+)\)"#, in: bundle)
        var secrets: [String] = []
        // Berlin is the production timezone in the upstream client. Keep other candidates for signature rotation.
        for seed in seeds.sorted(by: { ($0[1].lowercased() == "berlin" ? 0 : 1) < ($1[1].lowercased() == "berlin" ? 0 : 1) }) {
            let city = NSRegularExpression.escapedPattern(for: seed[1].prefix(1).uppercased() + seed[1].dropFirst())
            let pattern = #"name:\"[^\"]*"# + city + #"\",info:\"([^\"]+)\",extras:\"([^\"]+)\""#
            guard let parts = matches(pattern, in: bundle).first else { continue }
            let encoded = seed[0] + parts[0] + parts[1]
            guard encoded.count > 44, let data = Data(base64Encoded: String(encoded.dropLast(44))),
                  let secret = String(data: data, encoding: .utf8), !secret.isEmpty else { continue }
            if !secrets.contains(secret) { secrets.append(secret) }
        }
        guard !secrets.isEmpty else { throw discoveryError }
        return (id, secrets)
    }

    static var discoveryError: QobuzError {
        .message("Не удалось определить параметры веб-плеера Qobuz. Укажите App ID и App Secret в дополнительных настройках входа.")
    }
    static func matches(_ pattern: String, in string: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: string, range: NSRange(string.startIndex..., in: string)).map { match in
            (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: string).map { String(string[$0]) } }
        }
    }
}

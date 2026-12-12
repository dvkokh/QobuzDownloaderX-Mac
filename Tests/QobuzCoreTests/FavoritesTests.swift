import Foundation
import Testing
@testable import QobuzCore

struct FavoritesTests {
    @Test func favoritesLinksAreParsedWithTypeAndDefault() throws {
        let cases: [(String, FavoritesType)] = [
            ("https://play.qobuz.com/user/library/favorites/albums", .albums),
            ("https://play.qobuz.com/user/library/favorites/tracks", .tracks),
            ("https://play.qobuz.com/user/library/favorites/artists", .artists),
            ("https://play.qobuz.com/user/library/favorites/labels", .labels),
            ("https://play.qobuz.com/user/library/favorites", .albums),
            ("play.qobuz.com/user/library/favorites/tracks?utm_source=share", .tracks)
        ]
        for (value, type) in cases {
            let link = try QobuzLink(value)
            #expect(link.kind == .favorites)
            #expect(link.favoritesType == type)
        }
        #expect(throws: (any Error).self) { try QobuzLink("https://play.qobuz.com/user/library/favorites/playlists") }
        #expect(throws: (any Error).self) { try QobuzLink("https://qobuz.com.evil.test/user/library/favorites/albums") }
    }

    @Test func favoritesRequestsAreSignedAndPaginated() async throws {
        let secret = "test-secret"
        let fixture = MockHTTP { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            let values = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            #expect(values["type"] == "albums")
            #expect(values["request_ts"] != nil)
            #expect(values["request_sig"] == QobuzAPI.favoritesSignature(timestamp: values["request_ts"]!, secret: secret))
            let offset = Int(values["offset"] ?? "0")!
            let items: [[String: Any]] = offset == 0
                ? [["id": "a1", "title": "One"], ["id": "a2", "title": "Two"]]
                : [["id": "a3", "title": "Three"]]
            return (200, try JSONSerialization.data(withJSONObject: [
                "albums": ["total": 3, "offset": offset, "limit": 2, "items": items]
            ]))
        }
        defer { fixture.close() }
        let first = try await fixture.api.favorites(.albums)
        #expect(first.pagination(for: .albums).count == 2)
        #expect(first.canLoadMore(.albums))
        let second = try await fixture.api.favorites(.albums, offset: 2)
        let merged = first.merging(second)
        #expect(merged.albums?.items.map(\.id.value) == ["a1", "a2", "a3"])
        #expect(!merged.canLoadMore(.albums))
    }

    @Test func favoritesFallBackToUnsignedRequestsWhenSignatureIsRejected() async throws {
        let counter = RequestCounter()
        let fixture = MockHTTP { request in
            _ = counter.next()
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            if query.contains(where: { $0.name == "request_sig" }) {
                return (400, Data(#"{"status":"error","message":"Invalid signature"}"#.utf8))
            }
            return (200, Data(#"{"tracks":{"total":0,"items":[]}}"#.utf8))
        }
        defer { fixture.close() }
        let favorites = try await fixture.api.favorites(.tracks)
        #expect(favorites.tracks?.items.isEmpty == true)
        #expect(counter.value == 2)
    }

    @Test func resolveFavoriteAlbumsAndTracks() async throws {
        let fixture = MockHTTP { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            let values = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            switch request.url!.path {
            case let path where path.hasSuffix("favorite/getUserFavorites"):
                if values["type"] == "albums" {
                    return (200, Data(#"{"albums":{"total":1,"items":[{"id":"alb-1","title":"Album"}]}}"#.utf8))
                }
                #expect(values["type"] == "tracks")
                return (200, Data(#"{"tracks":{"total":1,"items":[{"id":7,"title":"Favorite","track_number":3,"album":{"id":"alb-2","title":"Album Two","artist":{"name":"Artist"}}}]}}"#.utf8))
            case let path where path.hasSuffix("album/get"):
                #expect(values["album_id"] == "alb-1")
                return (200, Data(#"{"id":"alb-1","title":"Album","tracks_count":1,"tracks":{"total":1,"items":[{"id":11,"title":"Track","track_number":1}]}}"#.utf8))
            default:
                Issue.record("Unexpected request path \(request.url!.path)")
                return (404, Data())
            }
        }
        defer { fixture.close() }
        let albums = try await fixture.api.resolveFavorites(.albums)
        #expect(albums.count == 1)
        #expect(albums.first?.track.id.value == "11")
        #expect(albums.first?.album?.id.value == "alb-1")
        let tracks = try await fixture.api.resolveFavorites(.tracks)
        #expect(tracks.count == 1)
        #expect(tracks.first?.track.id.value == "7")
        #expect(tracks.first?.album?.displayTitle == "Album Two")
    }

    @Test func favoritesLinkResolvesThroughTheSharedResolver() async throws {
        let fixture = MockHTTP { request in
            switch request.url!.path {
            case let path where path.hasSuffix("favorite/getUserFavorites"):
                return (200, Data(#"{"tracks":{"total":1,"items":[{"id":7,"title":"Favorite"}]}}"#.utf8))
            default:
                return (404, Data())
            }
        }
        defer { fixture.close() }
        let tracks = try await fixture.api.resolve(QobuzLink("https://play.qobuz.com/user/library/favorites/tracks"))
        #expect(tracks.map(\.track.id.value) == ["7"])
    }

    @Test func favoritesSignatureMatchesKnownVector() {
        #expect(QobuzAPI.favoritesSignature(timestamp: "1700000000", secret: "test-secret") == "5eb43d8c284d1608e7a27fc9236812d1")
    }

    private final class RequestCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = 0
        func next() -> Int { lock.withLock { stored += 1; return stored } }
        var value: Int { lock.withLock { stored } }
    }
}

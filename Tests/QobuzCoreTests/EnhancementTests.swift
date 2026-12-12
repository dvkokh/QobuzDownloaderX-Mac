import Foundation
import Testing
@testable import QobuzCore
@testable import QobuzDownloaderXMac

struct EnhancementTests {
    @Test func rateLimitedRequestIsRetried() async throws {
        let counter = Counter()
        let fixture = MockHTTP(headers: ["Retry-After": "0"]) { _ in
            let attempt = counter.next()
            if attempt < 3 { return (429, Data(#"{"status":"error","message":"Too Many Requests"}"#.utf8)) }
            return (200, Data(#"{"albums":{"total":0,"items":[]}}"#.utf8))
        }
        defer { fixture.close() }
        let result = try await fixture.api.search("test")
        #expect(result.albums?.items.isEmpty == true)
        #expect(counter.value == 3)
    }

    @Test func persistentServerErrorIsThrownAfterRetries() async throws {
        let counter = Counter()
        let fixture = MockHTTP { _ in
            _ = counter.next()
            return (503, Data(#"{"message":"Unavailable"}"#.utf8))
        }
        defer { fixture.close() }
        do {
            _ = try await fixture.api.search("test")
            Issue.record("Expected HTTP 503")
        } catch QobuzError.http(let code, _) {
            #expect(code == 503)
            #expect(counter.value == 4)
        }
    }

    @Test func skippedTrackStillFetchesMissingCoverAndGoodies() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 0, 0, 0, 0])
        let pdf = Data("%PDF-1.4\nsynthetic".utf8)
        let requestedAudio = Counter()
        let fixture = MockHTTP { request in
            switch request.url!.path {
            case "/cover.jpg": return (200, jpeg)
            case "/booklet.pdf": return (200, pdf)
            default:
                _ = requestedAudio.next()
                return (500, Data())
            }
        }
        defer { fixture.close() }
        let json = #"{"id":1,"title":"Track","track_number":1,"album":{"id":"alb","title":"Album","artist":{"name":"Artist"},"tracks_count":1,"media_count":1,"image":{"large":"https://HOST/cover.jpg"},"goodies":[{"name":"Booklet","url":"https://HOST/booklet.pdf"}]}}"#
            .replacingOccurrences(of: "HOST", with: fixture.host)
        let item = ResolvedTrack(track: try JSONDecoder().decode(Track.self, from: Data(json.utf8)))
        let root = folder.appendingPathComponent("downloads")
        var options = DownloadOptions()
        options.streamProtocol = .legacy
        options.saveGoodies = true
        let existing = FileNaming.destination(for: item, root: root, quality: .cd, options: options)
        try FileManager.default.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: existing)

        let downloader = TrackDownloader(api: fixture.api, session: fixture.session)
        let result = try await downloader.download(item, root: root, quality: .cd, skipExisting: true, saveCover: true, options: options) { _ in }
        guard case .skipped(let skipped) = result else { Issue.record("Expected skipped result"); return }
        #expect(skipped == existing)
        let cover = existing.deletingLastPathComponent().appendingPathComponent("cover.jpg")
        let booklet = existing.deletingLastPathComponent().appendingPathComponent("1 - Booklet.pdf")
        #expect(try Data(contentsOf: cover) == jpeg)
        #expect(try Data(contentsOf: booklet) == pdf)
        #expect(requestedAudio.value == 0)
    }

    @Test func searchPaginationAndArtistLabelSectionsMerge() async throws {
        let fixture = MockHTTP { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            let offset = Int(query.first { $0.name == "offset" }!.value!)!
            let type = query.first { $0.name == "type" }?.value
            if offset == 0 {
                return (200, Data(#"{"albums":{"total":3,"items":[{"id":"a1","title":"One"},{"id":"a2","title":"Two"}]},"artists":{"total":1,"items":[{"id":10,"name":"Artist"}]},"labels":{"total":1,"items":[{"id":20,"name":"Label"}]}}"#.utf8))
            }
            #expect(type == "albums")
            return (200, Data(#"{"albums":{"total":3,"items":[{"id":"a2","title":"Two"},{"id":"a3","title":"Three"}]}}"#.utf8))
        }
        defer { fixture.close() }
        let first = try await fixture.api.search("query")
        #expect(first.canLoadMore(.albums))
        #expect(!first.canLoadMore(.artists))
        #expect(!first.isEmpty)
        let second = try await fixture.api.search("query", offset: 2, limit: 30, type: "albums")
        let merged = first.merging(second)
        #expect(merged.albums?.items.map(\.id.value) == ["a1", "a2", "a3"])
        #expect(!merged.canLoadMore(.albums))
        #expect(merged.artists?.items.first?.name == "Artist")
        #expect(merged.labels?.items.first?.name == "Label")
    }

    @Test func resolvedTrackPersistenceOmitsAlbumTrackList() throws {
        let tracks = (1...5).map { ["id": $0, "title": "T\($0)"] as [String: Any] }
        let albumData = try JSONSerialization.data(withJSONObject: [
            "id": "album-1", "title": "Album", "tracks_count": 5, "tracks": ["total": 5, "items": tracks]
        ])
        let album = try JSONDecoder().decode(Album.self, from: albumData)
        let track = try JSONDecoder().decode(Track.self, from: Data(#"{"id":9,"title":"T1","track_number":1}"#.utf8))
        let item = ResolvedTrack(track: track, album: album)
        let data = try JSONEncoder().encode([DownloadJob(item: item)])
        let restored = try JSONDecoder().decode([DownloadJob].self, from: data)
        #expect(restored.count == 1)
        #expect(restored[0].item.album?.id.value == "album-1")
        #expect(restored[0].item.album?.tracks == nil)
        #expect(restored[0].item.track.id.value == "9")
        #expect(restored[0].status == .waiting)
    }

    @Test func queueGroupsAlbumsOnlyWhenThreeOrMoreTracksPresent() throws {
        func job(_ id: Int, album: String?, playlist: String? = nil) throws -> DownloadJob {
            let albumJSON = album.map { ",\"album\":{\"id\":\"\($0)\",\"title\":\"\($0)\",\"artist\":{\"name\":\"A\"}}" } ?? ""
            let json = "{\"id\":\(id),\"title\":\"T\(id)\",\"track_number\":\(id)\(albumJSON)}"
            let track = try JSONDecoder().decode(Track.self, from: Data(json.utf8))
            return DownloadJob(item: ResolvedTrack(track: track, playlist: playlist, playlistID: playlist == nil ? nil : "p1", position: id))
        }
        let jobs = [
            try job(1, album: "single-album"),
            try job(2, album: nil),
            try job(3, album: "big-album"),
            try job(4, album: "pair-album"),
            try job(5, album: "big-album"),
            try job(6, album: "pair-album"),
            try job(7, album: "big-album"),
            try job(8, album: "pl-album", playlist: "Mix"),
            try job(9, album: "pl-album", playlist: "Mix"),
            try job(10, album: "pl-album", playlist: "Mix")
        ]
        let entries = QueueEntry.build(from: jobs)
        #expect(entries.count == 8)
        guard case .single(let first) = entries[0], case .single = entries[1],
              case .album(let group) = entries[2], case .single = entries[3],
              case .single = entries[4], case .single = entries[5], case .single = entries[6],
              case .single = entries[7] else {
            Issue.record("Unexpected grouping layout")
            return
        }
        #expect(first.id == jobs[0].id)
        #expect(group.id == "big-album")
        #expect(group.jobs.map(\.item.track.id.value) == ["3", "5", "7"])
        #expect(entries.filter { if case .single = $0 { true } else { false } }.count == 7)
    }

    @Test func schemelessLinksAndBrowserURLAreAccepted() throws {
        let link = try QobuzLink("open.qobuz.com/album/abc123")
        #expect(link.kind == .album)
        #expect(link.id == "abc123")
        #expect(throws: (any Error).self) { try QobuzLink("qobuz.com.evil.test/album/abc123") }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = 0
        func next() -> Int { lock.withLock { stored += 1; return stored } }
        var value: Int { lock.withLock { stored } }
    }
}

import Foundation
import Testing
@testable import QobuzCore

struct CoreTests {
    @Test
    func testPlayerStoreAndShareLinks() throws {
        let links = [
            "https://play.qobuz.com/album/abc123?utm_source=share",
            "https://open.qobuz.com/album/abc123",
            "https://www.qobuz.com/gb-en/album/album-title/abc123/"
        ]
        for value in links {
            let link = try QobuzLink(value)
            #expect(link.kind == .album)
            #expect(link.id == "abc123")
        }
        #expect(try QobuzLink("https://www.qobuz.com/fr-fr/interpreter/name/123").kind == .artist)
        #expect(try QobuzLink("https://play.qobuz.com/track/123").id == "123")
        #expect(try QobuzLink("https://open.qobuz.com/playlist/456").kind == .playlist)
        for value in ["https://qobuz.com.evil.test/album/id", "file:///album/id", "https://qobuz.com/album/", "https://qobuz.com/album/%2E%2E", "https://qobuz.com@evil.test/album/id"] {
            #expect(throws: (any Error).self) { try QobuzLink(value) }
        }
    }

    @Test
    func testFilenamesStayInsideDestinationAndWithinByteLimit() {
        for value in ["../../etc/passwd", "/", "..", "\u{0}\n", String(repeating: "я", count: 300)] {
            let component = FileNaming.component(value)
            #expect(!(component.contains("/")))
            #expect(!(component.contains("\u{0}")))
            #expect(!(component.hasPrefix(".")))
            #expect(!(component.isEmpty))
            #expect(component.utf8.count <= 160)
        }
    }

    @Test
    func testIdenticalPlaylistNamesHaveSeparateFolders() throws {
        let item = try testTrack()
        let first = ResolvedTrack(track: item.track, playlist: String(repeating: "Mix", count: 100), playlistID: "1", position: 1)
        let second = ResolvedTrack(track: item.track, playlist: first.playlist, playlistID: "2", position: 1)
        let root = URL(fileURLWithPath: "/tmp/downloads")
        let a = FileNaming.destination(for: first, root: root, quality: .cd)
        let b = FileNaming.destination(for: second, root: root, quality: .cd)
        #expect(a != b)
        #expect(a.deletingLastPathComponent().lastPathComponent.hasSuffix(" [1]"))
        #expect(a.deletingLastPathComponent().lastPathComponent.utf8.count <= 255)
    }

    @Test
    func testWebPlayerDiscoveryWithSyntheticCredentials() throws {
        let fake = "synthetic-test-secret-only"
        let encoded = Data(fake.utf8).base64EncodedString() + String(repeating: "A", count: 44)
        let seed = String(encoded.prefix(8))
        let info = String(encoded.dropFirst(8).prefix(8))
        let extras = String(encoded.dropFirst(16))
        let bundle = "production:{api:{appId:\"123456789\",appSecret:\"unused\"}};x.initialSeed(\"\(seed)\",window.utimezone.berlin);{name:\"Europe/Berlin\",info:\"\(info)\",extras:\"\(extras)\"}"
        let parsed = try WebPlayerCredentials.parse(bundle)
        #expect(parsed.0 == "123456789")
        #expect(parsed.1 == [fake])
        #expect(throws: (any Error).self) { try WebPlayerCredentials.parse("unrecognized bundle") }
    }

    @Test
    func testSigningMatchesKnownMD5Vector() {
        // Independently calculated with Python hashlib, using synthetic credentials.
        #expect(QobuzAPI.signature(trackID: "123", formatID: "27", timestamp: "1700000000", secret: "test-secret") == "5576ee9d34aab150a054bfdf0216b852")
    }

    @Test
    func testAlbumPaginationPreservesParentMetadataAndNumericIDs() async throws {
        let fixture = MockHTTP { request in
            #expect(request.value(forHTTPHeaderField: "X-App-Id") == "test-app")
            #expect(request.value(forHTTPHeaderField: "X-User-Auth-Token") == "test-token")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            let offset = Int(query.first { $0.name == "offset" }!.value!)!
            #expect([0, 100].contains(offset))
            let numbers = offset == 0 ? Array(1...100) : [101]
            let tracks: [[String: Any]] = numbers.map { ["id": $0, "title": "Track \($0)", "track_number": $0] }
            return (200, try JSONSerialization.data(withJSONObject: [
                "id": "album-id", "title": "Album", "artist": ["name": "Artist"],
                "tracks_count": 101, "tracks": ["total": 101, "items": tracks]
            ]))
        }
        defer { fixture.close() }
        let tracks = try await fixture.api.resolve(QobuzLink("https://play.qobuz.com/album/album-id"))
        #expect(tracks.count == 101)
        #expect(tracks.last?.track.id.value == "101")
        #expect(tracks.last?.album?.artist?.name == "Artist")
    }

    @Test
    func testPlaylistPaginationPreservesDuplicateTracksAndOrder() async throws {
        let fixture = MockHTTP { request in
            let offset = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "offset" }!.value!
            return (200, Data("{\"id\":42,\"name\":\"Mix\",\"tracks_count\":2,\"tracks\":{\"total\":2,\"items\":[{\"id\":7,\"title\":\"Repeated \(offset)\"}]}}".utf8))
        }
        defer { fixture.close() }
        let tracks = try await fixture.api.resolve(QobuzLink("https://play.qobuz.com/playlist/42"))
        #expect(tracks.count == 2)
        #expect(tracks.map(\.position) == [1, 2])
        #expect(tracks.map(\.playlist) == ["Mix", "Mix"])
    }

    @Test
    func test410IsReportedAsDeprecatedEndpoint() async throws {
        let fixture = MockHTTP { _ in (410, Data("{\"message\":\"Gone\"}".utf8)) }
        defer { fixture.close() }
        do {
            _ = try await fixture.api.stream(for: "1", quality: .cd)
            Issue.record("Expected deprecated endpoint error")
        } catch QobuzError.legacyEndpoint {} catch { Issue.record("Unexpected error: \(error)") }
    }

    @Test
    func testPreviewIsRejected() async throws {
        let fixture = MockHTTP { _ in (200, Data("{\"url\":\"https://audio.example/preview.flac\",\"sample\":true}".utf8)) }
        defer { fixture.close() }
        do {
            _ = try await fixture.api.stream(for: "1", quality: .cd)
            Issue.record("Preview must not be accepted")
        } catch QobuzError.previewOnly {} catch { Issue.record("Unexpected error: \(error)") }
    }

    @Test
    func testAuthenticationFailurePreservesHTTPCode() async throws {
        let fixture = MockHTTP { _ in (401, Data("{\"status\":\"error\",\"message\":\"Expired token\"}".utf8)) }
        defer { fixture.close() }
        do {
            _ = try await fixture.api.search("test")
            Issue.record("Expected authentication error")
        } catch QobuzError.http(let code, let message) {
            #expect(code == 401)
            #expect(message == "catalog/search: Expired token")
        }
    }

    @Test
    func testPasswordIsPostedAndPlusSignsAreEscaped() async throws {
        let fixture = MockHTTP(host: "www.qobuz.com") { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.query == nil)
            let body: Data
            if let data = request.httpBody { body = data }
            else if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = stream.read(&buffer, maxLength: buffer.count)
                body = Data(buffer.prefix(max(0, count)))
            } else { body = Data() }
            let text = String(decoding: body, as: UTF8.self)
            #expect(text.contains("email=a%2Bb@example.com"))
            #expect(text.contains("password=x%2By%26z"))
            return (200, Data("{\"user_auth_token\":\"new-token\",\"user\":{\"id\":42,\"display_name\":\"Test\"}}".utf8))
        }
        defer { fixture.close() }
        let credentials = try await QobuzAPI.login(email: "a+b@example.com", password: "x+y&z", token: "", appID: "test", secret: "fake", session: fixture.session)
        #expect(credentials.token == "new-token")
        #expect(credentials.userID == "42")
    }

    @Test
    func testTruncatedFLACIsRejectedAndStagingFileIsRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("broken.flac")
        let output = folder.appendingPathComponent("out.flac")
        try Data([0x66, 0x4c, 0x61, 0x43, 0x80, 0, 0, 34, 0]).write(to: input)
        #expect(throws: (any Error).self) { try AudioTagger.write(source: input, destination: output, tags: AudioTags(testTrack()), cover: nil) }
        #expect(!(FileManager.default.fileExists(atPath: output.path)))
        var emptyFLAC = Data("fLaC".utf8)
        emptyFLAC.append(contentsOf: [0x80, 0, 0, 34])
        emptyFLAC.append(Data(repeating: 0, count: 34))
        try emptyFLAC.write(to: input)
        #expect(throws: (any Error).self) { try AudioTagger.write(source: input, destination: output, tags: AudioTags(testTrack()), cover: nil) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/ffmpeg"), "Install FFmpeg for audio validation"))
    func testFLACAndMP3TagsPreserveDecodedAudio() throws {
        let ffmpeg = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        let ffprobe = URL(fileURLWithPath: "/opt/homebrew/bin/ffprobe")
        guard FileManager.default.isExecutableFile(atPath: ffmpeg.path), FileManager.default.isExecutableFile(atPath: ffprobe.path) else {
            Issue.record("FFprobe is required for audio validation")
            return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let coverURL = folder.appendingPathComponent("cover.jpg")
        _ = try run(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "color=c=teal:s=32x32", "-frames:v", "1", coverURL.path])
        let cover = try Data(contentsOf: coverURL)
        for (ext, codec) in [("flac", "flac"), ("mp3", "libmp3lame")] {
            let input = folder.appendingPathComponent("input.\(ext)")
            let output = folder.appendingPathComponent("output.\(ext)")
            let retagged = folder.appendingPathComponent("retagged.\(ext)")
            _ = try run(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-c:a", codec, "-metadata", "title=Old title", input.path])
            try AudioTagger.write(source: input, destination: output, tags: AudioTags(testTrack()), cover: cover)
            try AudioTagger.write(source: output, destination: retagged, tags: AudioTags(testTrack()), cover: cover)
            func pcmHash(_ url: URL) throws -> Data {
                try run(ffmpeg, ["-v", "error", "-i", url.path, "-map", "0:a:0", "-f", "hash", "-hash", "sha256", "-"])
            }
            let originalHash = try pcmHash(input)
            let taggedHash = try pcmHash(output)
            let retaggedHash = try pcmHash(retagged)
            #expect(originalHash == taggedHash, "Audio changed during \(ext) tagging")
            #expect(taggedHash == retaggedHash, "Audio changed during \(ext) retagging")
            let info = try run(ffprobe, ["-v", "error", "-show_format", "-show_streams", "-of", "json", retagged.path])
            let json = try #require(JSONSerialization.jsonObject(with: info) as? [String: Any])
            let format = try #require(json["format"] as? [String: Any])
            let tags = try #require(format["tags"] as? [String: String]).reduce(into: [String: String]()) { $0[$1.key.lowercased()] = $1.value }
            #expect(tags["title"] == "Тестовая песня")
            #expect(tags["artist"] == "Исполнитель")
            #expect(tags["album"] == "Альбом")
            #expect(tags["isrc"] ?? tags["tsrc"] == "TEST00000001")
            let streams = try #require(json["streams"] as? [[String: Any]])
            #expect(streams.contains { ($0["codec_type"] as? String) == "video" }, "Embedded artwork missing for \(ext)")
        }
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/ffmpeg"), "Install FFmpeg for download validation"))
    func testDownloadPipelineSkipAndAtomicOverwrite() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("fixture.flac")
        let ffmpeg = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        _ = try run(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-c:a", "flac", input.path])
        let bytes = try Data(contentsOf: input)
        let fixture = MockHTTP { request in
            if request.url!.path.hasSuffix("session/start") { return (404, Data("{}".utf8)) }
            if request.url!.path.hasSuffix("track/getFileUrl") {
                return (200, Data("{\"url\":\"https://\(request.url!.host!)/audio.flac\",\"format_id\":6,\"sample\":false}".utf8))
            }
            return (200, bytes)
        }
        defer { fixture.close() }
        let downloader = TrackDownloader(api: fixture.api, session: fixture.session)
        let root = folder.appendingPathComponent("downloads")
        let item = try testTrack()
        let first = try await downloader.download(item, root: root, quality: .cd, skipExisting: true, saveCover: false) { _ in }
        guard case .saved(let file) = first else { Issue.record("Expected a saved file"); return }
        #expect(FileManager.default.fileExists(atPath: file.path))
        let second = try await downloader.download(item, root: root, quality: .cd, skipExisting: true, saveCover: false) { _ in }
        guard case .skipped(let skipped) = second else { Issue.record("Expected existing file to be skipped"); return }
        #expect(skipped == file)
        let third = try await downloader.download(item, root: root, quality: .cd, skipExisting: false, saveCover: false) { _ in }
        guard case .saved(let replaced) = third else { Issue.record("Expected atomic overwrite"); return }
        #expect(replaced == file)
        let originalHash = try run(ffmpeg, ["-v", "error", "-i", input.path, "-f", "hash", "-hash", "sha256", "-"])
        let savedHash = try run(ffmpeg, ["-v", "error", "-i", file.path, "-f", "hash", "-hash", "sha256", "-"])
        #expect(originalHash == savedHash)
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.allObjects as! [URL]
        #expect(!files.contains { $0.pathExtension == "partial" })
    }

    private func testTrack() throws -> ResolvedTrack {
        let json = #"{"id":1,"title":"Тестовая песня","track_number":1,"media_number":1,"isrc":"TEST00000001","performer":{"name":"Исполнитель"},"album":{"id":"a","title":"Альбом","artist":{"name":"Исполнитель"},"tracks_count":1,"media_count":1,"release_date_original":"2024-01-01"}}"#
        return ResolvedTrack(track: try JSONDecoder().decode(Track.self, from: Data(json.utf8)))
    }
    private func run(_ executable: URL, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw QobuzError.message(String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        }
        return result
    }
}

typealias HTTPHandler = @Sendable (URLRequest) throws -> (Int, Data)

final class HandlerStore: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: HTTPHandler] = [:]
    private var extraHeaders: [String: [String: String]] = [:]
    func set(_ host: String, _ handler: HTTPHandler?) { lock.withLock { handlers[host] = handler } }
    func get(_ host: String) -> HTTPHandler? { lock.withLock { handlers[host] } }
    func setHeaders(_ host: String, _ headers: [String: String]) { lock.withLock { extraHeaders[host] = headers } }
    func headers(_ host: String) -> [String: String] { lock.withLock { extraHeaders[host] ?? [:] } }
}

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    static let handlers = HandlerStore()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        DispatchQueue.global().async {
            do {
                guard let url = self.request.url, let handler = Self.handlers.get(url.host ?? "") else { throw URLError(.badURL) }
                let (code, data) = try handler(self.request)
                let headers = ["Content-Type": "application/json"].merging(Self.handlers.headers(url.host ?? "")) { _, new in new }
                let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            } catch { self.client?.urlProtocol(self, didFailWithError: error) }
        }
    }
    override func stopLoading() {}
}

final class MockHTTP {
    let host: String
    let secret: String
    let session: URLSession
    var api: QobuzAPI {
        QobuzAPI(credentials: Credentials(appID: "test-app", secrets: [secret], token: "test-token"), session: session,
                 baseURL: URL(string: "https://\(host)/api.json/0.2/")!)
    }
    init(host: String = "\(UUID().uuidString).example", secret: String = "test-secret", headers: [String: String] = [:], handler: @escaping HTTPHandler) {
        self.host = host.lowercased()
        self.secret = secret
        MockURLProtocol.handlers.set(self.host, handler)
        MockURLProtocol.handlers.setHeaders(self.host, headers)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        session = URLSession(configuration: configuration)
    }
    func close() {
        session.invalidateAndCancel()
        MockURLProtocol.handlers.set(host, nil)
    }
}

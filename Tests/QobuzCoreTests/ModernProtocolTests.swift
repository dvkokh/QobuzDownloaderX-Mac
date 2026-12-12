import Foundation
import Testing
@testable import QobuzCore

struct ModernProtocolTests {
    private let secret = "00112233445566778899aabbccddeeff" // Synthetic test key; not a Qobuz credential.

    @Test func signingVectorsUseSortedParametersAndLowercaseMethod() {
        #expect(ModernStreamClient.signature(method: "session/start", parameters: ["profile": "qbz-1"], timestamp: "1700000000", secret: "test-secret") == "bd3e9ecdcd1b4c164e6c9e596d620770")
        #expect(ModernStreamClient.signature(method: "file/url", parameters: ["track_id": "123", "intent": "stream", "format_id": "27"], timestamp: "1700000000", secret: "test-secret") == "86c163b43b84d2db990a5fd4eb8c843b")
    }

    @Test func keyDerivationMatchesIndependentHMACVector() throws {
        let derived = try StreamCrypto.sessionKey(infos: "c2FsdA.aW5mbw", secret: secret)
        #expect(derived.hex == "f3bffb5e28f39824e93e9f7459af0453")
        #expect(throws: (any Error).self) { try StreamCrypto.sessionKey(infos: "bad", secret: secret) }
        #expect(throws: (any Error).self) { try StreamCrypto.sessionKey(infos: "c2FsdA.aW5mbw", secret: "not-hex") }
    }

    @Test func cbcUnwrapMatchesNISTVectorAndRejectsBadPadding() throws {
        let key = Data(hex: "2b7e151628aed2a6abf7158809cf4f3c")
        let iv = Data(hex: "000102030405060708090a0b0c0d0e0f")
        let cipher = Data(hex: "7649abac8119b246cee98e9b12e9197d")
        let wrapped = "qbz-1.\(cipher.base64URL).\(iv.base64URL)"
        #expect(try StreamCrypto.contentKey(wrapped: wrapped, sessionKey: key).hex == "6bc1bee22e409f96e93d7e117393172a")
        let bad = Data(repeating: 0, count: 32)
        #expect(throws: (any Error).self) { try StreamCrypto.contentKey(wrapped: "qbz-1.\(bad.base64URL).\(iv.base64URL)", sessionKey: key) }
        #expect(throws: (any Error).self) { try StreamCrypto.contentKey(wrapped: "unknown.a.b", sessionKey: key) }
    }

    @Test func cryptoEntryBoundsAndMalformedBoxesAreRejected() throws {
        let key = Data(repeating: 7, count: 16)
        let clear = Data(repeating: 12, count: 128)
        let segment = try TestSegments.audio(clear, key: key, sequence: 1)
        #expect(try CMAF.audio(segment, key: key) == clear)
        #expect(throws: (any Error).self) { try CMAF.audio(Data(segment.dropLast()), key: key) }
        #expect(throws: (any Error).self) { try CMAF.audio(segment, key: nil) }
        for bytes: [UInt8] in [[], [0, 0, 0, 7, 117, 117, 105, 100], [255, 255, 255, 255, 109, 100, 97, 116]] {
            #expect(throws: (any Error).self) { try CMAF.initialization(Data(bytes)) }
        }
    }

    @Test func playbackSessionIsReusedAndSessionHeaderIsSent() async throws {
        let counter = RequestCounter()
        let fixture = MockHTTP(secret: secret) { request in
            if request.url!.path.hasSuffix("session/start") {
                counter.increment()
                #expect(request.httpMethod == "POST")
                return (200, try JSONSerialization.data(withJSONObject: ["session_id": "session-test", "expires_at": Date().timeIntervalSince1970 + 3600, "infos": "c2FsdA.aW5mbw"]))
            }
            #expect(request.value(forHTTPHeaderField: "X-Session-Id") == "session-test")
            #expect(request.value(forHTTPHeaderField: "X-User-Auth-Token") == "test-token")
            return (200, Data(#"{"url_template":"https://audio.example/$SEGMENT$","format_id":6,"file_type":"full","n_segments":2}"#.utf8))
        }
        defer { fixture.close() }
        let client = ModernStreamClient(api: fixture.api)
        _ = try await client.descriptor(trackID: "1", quality: .cd)
        _ = try await client.descriptor(trackID: "2", quality: .cd)
        #expect(counter.value == 1)
    }

    @Test func expiredPlaybackSessionIsReplacedOnce() async throws {
        let counter = RequestCounter()
        let fixture = MockHTTP(secret: secret) { request in
            if request.url!.path.hasSuffix("session/start") {
                counter.increment()
                return (200, try JSONSerialization.data(withJSONObject: ["session_id": "session-\(counter.value)", "expires_at": Date().timeIntervalSince1970 + 3600, "infos": "c2FsdA.aW5mbw"]))
            }
            if request.value(forHTTPHeaderField: "X-Session-Id") == "session-1" {
                return (403, Data(#"{"message":"Session expired"}"#.utf8))
            }
            return (200, Data(#"{"url_template":"https://audio.example/$SEGMENT$","file_type":"full","format_id":6}"#.utf8))
        }
        defer { fixture.close() }
        let result = try await ModernStreamClient(api: fixture.api).descriptor(trackID: "1", quality: .cd)
        #expect(result.session.session_id == "session-2")
        #expect(counter.value == 2)
    }

    @Test func modernPreviewIsRejectedBeforeSegmentDownload() async throws {
        let fixture = MockHTTP(secret: secret) { request in
            if request.url!.path.hasSuffix("session/start") {
                return (200, try JSONSerialization.data(withJSONObject: ["session_id": "s", "expires_at": Date().timeIntervalSince1970 + 100]))
            }
            return (200, Data(#"{"file_type":"sample","sample":true,"format_id":6}"#.utf8))
        }
        defer { fixture.close() }
        do {
            _ = try await ModernStreamClient(api: fixture.api).descriptor(trackID: "1", quality: .cd)
            Issue.record("Preview accepted")
        } catch QobuzError.previewOnly {}
    }

    @Test func delegatedTokensUseBearerHeader() async throws {
        let fixture = MockHTTP { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer eyJtest.payload.signature")
            #expect(request.value(forHTTPHeaderField: "X-User-Auth-Token") == nil)
            return (200, Data(#"{"albums":{"items":[]}}"#.utf8))
        }
        defer { fixture.close() }
        let api = QobuzAPI(credentials: Credentials(appID: "test", secrets: [], token: "eyJtest.payload.signature"), session: fixture.session,
                           baseURL: URL(string: "https://\(fixture.host)/")!)
        _ = try await api.search("test")
    }

    @Test func browserSessionIsAcceptedOnlyFromThePlayerOrigin() {
        #expect(BrowserSession(localUser: #"{"id":42,"token":"test-session"}"#)?.userID == "42")
        #expect(BrowserSession(localUser: #"{"id":"43","user_auth_token":"test-session"}"#)?.userID == "43")
        // The player entity keeps the token beside the user fields, while other
        // builds wrap the user in "infos" or "user".
        #expect(BrowserSession(localUser: #"{"infos":{"id":44,"login":"user"},"token":"test-session"}"#)?.userID == "44")
        #expect(BrowserSession(localUser: #"{"user":{"id":45},"token":"test-session"}"#)?.userID == "45")
        #expect(BrowserSession(localUser: #"{"id":0,"token":"test-session"}"#) == nil)
        #expect(BrowserSession(localUser: #"{"id":42,"token":""}"#) == nil)
        #expect(BrowserSession(localUser: #"{"id":42}"#) == nil)
        let nested = try? JSONSerialization.data(withJSONObject: #"{"id":46,"token":"test-session"}"#, options: [.fragmentsAllowed])
        if let nested, let text = String(data: nested, encoding: .utf8) {
            #expect(BrowserSession(localUser: text)?.userID == "46")
        }
        #expect(BrowserSession.acceptsOrigin(URL(string: "https://play.qobuz.com/discover")))
        for value in ["https://play.qobuz.com.evil.example", "http://play.qobuz.com", "https://www.qobuz.com", "https://play.qobuz.com:444"] {
            #expect(!BrowserSession.acceptsOrigin(URL(string: value)))
        }
    }

    @Test func templateValidationRejectsEscapesAndUnknownTokens() throws {
        for value in ["../{album}", "/{album}", "{artist}/../{album}", "{unsupported}", "a//b", ""] {
            #expect(throws: (any Error).self) { try NameTemplate.validate(value, folder: true) }
        }
        for template in DownloadOptions.folderPresets { try NameTemplate.validate(template, folder: true) }
        for template in DownloadOptions.filePresets { try NameTemplate.validate(template, folder: false) }
        let item = try testTrack()
        let rendered = NameTemplate.render("{artist}/{album}/{track:02} - {title}", item: item, quality: .cd)
        #expect(rendered.hasSuffix("01 - Synthetic"))
        #expect(!rendered.contains("../"))
    }

    @Test func selectedTagsAndPerformersAreApplied() throws {
        let json = #"{"id":1,"title":"Track","performers":"Alice, MainArtist - Bob, FeaturedArtist - Cara, Producer - Dan, Composer","track_number":2,"parental_warning":true,"album":{"id":"a","title":"Album","artist":{"name":"Alice"},"release_date_original":"2024-01-02"}}"#
        let item = ResolvedTrack(track: try JSONDecoder().decode(Track.self, from: Data(json.utf8)))
        var options = TagOptions()
        options.enabled = [.artist, .producer, .comment, .explicit]
        options.comment = "My comment"
        options.mergePerformers = true
        let tags = AudioTags(item, options: options).comments
        #expect(tags.contains { $0 == ("ARTIST", "Alice & Bob") })
        #expect(tags.contains { $0 == ("PRODUCER", "Cara") })
        #expect(tags.contains { $0 == ("COMMENT", "My comment") })
        #expect(!tags.contains { $0.0 == "TITLE" || $0.0 == "COMPOSER" })
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/ffmpeg"), "Install FFmpeg for CMAF round-trip validation"), arguments: ["flac", "mp3"])
    func encryptedSegmentsReconstructIdenticalAudioAndCleanTemporaryFiles(format: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.\(format)")
        _ = try runFFmpeg(["-f", "lavfi", "-i", "sine=frequency=997:duration=1", "-c:a", format == "mp3" ? "libmp3lame" : "flac", source.path])
        let bytes = try Data(contentsOf: source)
        let parts = format == "flac" ? try TestSegments.splitFLAC(bytes) : try TestSegments.splitMP3(bytes)
        let half = parts.audio.count / 2
        let chunks = [Data(parts.audio.prefix(half)), Data(parts.audio.dropFirst(half))]
        let contentKey = Data(repeating: 0x37, count: 16)
        let sessionKey = try StreamCrypto.sessionKey(infos: "c2FsdA.aW5mbw", secret: secret)
        let iv = Data(repeating: 0x12, count: 16)
        let wrapped = try StreamCrypto.cbc(contentKey, key: sessionKey, iv: iv, encrypt: true)
        let initialization = TestSegments.initialization(header: parts.header, sizes: chunks.map(\.count))
        let segments = try chunks.enumerated().map { try TestSegments.audio($0.element, key: contentKey, sequence: $0.offset + 1) }
        let counter = RequestCounter()
        let fixture = MockHTTP(secret: secret) { request in
            let path = request.url!.path
            if path.hasSuffix("session/start") {
                counter.increment()
                return (200, try JSONSerialization.data(withJSONObject: ["session_id": "s", "expires_at": Date().timeIntervalSince1970 + 3600, "infos": "c2FsdA.aW5mbw"]))
            }
            if path.hasSuffix("file/url") {
                return (200, try JSONSerialization.data(withJSONObject: ["url_template": "https://\(request.url!.host!)/segment/$SEGMENT$", "format_id": format == "mp3" ? 5 : 6,
                    "file_type": "full", "n_segments": 3, "key": "qbz-1.\(wrapped.base64URL).\(iv.base64URL)"]))
            }
            if path == "/segment/0" { return (200, initialization) }
            if path == "/segment/1" { return (200, segments[0]) }
            if path == "/segment/2" { return (200, segments[1]) }
            Issue.record("Unexpected request path")
            return (404, Data())
        }
        defer { fixture.close() }
        let downloader = TrackDownloader(api: fixture.api, session: fixture.session)
        var options = DownloadOptions(); options.streamProtocol = .modern
        let root = directory.appendingPathComponent("downloads")
        let result = try await downloader.download(testTrack(), root: root, quality: format == "mp3" ? .mp3 : .cd, skipExisting: false, saveCover: false, options: options) { _ in }
        guard case .saved(let output) = result else { Issue.record("No final output"); return }
        let before = try runFFmpeg(["-i", source.path, "-map", "0:a", "-f", "hash", "-hash", "sha256", "-"])
        let after = try runFFmpeg(["-i", output.path, "-map", "0:a", "-f", "hash", "-hash", "sha256", "-"])
        #expect(before == after)
        #expect(counter.value == 1)
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.allObjects as! [URL]
        #expect(!files.contains { $0.pathExtension.contains("partial") })
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/ffmpeg"), "Install FFmpeg for parallel segment validation"))
    func parallelSegmentsAreFetchedConcurrentlyAndWrittenInOrder() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.flac")
        _ = try runFFmpeg(["-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-c:a", "flac", source.path])
        let bytes = try Data(contentsOf: source)
        let parts = try TestSegments.splitFLAC(bytes)
        let chunkSize = max(1, parts.audio.count / 6)
        var collected: [Data] = []
        var cursor = 0
        while cursor < parts.audio.count {
            let end = min(parts.audio.count, cursor + chunkSize)
            collected.append(Data(parts.audio[cursor..<end]))
            cursor = end
        }
        let chunks = collected
        let contentKey = Data(repeating: 0x21, count: 16)
        let sessionKey = try StreamCrypto.sessionKey(infos: "c2FsdA.aW5mbw", secret: secret)
        let iv = Data(repeating: 0x09, count: 16)
        let wrapped = try StreamCrypto.cbc(contentKey, key: sessionKey, iv: iv, encrypt: true)
        let initialization = TestSegments.initialization(header: parts.header, sizes: chunks.map(\.count))
        let segments = try chunks.enumerated().map { try TestSegments.audio($0.element, key: contentKey, sequence: $0.offset + 1) }
        let probe = ConcurrencyProbe()
        let fixture = MockHTTP(secret: secret) { request in
            let path = request.url!.path
            if path.hasSuffix("session/start") {
                return (200, try JSONSerialization.data(withJSONObject: ["session_id": "s", "expires_at": Date().timeIntervalSince1970 + 3600, "infos": "c2FsdA.aW5mbw"]))
            }
            if path.hasSuffix("file/url") {
                return (200, try JSONSerialization.data(withJSONObject: ["url_template": "https://\(request.url!.host!)/segment/$SEGMENT$", "format_id": 6,
                    "file_type": "full", "n_segments": chunks.count + 1, "key": "qbz-1.\(wrapped.base64URL).\(iv.base64URL)"]))
            }
            if path == "/segment/0" { return (200, initialization) }
            if let index = Int(path.replacingOccurrences(of: "/segment/", with: "")), index >= 1, index <= segments.count {
                probe.enter(index)
                Thread.sleep(forTimeInterval: 0.08)
                defer { probe.leave() }
                return (200, segments[index - 1])
            }
            return (404, Data())
        }
        defer { fixture.close() }
        let downloader = TrackDownloader(api: fixture.api, session: fixture.session)
        var options = DownloadOptions(); options.streamProtocol = .modern
        let recorder = ProgressRecorder()
        let result = try await downloader.download(testTrack(), root: directory.appendingPathComponent("out"), quality: .cd, skipExisting: false, saveCover: false, options: options) { info in
            recorder.record(info)
        }
        guard case .saved(let output) = result else { Issue.record("Expected saved output"); return }
        #expect(probe.maxActive >= 2)
        #expect(recorder.fractions == recorder.fractions.sorted())
        #expect(recorder.sawSpeed)
        let before = try runFFmpeg(["-i", source.path, "-map", "0:a", "-f", "hash", "-hash", "sha256", "-"])
        let after = try runFFmpeg(["-i", output.path, "-map", "0:a", "-f", "hash", "-hash", "sha256", "-"])
        #expect(before == after)
    }

    @Test func unavailableTracksCreateMarkersWithoutNetworkRequests() async throws {
        let fixture = MockHTTP { _ in Issue.record("Unavailable track requested over network"); return (500, Data()) }
        defer { fixture.close() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let track = try testTrack(streamable: false)
        let result = try await TrackDownloader(api: fixture.api, session: fixture.session).download(track, root: directory, quality: .cd, skipExisting: true, saveCover: false) { _ in }
        guard case .missing(let marker) = result else { Issue.record("Missing marker expected"); return }
        #expect(marker.pathExtension == "missing")
        #expect(try String(contentsOf: marker, encoding: .utf8).contains("недоступен"))
    }

    private func testTrack(streamable: Bool = true) throws -> ResolvedTrack {
        let data = Data("{\"id\":1,\"title\":\"Synthetic\",\"track_number\":1,\"streamable\":\(streamable),\"album\":{\"id\":\"test-album\",\"title\":\"Test Album\",\"artist\":{\"name\":\"Test Artist\"}}}".utf8)
        return ResolvedTrack(track: try JSONDecoder().decode(Track.self, from: data))
    }
    private func runFFmpeg(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        process.arguments = ["-v", "error"] + arguments
        let output = Pipe(); let errors = Pipe()
        process.standardOutput = output; process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw QobuzError.message(String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)) }
        return data
    }
}

private enum TestSegments {
    static func splitMP3(_ data: Data) throws -> (header: Data, audio: Data) {
        guard data.starts(with: Data("ID3".utf8)), data.count >= 10 else { throw CMAF.invalid }
        let size = data[6..<10].reduce(0) { ($0 << 7) | Int($1) } + 10
        guard size < data.count else { throw CMAF.invalid }
        return (Data(data.prefix(size)), Data(data.dropFirst(size)))
    }
    static func splitFLAC(_ data: Data) throws -> (header: Data, audio: Data) {
        var cursor = ByteCursor(data)
        _ = try cursor.take(4)
        while true {
            let last = try cursor.integer(1)
            _ = try cursor.take(Int(cursor.integer(3)))
            if last & 0x80 != 0 { break }
        }
        return (Data(data.prefix(cursor.offset)), Data(data.dropFirst(cursor.offset)))
    }
    static func box(_ type: String, _ payload: Data) -> Data {
        var result = Data(); result.appendBE(UInt32(payload.count + 8)); result.append(Data(type.utf8)); result.append(payload); return result
    }
    static func initialization(header: Data, sizes: [Int]) -> Data {
        var payload = Data(repeating: 0, count: 26)
        payload.appendInteger(header.count, bytes: 2); payload.append(header)
        payload.append(0); payload.appendInteger(sizes.count, bytes: 2)
        for size in sizes { payload.appendBE(UInt32(size)); payload.appendBE(0) }
        return box("uuid", CMAF.initializationUUID + payload)
    }
    static func audio(_ clear: Data, key: Data, sequence: Int) throws -> Data {
        let first = clear.count / 2
        let trailing = min(8, clear.count / 8)
        let second = clear.count - first - trailing
        let nonce = Data(repeating: UInt8(sequence), count: 8)
        var payload = Data(repeating: 0, count: 4)
        payload.appendInteger(24 + 12 + 32 + 8, bytes: 4)
        payload.append(8); payload.appendInteger(2, bytes: 3)
        payload.appendInteger(first, bytes: 4); payload.appendInteger(0, bytes: 2); payload.appendInteger(1, bytes: 2); payload.append(nonce)
        payload.appendInteger(second, bytes: 4); payload.appendInteger(0, bytes: 2); payload.appendInteger(0, bytes: 2); payload.append(Data(repeating: 0, count: 8))
        let encrypted = try StreamCrypto.ctr(Data(clear.prefix(first)), key: key, iv: nonce)
        return box("styp", Data()) + box("uuid", CMAF.audioUUID + payload) + box("mdat", encrypted + clear.dropFirst(first))
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double] = []
    private var speedSeen = false
    func record(_ info: TransferProgress) {
        lock.withLock {
            stored.append(info.fraction)
            if (info.bytesPerSecond ?? 0) > 0 { speedSeen = true }
        }
    }
    var fractions: [Double] { lock.withLock { stored } }
    var sawSpeed: Bool { lock.withLock { speedSeen } }
}

private final class ConcurrencyProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var peak = 0
    func enter(_ index: Int) { lock.withLock { active += 1; peak = max(peak, active) } }
    func leave() { lock.withLock { active -= 1 } }
    var maxActive: Int { lock.withLock { peak } }
}

private final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock(); private var stored = 0
    func increment() { lock.withLock { stored += 1 } }
    var value: Int { lock.withLock { stored } }
}

private extension Data {
    init(hex: String) {
        self.init()
        let chars = Array(hex)
        for index in stride(from: 0, to: chars.count, by: 2) { append(UInt8(String(chars[index...index + 1]), radix: 16)!) }
    }
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    mutating func appendInteger(_ value: Int, bytes: Int) {
        for index in (0..<bytes).reversed() { append(UInt8((value >> (index * 8)) & 255)) }
    }
}

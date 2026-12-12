import CryptoKit
import Foundation

public enum StreamProtocol: String, CaseIterable, Identifiable, Codable, Sendable {
    case automatic, modern, legacy
    public var id: String { rawValue }
    public var title: String {
        switch self { case .automatic: "Автоматически"; case .modern: "Новый API (CMAF)"; case .legacy: "Старый API (прямой файл)" }
    }
}

actor ModernStreamClient {
    struct PlaybackSession: Decodable, Sendable {
        let session_id: String
        let expires_at: Double
        let infos: String?
    }
    struct Manifest: Decodable, Sendable {
        let url: URL?
        let url_template: String?
        let n_segments: Int?
        let key: String?
        let file_type: String?
        let sample: Bool?
        let format_id: Int?
        let duration: Double?
        let n_samples: UInt64?
    }
    struct Descriptor: Sendable { let manifest: Manifest; let secret: String; let session: PlaybackSession }
    let api: QobuzAPI
    var active: (PlaybackSession, String)?
    init(api: QobuzAPI) { self.api = api }

    static func signature(method: String, parameters: [String: String], timestamp: String, secret: String) -> String {
        let pairs = parameters.sorted { $0.key < $1.key }.map { $0.key + $0.value }.joined()
        let input = method.replacingOccurrences(of: "/", with: "").lowercased() + pairs + timestamp + secret
        return Insecure.MD5.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func descriptor(trackID: String, quality: AudioQuality) async throws -> Descriptor {
        let (session, secret) = try await playbackSession()
        var parameters = ["track_id": trackID, "format_id": quality.rawValue, "intent": "stream"]
        Self.sign(&parameters, method: "file/url", secret: secret)
        let manifest: Manifest
        do {
            manifest = try await api.request("file/url", parameters: parameters, headers: ["X-Session-Id": session.session_id])
        } catch QobuzError.http(let code, let message) where [400, 403].contains(code) && message.lowercased().contains("session") {
            active = nil
            let (fresh, freshSecret) = try await playbackSession()
            parameters = ["track_id": trackID, "format_id": quality.rawValue, "intent": "stream"]
            Self.sign(&parameters, method: "file/url", secret: freshSecret)
            let renewed: Manifest = try await api.request("file/url", parameters: parameters, headers: ["X-Session-Id": fresh.session_id])
            try Self.validate(renewed)
            return Descriptor(manifest: renewed, secret: freshSecret, session: fresh)
        }
        try Self.validate(manifest)
        return Descriptor(manifest: manifest, secret: secret, session: session)
    }

    private func playbackSession() async throws -> (PlaybackSession, String) {
        if let active, active.0.expires_at > Date().timeIntervalSince1970 + 30 { return active }
        guard !api.credentials.secrets.isEmpty else { throw StreamCrypto.invalid }
        for (index, secret) in api.credentials.secrets.enumerated() {
            var parameters = ["profile": "qbz-1"]
            Self.sign(&parameters, method: "session/start", secret: secret)
            do {
                let value: PlaybackSession = try await api.request("session/start", parameters: parameters, post: true)
                guard !value.session_id.isEmpty, value.expires_at > Date().timeIntervalSince1970 else {
                    throw QobuzError.message("Qobuz вернул недействительную аудиосессию.")
                }
                active = (value, secret)
                return (value, secret)
            } catch QobuzError.http(let code, let message) where code == 400 && message.lowercased().contains("signature") && index < api.credentials.secrets.count - 1 {
                continue
            }
        }
        throw StreamCrypto.invalid
    }

    static func validate(_ manifest: Manifest) throws {
        guard manifest.sample != true, manifest.file_type != "sample", manifest.file_type != "preview" else { throw QobuzError.previewOnly }
        if let type = manifest.file_type, type != "full" { throw QobuzError.previewOnly }
    }
    static func sign(_ parameters: inout [String: String], method: String, secret: String) {
        let timestamp = String(Int(Date().timeIntervalSince1970))
        let signature = signature(method: method, parameters: parameters, timestamp: timestamp, secret: secret)
        parameters["request_ts"] = timestamp
        parameters["request_sig"] = signature
    }

    func assemble(_ descriptor: Descriptor, session: URLSession, destination: URL,
                  progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        let manifest = descriptor.manifest
        guard let template = manifest.url_template, template.contains("$SEGMENT$") else {
            throw QobuzError.message("Qobuz не вернул шаблон аудиосегментов.")
        }
        let initialization = try CMAF.initialization(await Self.fetchSegment(0, template: template, session: session),
                                                     mp3: manifest.format_id == 5)
        if let count = manifest.n_segments {
            guard count == initialization.sizes.count || count == initialization.sizes.count + 1 else { throw CMAF.invalid }
        }
        if let totalSamples = manifest.n_samples {
            let samples = initialization.sampleCounts.reduce(UInt64(0)) { $0 + UInt64($1) }
            guard samples == totalSamples else { throw CMAF.invalid }
        }
        let key: Data?
        if let wrapped = manifest.key {
            guard let infos = descriptor.session.infos else { throw StreamCrypto.invalid }
            key = try StreamCrypto.contentKey(wrapped: wrapped, sessionKey: StreamCrypto.sessionKey(infos: infos, secret: descriptor.secret))
        } else { key = nil }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw QobuzError.message("Не удалось создать временный файл аудио.")
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        do {
            let header = initialization.header
            try output.write(contentsOf: header)
            let sizes = initialization.sizes
            let totalBytes = sizes.reduce(0, +)
            var offsets: [UInt64] = []
            var nextOffset = UInt64(header.count)
            for size in sizes {
                offsets.append(nextOffset)
                nextOffset += UInt64(size)
            }
            let tracker = SpeedTracker()
            try await withThrowingTaskGroup(of: (Int, Data).self) { group in
                var next = 0
                var completedBytes = 0
                func enqueue(_ index: Int) {
                    group.addTask {
                        let raw = try await Self.fetchSegment(index + 1, template: template, session: session)
                        return (index, try CMAF.audio(raw, key: key))
                    }
                }
                for _ in 0..<min(4, sizes.count) { enqueue(next); next += 1 }
                while let (index, decoded) = try await group.next() {
                    try Task.checkCancellation()
                    guard decoded.count == sizes[index] else { throw CMAF.invalid }
                    try output.seek(toOffset: offsets[index])
                    try output.write(contentsOf: decoded)
                    completedBytes += decoded.count
                    let fraction = totalBytes > 0 ? Double(completedBytes) / Double(totalBytes) * 0.99 : 0.99
                    progress(TransferProgress(fraction: fraction, bytesPerSecond: tracker.update(bytes: Int64(completedBytes))))
                    if next < sizes.count { enqueue(next); next += 1 }
                }
            }
            try output.synchronize()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func fetchSegment(_ index: Int, template: String, session: URLSession) async throws -> Data {
        guard let url = URL(string: template.replacingOccurrences(of: "$SEGMENT$", with: String(index))),
              url.scheme == "https" else { throw CMAF.invalid }
        for attempt in 0..<3 {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.timeoutInterval = 90
            do {
                let (temporary, response) = try await session.download(for: request)
                defer { try? FileManager.default.removeItem(at: temporary) }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else {
                    if [429, 500, 502, 503, 504].contains(status), attempt < 2 {
                        try await Task.sleep(for: .seconds(attempt + 1)); continue
                    }
                    throw QobuzError.message("Сегмент \(index): HTTP \(status).")
                }
                let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= 64 * 1_048_576 else { throw CMAF.invalid }
                return try Data(contentsOf: temporary)
            } catch let error as URLError where QobuzAPI.retryableNetworkCodes.contains(error.code) && attempt < 2 {
                try await Task.sleep(for: .seconds(attempt + 1))
            }
        }
        throw QobuzError.message("Не удалось загрузить аудиосегмент.")
    }
}

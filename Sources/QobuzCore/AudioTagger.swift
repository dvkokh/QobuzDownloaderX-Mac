import Foundation
import ImageIO

public struct AudioTags: Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var albumArtist: String
    public var track: Int
    public var disc: Int
    public var trackTotal: Int?
    public var discTotal: Int?
    public var date: String?
    public var genre: String?
    public var composer: String?
    public var copyright: String?
    public var isrc: String?
    public var label: String?
    public var upc: String?
    public var options: TagOptions
    public var credits: [(name: String, roles: [String])]
    public var advisory: Bool?
    public var mediaType: String?
    public var sourceURL: String

    public init(_ item: ResolvedTrack, options: TagOptions = TagOptions()) {
        let track = item.track
        let album = item.album
        title = track.displayTitle
        artist = track.performer?.name ?? album?.artist?.name ?? "Unknown Artist"
        self.album = album?.displayTitle ?? "Unknown Album"
        albumArtist = album?.artist?.name ?? artist
        self.track = track.track_number ?? item.position ?? 1
        disc = track.media_number ?? 1
        trackTotal = item.discTrackTotal ?? ((album?.media_count ?? 1) <= 1 ? album?.tracks_count : nil)
        discTotal = album?.media_count
        date = album?.release_date_original
        genre = album?.genre?.name
        composer = track.composer?.name
        copyright = track.copyright ?? album?.copyright
        isrc = track.isrc
        label = album?.label?.name
        upc = album?.upc
        self.options = options
        credits = PerformerCredits.parse(track.performers)
        advisory = track.parental_warning
        mediaType = album?.release_type
        sourceURL = "https://open.qobuz.com/album/\(album?.id.value ?? track.id.value)"
    }

    var comments: [(String, String)] {
        var result: [(String, String)] = []
        func add(_ field: TagField, _ key: String, _ values: [String]) {
            guard options.enabled.contains(field) else { return }
            result += values.filter { !$0.isEmpty }.map { (key, $0) }
        }
        func role(_ names: [String], fallback: String? = nil) -> [String] {
            let values = credits.filter { person in person.roles.contains { names.contains($0.lowercased()) } }.map(\.name)
            return PerformerCredits.joined(values.isEmpty ? [fallback ?? ""] : values, options: options)
        }
        add(.title, "TITLE", [title]); add(.album, "ALBUM", [album])
        add(.artist, "ARTIST", role(["mainartist", "featuredartist", "performer"], fallback: artist))
        add(.albumArtist, "ALBUMARTIST", [albumArtist])
        add(.track, "TRACKNUMBER", [String(track)]); add(.disc, "DISCNUMBER", [String(disc)])
        add(.trackTotal, "TRACKTOTAL", trackTotal.map { [String($0)] } ?? [])
        add(.discTotal, "DISCTOTAL", discTotal.map { [String($0)] } ?? [])
        add(.date, "DATE", [date ?? ""]); add(.year, "YEAR", [String(date?.prefix(4) ?? "")])
        add(.genre, "GENRE", [genre ?? ""])
        add(.composer, "COMPOSER", role(["composer", "composerlyricist"], fallback: composer))
        add(.copyright, "COPYRIGHT", [copyright ?? ""]); add(.isrc, "ISRC", [isrc ?? ""])
        add(.label, "LABEL", [label ?? ""]); add(.label, "ORGANIZATION", [label ?? ""])
        add(.upc, "BARCODE", [upc ?? ""]); add(.upc, "UPC", [upc ?? ""])
        add(.producer, "PRODUCER", role(["producer", "coproducer", "executiveproducer"]))
        add(.involvedPeople, "INVOLVEDPEOPLE", credits.map { "\($0.name): \($0.roles.joined(separator: ", "))" })
        add(.explicit, "ITUNESADVISORY", advisory.map { [$0 ? "1" : "0"] } ?? [])
        add(.mediaType, "MEDIATYPE", [mediaType ?? ""]); add(.url, "URL", [sourceURL])
        add(.comment, "COMMENT", [options.comment])
        return result
    }

}

public enum AudioTagger {
    /// Copies compressed audio frames unchanged; only the metadata is rewritten.
    public static func write(source: URL, destination: URL, tags: AudioTags, cover: Data?) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let signature = try read(input, count: 4)
        try input.seek(toOffset: 0)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw QobuzError.message("Не удалось создать временный аудиофайл.")
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        do {
            if signature == Data("fLaC".utf8) { try writeFLAC(input, output, tags: tags, cover: cover) }
            else if signature.prefix(3) == Data("ID3".utf8) || isMP3(signature) {
                try writeMP3(input, output, tags: tags, cover: cover)
            } else {
                throw QobuzError.message("Получен неизвестный формат аудио. Файл не сохранён.")
            }
            try output.synchronize()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    static func writeFLAC(_ input: FileHandle, _ output: FileHandle, tags: AudioTags, cover: Data?) throws {
        _ = try read(input, count: 4)
        var blocks: [(UInt8, Data)] = []
        var last = false
        var count = 0
        while !last {
            try Task.checkCancellation()
            let header = try read(input, count: 4)
            last = header[0] & 0x80 != 0
            let type = header[0] & 0x7f
            let size = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            guard type != 127, count < 10_000, count != 0 || (type == 0 && size == 34) else {
                throw QobuzError.message("Повреждён заголовок FLAC.")
            }
            let data = try read(input, count: size)
            if type != 1 && type != 4 && !(type == 6 && (cover != nil || !tags.options.enabled.contains(.image))) { blocks.append((type, data)) }
            count += 1
        }
        let frameStart = try input.offset()
        let sync = try read(input, count: 2)
        guard sync[0] == 0xff, sync[1] & 0xfe == 0xf8 else { throw QobuzError.message("После метаданных FLAC не найдены аудиокадры.") }
        try input.seek(toOffset: frameStart)
        var comments = Data()
        let vendor = Data("QobuzDownloaderX macOS".utf8)
        comments.appendLE(UInt32(vendor.count))
        comments.append(vendor)
        comments.appendLE(UInt32(tags.comments.count))
        for (key, value) in tags.comments {
            let field = Data("\(key)=\(value)".utf8)
            comments.appendLE(UInt32(field.count))
            comments.append(field)
        }
        blocks.append((4, comments))
        if tags.options.enabled.contains(.image), let cover, let picture = flacPicture(cover), picture.count <= 0xffffff { blocks.append((6, picture)) }
        try output.write(contentsOf: Data("fLaC".utf8))
        for (index, block) in blocks.enumerated() {
            guard block.1.count <= 0xffffff else { throw QobuzError.message("Слишком большой блок метаданных FLAC.") }
            let size = block.1.count
            try output.write(contentsOf: Data([
                block.0 | (index == blocks.count - 1 ? 0x80 : 0),
                UInt8((size >> 16) & 255), UInt8((size >> 8) & 255), UInt8(size & 255)
            ]))
            try output.write(contentsOf: block.1)
        }
        try copyAudio(input, output)
    }

    static func flacPicture(_ cover: Data) -> Data? {
        guard let mime = imageMIME(cover),
              let source = CGImageSourceCreateWithData(cover as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return nil }
        var picture = Data()
        picture.appendBE(3) // Front cover
        picture.appendBE(UInt32(mime.utf8.count))
        picture.append(Data(mime.utf8))
        picture.appendBE(0) // Empty description
        picture.appendBE(width.uint32Value)
        picture.appendBE(height.uint32Value)
        picture.appendBE(24)
        picture.appendBE(0)
        picture.appendBE(UInt32(cover.count))
        picture.append(cover)
        return picture
    }

    static func writeMP3(_ input: FileHandle, _ output: FileHandle, tags: AudioTags, cover: Data?) throws {
        let header = try read(input, count: 10)
        if header.prefix(3) == Data("ID3".utf8) {
            guard [3, 4].contains(header[3]), header[6...9].allSatisfy({ $0 < 128 }) else {
                throw QobuzError.message("Неподдерживаемый заголовок ID3.")
            }
            let size = header[6...9].reduce(0) { ($0 << 7) | Int($1) }
            let footer = header[3] == 4 && header[5] & 0x10 != 0 ? 10 : 0
            try input.seek(toOffset: UInt64(10 + size + footer))
        } else { try input.seek(toOffset: 0) }
        let audioStart = try input.offset()
        guard isMP3(try read(input, count: 4)) else { throw QobuzError.message("После тегов не найдены аудиоданные MP3.") }
        try input.seek(toOffset: audioStart)
        var frames = Data()
        let comments = tags.comments
        func values(_ key: String) -> [String] { comments.filter { $0.0 == key }.map { $0.1 } }
        let trackNumber = values("TRACKNUMBER").first.map { $0 + (values("TRACKTOTAL").first.map { "/" + $0 } ?? "") }
        let discNumber = values("DISCNUMBER").first.map { $0 + (values("DISCTOTAL").first.map { "/" + $0 } ?? "") }
        let fields: [(String, [String])] = [
            ("TIT2", values("TITLE")), ("TPE1", values("ARTIST")), ("TALB", values("ALBUM")), ("TPE2", values("ALBUMARTIST")),
            ("TRCK", trackNumber.map { [$0] } ?? []), ("TPOS", discNumber.map { [$0] } ?? []),
            ("TDRL", values("DATE")), ("TDRC", values("YEAR")), ("TCON", values("GENRE")), ("TCOM", values("COMPOSER")),
            ("TCOP", values("COPYRIGHT")), ("TSRC", values("ISRC")), ("TPUB", values("LABEL")), ("TMED", values("MEDIATYPE"))
        ]
        for (id, values) in fields where !values.isEmpty {
            var payload = Data([3]) // ID3v2.4 UTF-8, multiple values separated by NUL.
            payload.append(Data(values.joined(separator: "\0").utf8))
            frames.append(id3Frame(id, payload))
        }
        for key in ["UPC", "PRODUCER", "ITUNESADVISORY", "INVOLVEDPEOPLE"] where !values(key).isEmpty {
            let payload = Data([3]) + Data((key + "\0" + values(key).joined(separator: "\0")).utf8)
            frames.append(id3Frame("TXXX", payload))
        }
        if tags.options.enabled.contains(.involvedPeople), !tags.credits.isEmpty {
            let values = tags.credits.flatMap { person in person.roles.flatMap { [$0, person.name] } }
            frames.append(id3Frame("TIPL", Data([3]) + Data(values.joined(separator: "\0").utf8)))
        }
        if let comment = values("COMMENT").first {
            frames.append(id3Frame("COMM", Data([3]) + Data("eng\0".utf8) + Data(comment.utf8)))
        }
        if let url = values("URL").first { frames.append(id3Frame("WCOM", Data(url.utf8))) }
        if tags.options.enabled.contains(.image), let cover, let mime = imageMIME(cover) {
            var payload = Data([0])
            payload.append(Data(mime.utf8))
            payload.append(contentsOf: [0, 3, 0])
            payload.append(cover)
            frames.append(id3Frame("APIC", payload))
        }
        guard frames.count < 0x0fffffff else { throw QobuzError.message("Слишком большой блок ID3.") }
        var tag = Data([0x49, 0x44, 0x33, 4, 0, 0])
        let size = frames.count
        tag.append(contentsOf: [UInt8((size >> 21) & 127), UInt8((size >> 14) & 127), UInt8((size >> 7) & 127), UInt8(size & 127)])
        tag.append(frames)
        try output.write(contentsOf: tag)
        let end = try input.seekToEnd()
        var audioEnd = end
        if end >= 128 {
            try input.seek(toOffset: end - 128)
            if try read(input, count: 3) == Data("TAG".utf8) { audioEnd -= 128 }
        }
        try input.seek(toOffset: audioStart)
        try copyAudio(input, output, end: audioEnd)
    }

    static func id3Frame(_ id: String, _ payload: Data) -> Data {
        var frame = Data(id.utf8)
        let size = payload.count
        frame.append(contentsOf: [UInt8((size >> 21) & 127), UInt8((size >> 14) & 127), UInt8((size >> 7) & 127), UInt8(size & 127)])
        frame.append(contentsOf: [0, 0])
        frame.append(payload)
        return frame
    }

    static func imageMIME(_ data: Data) -> String? {
        if data.starts(with: [0xff, 0xd8, 0xff]) { return "image/jpeg" }
        if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { return "image/png" }
        return nil
    }
    static func isMP3(_ data: Data) -> Bool {
        data.count >= 2 && data[0] == 0xff && data[1] & 0xe0 == 0xe0 && data[1] & 0x18 != 0x08
    }
    static func read(_ handle: FileHandle, count: Int) throws -> Data {
        guard let data = try handle.read(upToCount: count), data.count == count else {
            if count == 0 { return Data() }
            throw QobuzError.message("Аудиофайл обрезан или повреждён.")
        }
        return data
    }
    static func copyAudio(_ input: FileHandle, _ output: FileHandle, end: UInt64? = nil) throws {
        while true {
            let position = try input.offset()
            if let end, position >= end { break }
            let length = end.map { Int(min(1_048_576, $0 - position)) } ?? 1_048_576
            guard let data = try input.read(upToCount: length), !data.isEmpty else { break }
            try Task.checkCancellation()
            try output.write(contentsOf: data)
        }
    }
}

extension Data {
    mutating func appendBE(_ value: UInt32) {
        append(contentsOf: [UInt8((value >> 24) & 255), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)])
    }
    mutating func appendLE(_ value: UInt32) {
        append(contentsOf: [UInt8(value & 255), UInt8((value >> 8) & 255), UInt8((value >> 16) & 255), UInt8((value >> 24) & 255)])
    }
}

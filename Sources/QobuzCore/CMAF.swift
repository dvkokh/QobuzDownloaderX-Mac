// SPDX-License-Identifier: GPL-3.0-only
// QBZ UUID layouts documented by SofusA/qobine (GPL-3.0), independently implemented in Swift.
import Foundation

enum CMAF {
    static let initializationUUID = Data([0xc7, 0xc7, 0x5d, 0xf0, 0xfd, 0xd9, 0x51, 0xe9, 0x8f, 0xc2, 0x29, 0x71, 0xe4, 0xac, 0xf8, 0xd2])
    static let audioUUID = Data([0x3b, 0x42, 0x12, 0x92, 0x56, 0xf3, 0x5f, 0x75, 0x92, 0x36, 0x63, 0xb6, 0x9a, 0x1f, 0x52, 0xb2])
    struct Initialization: Sendable { let header: Data; let sizes: [Int]; let sampleCounts: [UInt32] }
    struct Box { let start: Int; let end: Int; let payload: Int; let type: String }

    static func boxes(_ data: Data) throws -> [Box] {
        guard data.count <= 64 * 1_048_576 else { throw invalid }
        var cursor = ByteCursor(data)
        var result: [Box] = []
        while cursor.remaining > 0 {
            let start = cursor.offset
            let raw = try cursor.integer(4)
            let type = String(decoding: try cursor.take(4), as: UTF8.self)
            let size: UInt64 = raw == 1 ? try cursor.integer(8) : raw == 0 ? UInt64(data.count - start) : raw
            let headerSize = cursor.offset - start
            guard size >= headerSize, size <= data.count - start, result.count < 10_000 else { throw invalid }
            let end = start + Int(size)
            result.append(Box(start: start, end: end, payload: cursor.offset, type: type))
            cursor.offset = end
        }
        return result
    }

    static func initialization(_ data: Data, mp3: Bool = false) throws -> Initialization {
        for box in try boxes(data) where box.type == "uuid" {
            var cursor = ByteCursor(data, offset: box.payload, end: box.end)
            guard try cursor.take(16) == initializationUUID else { continue }
            _ = try cursor.take(26)
            let length = Int(try cursor.integer(2))
            let raw = try cursor.take(length)
            let header: Data
            if let range = raw.range(of: Data("fLaC".utf8)) { header = raw.subdata(in: range.lowerBound..<raw.count) }
            else if mp3 {
                if let range = raw.range(of: Data("ID3".utf8)) { header = raw.subdata(in: range.lowerBound..<raw.count) }
                else { header = Data() }
            } else { throw invalid }
            let keyLength = Int(try cursor.integer(1))
            _ = try cursor.take(keyLength)
            let count = Int(try cursor.integer(2))
            guard count > 0, cursor.remaining >= count * 8 else { throw invalid }
            var sizes: [Int] = []
            var samples: [UInt32] = []
            for _ in 0..<count {
                let size = Int(try cursor.integer(4))
                guard size > 0, size <= 64 * 1_048_576 else { throw invalid }
                sizes.append(size)
                samples.append(UInt32(try cursor.integer(4)))
            }
            return Initialization(header: header, sizes: sizes, sampleCounts: samples)
        }
        throw invalid
    }

    static func audio(_ data: Data, key: Data?) throws -> Data {
        let all = try boxes(data)
        guard let metadata = all.first(where: { box in
            box.type == "uuid" && box.end - box.payload >= 16 && data.subdata(in: box.payload..<box.payload + 16) == audioUUID
        }), let mdat = all.first(where: { $0.type == "mdat" }) else { throw invalid }
        var cursor = ByteCursor(data, offset: metadata.payload + 16, end: metadata.end)
        _ = try cursor.take(4)
        let offset = Int(try cursor.integer(4))
        let ivLength = Int(try cursor.integer(1))
        let count = Int(try cursor.integer(3))
        guard [0, 8].contains(ivLength), count > 0, count <= cursor.remaining / (8 + ivLength),
              offset <= data.count - metadata.start else { throw invalid }
        var position = metadata.start + offset
        guard position >= mdat.payload, position <= mdat.end else { throw invalid }
        var result = Data()
        for _ in 0..<count {
            try Task.checkCancellation()
            let size = Int(try cursor.integer(4))
            _ = try cursor.take(2)
            let flags = try cursor.integer(2)
            let iv = try cursor.take(ivLength)
            guard size > 0, size <= mdat.end - position else { throw invalid }
            let frame = data.subdata(in: position..<position + size)
            if flags != 0 {
                guard let key, ivLength == 8 else { throw StreamCrypto.invalid }
                result.append(try StreamCrypto.ctr(frame, key: key, iv: iv))
            } else { result.append(frame) }
            position += size
        }
        // The protocol can leave trailing clear frames outside its crypto entry table.
        result.append(data.subdata(in: position..<mdat.end))
        return result
    }

    static var invalid: QobuzError { .message("Повреждён или изменился формат аудиосегмента Qobuz (CMAF). Незавершённый файл не сохранён.") }
}

struct ByteCursor {
    let data: Data
    var offset: Int
    let end: Int
    var remaining: Int { end - offset }
    init(_ data: Data, offset: Int = 0, end: Int? = nil) {
        self.data = data; self.offset = offset; self.end = end ?? data.count
    }
    mutating func take(_ size: Int) throws -> Data {
        guard offset >= 0, size >= 0, offset <= end, size <= remaining, end <= data.count else { throw CMAF.invalid }
        defer { offset += size }
        return data.subdata(in: offset..<offset + size)
    }
    mutating func integer(_ size: Int) throws -> UInt64 {
        try take(size).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
}

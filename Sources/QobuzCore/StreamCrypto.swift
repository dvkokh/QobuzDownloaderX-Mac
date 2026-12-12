// SPDX-License-Identifier: GPL-3.0-only
// Protocol reference: SofusA/qobine, qobuz-client/src/stream/crypto.rs (GPL-3.0).
import CommonCrypto
import CryptoKit
import Foundation

enum StreamCrypto {
    static func base64URL(_ text: String) throws -> Data {
        guard text.utf8.count <= 16_384 else { throw invalid }
        var value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        value += String(repeating: "=", count: (4 - value.count % 4) % 4)
        guard let data = Data(base64Encoded: value) else { throw invalid }
        return data
    }

    static func sessionKey(infos: String, secret: String) throws -> Data {
        let parts = infos.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, secret.count == 32 else { throw invalid }
        let characters = Array(secret)
        var ikm = Data()
        for index in stride(from: 0, to: characters.count, by: 2) {
            guard let byte = UInt8(String(characters[index...index + 1]), radix: 16) else { throw invalid }
            ikm.append(byte)
        }
        let salt = try base64URL(String(parts[0]))
        let info = try base64URL(String(parts[1]))
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: info, outputByteCount: 16)
        return key.withUnsafeBytes { Data($0) }
    }

    static func contentKey(wrapped: String, sessionKey: Data) throws -> Data {
        let parts = wrapped.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "qbz-1", sessionKey.count == 16 else { throw invalid }
        let cipher = try base64URL(String(parts[1]))
        let iv = try base64URL(String(parts[2]))
        guard iv.count == 16, [16, 32].contains(cipher.count) else { throw invalid }
        let result = try cbc(cipher, key: sessionKey, iv: iv, encrypt: false, padded: cipher.count == 32)
        guard result.count == 16 else { throw invalid }
        return result
    }

    static func cbc(_ data: Data, key: Data, iv: Data, encrypt: Bool, padded: Bool = true) throws -> Data {
        guard key.count == 16, iv.count == 16 else { throw invalid }
        var result = Data(count: data.count + kCCBlockSizeAES128)
        let capacity = result.count
        var written = 0
        let status = result.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { input in key.withUnsafeBytes { keyBytes in iv.withUnsafeBytes { ivBytes in
                CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(padded ? kCCOptionPKCS7Padding : 0), keyBytes.baseAddress, key.count,
                        ivBytes.baseAddress, input.baseAddress, data.count, output.baseAddress, capacity, &written)
            } } }
        }
        guard status == kCCSuccess else { throw invalid }
        result.count = written
        return result
    }

    static func ctr(_ data: Data, key: Data, iv: Data) throws -> Data {
        guard key.count == 16, iv.count == 8 else { throw invalid }
        let counter = iv + Data(repeating: 0, count: 8)
        var cryptor: CCCryptorRef?
        let status = key.withUnsafeBytes { keyBytes in counter.withUnsafeBytes { ivBytes in
            CCCryptorCreateWithMode(CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                                   CCPadding(ccNoPadding), ivBytes.baseAddress, keyBytes.baseAddress, key.count,
                                   nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
        } }
        guard status == kCCSuccess, let cryptor else { throw invalid }
        defer { CCCryptorRelease(cryptor) }
        var output = Data(count: data.count + kCCBlockSizeAES128)
        let capacity = output.count
        var count = 0
        let update = output.withUnsafeMutableBytes { dst in data.withUnsafeBytes { src in
            CCCryptorUpdate(cryptor, src.baseAddress, data.count, dst.baseAddress, capacity, &count)
        } }
        guard update == kCCSuccess, count == data.count else { throw invalid }
        output.count = count
        return output
    }

    static var invalid: QobuzError { .message("Не удалось обработать ключи аудиосессии Qobuz. Повторите вход или обновите параметры приложения.") }
}

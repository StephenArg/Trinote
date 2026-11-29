import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Trilium's encryption for protected notes, so Trinote can keep them on the phone exactly as Trilium stores them and
/// open them with the document password, offline too (Trilium `packages/trilium-core/src/services/encryption`).
///
/// - The password key is scrypt(password, salt, N=16384, r=8, p=1, 32 bytes), salted with the synced option
///   `passwordDerivedKeySalt`.
/// - Data is `iv (16 bytes) + AES-128-CBC(key[0..<16], iv)(sha1(plain)[0..<4] + plain)` with PKCS#7 padding; text
///   forms are base64. Old data can carry a 13-byte IV (zero-padded to 16), told apart by its length.
/// - The data key (which encrypts the notes) is stored as the option `encryptedDataKey`, encrypted with the password
///   key. A changed password re-encrypts only that.
///
/// AES and the hashes come from Apple's CommonCrypto and CryptoKit; only scrypt's mixing (a key derivation, not data
/// encryption) is written here, as iOS has no scrypt.
enum TriliumCrypto {
    static let scryptN = 16384
    static let scryptR = 8
    static let scryptP = 1
    static let keyLength = 32

    // MARK: - Keys

    /// Trilium's password key for `password` with the synced `passwordDerivedKeySalt` (both used as UTF-8 text).
    static func passwordKey(password: String, salt: String) -> Data {
        scrypt(
            password: Data(password.utf8),
            salt: Data(salt.utf8),
            n: scryptN,
            r: scryptR,
            p: scryptP,
            length: keyLength
        )
    }

    /// Trilium's data key, opened with the document password. Nil when the password is wrong (the check value doesn't
    /// match) or the synced values are unreadable.
    static func dataKey(password: String, passwordDerivedKeySalt: String, encryptedDataKey: String) -> Data? {
        let key = passwordKey(password: password, salt: passwordDerivedKeySalt)
        return decrypt(key: key, base64: encryptedDataKey)
    }

    // MARK: - Data

    /// Decrypts Trilium's `iv + ciphertext`. Nil for a wrong key (the SHA-1 check value doesn't match) or bad data.
    static func decrypt(key: Data, data: Data) -> Data? {
        // Old encrypted data can have a 13-byte IV (zadam/trilium#3017).
        let ivLength = data.count % 16 == 0 ? 16 : 13
        guard data.count > ivLength else { return nil }
        let iv = data.prefix(ivLength)
        let cipher = data.dropFirst(ivLength)
        guard let decrypted = aes128CBC(operation: CCOperation(kCCDecrypt), key: key, iv: iv, input: cipher),
              decrypted.count >= 4
        else { return nil }
        let digest = decrypted.prefix(4)
        let payload = Data(decrypted.dropFirst(4))
        guard Data(Insecure.SHA1.hash(data: payload).prefix(4)) == Data(digest) else { return nil }
        return payload
    }

    /// `decrypt(key:data:)` for Trilium's base64 text form (titles, `encryptedDataKey`).
    static func decrypt(key: Data, base64: String) -> Data? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        return decrypt(key: key, data: data)
    }

    /// A protected note's title from its stored base64 form; nil when it isn't readable with `key`.
    static func decryptString(key: Data, base64: String) -> String? {
        decrypt(key: key, base64: base64).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Encrypts `plain` as Trilium does: a random 16-byte IV, then AES-128-CBC of the SHA-1 check value and `plain`.
    static func encrypt(key: Data, plain: Data) -> Data {
        var iv = Data(count: 16)
        let status = iv.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        precondition(status == errSecSuccess, "No random bytes for an IV")
        let digest = Data(Insecure.SHA1.hash(data: plain).prefix(4))
        guard let cipher = aes128CBC(operation: CCOperation(kCCEncrypt), key: key, iv: iv, input: digest + plain) else {
            preconditionFailure("AES-128-CBC encryption failed")
        }
        return iv + cipher
    }

    /// `encrypt(key:plain:)` in Trilium's base64 text form, for titles.
    static func encryptToBase64(key: Data, string: String) -> String {
        encrypt(key: key, plain: Data(string.utf8)).base64EncodedString()
    }

    // MARK: - AES (CommonCrypto)

    /// Trilium's `pad`: the first 16 bytes, or zero-padded to 16.
    private static func padded16(_ data: Data) -> Data {
        if data.count >= 16 { return Data(data.prefix(16)) }
        return data + Data(count: 16 - data.count)
    }

    private static func aes128CBC(operation: CCOperation, key: Data, iv: Data, input: Data) -> Data? {
        let key16 = padded16(key)
        let iv16 = padded16(iv)
        let input = Data(input)
        var output = Data(count: input.count + kCCBlockSizeAES128)
        let outputCapacity = output.count
        var produced = 0
        let status = output.withUnsafeMutableBytes { outBytes in
            input.withUnsafeBytes { inBytes in
                key16.withUnsafeBytes { keyBytes in
                    iv16.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, kCCKeySizeAES128,
                            ivBytes.baseAddress,
                            inBytes.baseAddress, input.count,
                            outBytes.baseAddress, outputCapacity,
                            &produced
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        output.count = produced
        return output
    }

    // MARK: - scrypt (RFC 7914)

    /// scrypt with PBKDF2-HMAC-SHA256 from CommonCrypto and the Salsa20/8 mixing here.
    static func scrypt(password: Data, salt: Data, n: Int, r: Int, p: Int, length: Int) -> Data {
        precondition(n > 1 && n & (n - 1) == 0, "scrypt N must be a power of two")
        let blockWords = 32 * r // one 128·r-byte block as 32-bit words
        var b = pbkdf2SHA256(password: password, salt: salt, length: p * 128 * r)
        var words = [UInt32](repeating: 0, count: p * blockWords)
        b.withUnsafeBytes { raw in
            for i in 0..<words.count {
                words[i] = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
            }
        }
        var v = [UInt32](repeating: 0, count: n * blockWords)
        var scratch = [UInt32](repeating: 0, count: 2 * blockWords + 16)
        words.withUnsafeMutableBufferPointer { wordsPtr in
            v.withUnsafeMutableBufferPointer { vPtr in
                scratch.withUnsafeMutableBufferPointer { scratchPtr in
                    for i in 0..<p {
                        roMix(
                            block: wordsPtr.baseAddress! + i * blockWords,
                            r: r,
                            n: n,
                            v: vPtr.baseAddress!,
                            scratch: scratchPtr.baseAddress!
                        )
                    }
                }
            }
        }
        b = Data(count: words.count * 4)
        b.withUnsafeMutableBytes { raw in
            for i in 0..<words.count {
                raw.storeBytes(of: words[i].littleEndian, toByteOffset: i * 4, as: UInt32.self)
            }
        }
        return pbkdf2SHA256(password: password, salt: b, length: length)
    }

    private static func pbkdf2SHA256(password: Data, salt: Data, length: Int) -> Data {
        var derived = Data(count: length)
        let status = derived.withUnsafeMutableBytes { derivedBytes in
            password.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.bindMemory(to: CChar.self).baseAddress, password.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        1,
                        derivedBytes.bindMemory(to: UInt8.self).baseAddress, length
                    )
                }
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 failed")
        return derived
    }

    /// RFC 7914 scryptROMix on one block in place. `v` holds N blocks; `scratch` 2 blocks + 16 words.
    private static func roMix(block x: UnsafeMutablePointer<UInt32>, r: Int, n: Int, v: UnsafeMutablePointer<UInt32>, scratch: UnsafeMutablePointer<UInt32>) {
        let blockWords = 32 * r
        let y = scratch
        let salsa = scratch + 2 * blockWords
        for i in 0..<n {
            (v + i * blockWords).update(from: x, count: blockWords)
            blockMix(x, y: y, r: r, salsa: salsa)
        }
        for _ in 0..<n {
            let j = Int(x[(2 * r - 1) * 16] & UInt32(n - 1))
            let vj = v + j * blockWords
            for k in 0..<blockWords { x[k] ^= vj[k] }
            blockMix(x, y: y, r: r, salsa: salsa)
        }
    }

    /// RFC 7914 scryptBlockMix in place on `b` (2r 64-byte blocks), using `y` as the output buffer.
    private static func blockMix(_ b: UnsafeMutablePointer<UInt32>, y: UnsafeMutablePointer<UInt32>, r: Int, salsa x: UnsafeMutablePointer<UInt32>) {
        x.update(from: b + (2 * r - 1) * 16, count: 16)
        for i in 0..<(2 * r) {
            let bi = b + i * 16
            for k in 0..<16 { x[k] ^= bi[k] }
            salsa20_8(x)
            // Even blocks first, then odd: Y0, Y2, …, Y1, Y3, …
            let destination = (i % 2 == 0 ? i / 2 : r + i / 2) * 16
            (y + destination).update(from: x, count: 16)
        }
        b.update(from: y, count: 32 * r)
    }

    @inline(__always)
    private static func rotl(_ a: UInt32, _ b: UInt32) -> UInt32 { (a << b) | (a >> (32 - b)) }

    /// Salsa20/8 core on 16 words in place.
    private static func salsa20_8(_ b: UnsafeMutablePointer<UInt32>) {
        var x0 = b[0], x1 = b[1], x2 = b[2], x3 = b[3], x4 = b[4], x5 = b[5], x6 = b[6], x7 = b[7]
        var x8 = b[8], x9 = b[9], x10 = b[10], x11 = b[11], x12 = b[12], x13 = b[13], x14 = b[14], x15 = b[15]
        for _ in 0..<4 {
            x4 ^= rotl(x0 &+ x12, 7); x8 ^= rotl(x4 &+ x0, 9)
            x12 ^= rotl(x8 &+ x4, 13); x0 ^= rotl(x12 &+ x8, 18)
            x9 ^= rotl(x5 &+ x1, 7); x13 ^= rotl(x9 &+ x5, 9)
            x1 ^= rotl(x13 &+ x9, 13); x5 ^= rotl(x1 &+ x13, 18)
            x14 ^= rotl(x10 &+ x6, 7); x2 ^= rotl(x14 &+ x10, 9)
            x6 ^= rotl(x2 &+ x14, 13); x10 ^= rotl(x6 &+ x2, 18)
            x3 ^= rotl(x15 &+ x11, 7); x7 ^= rotl(x3 &+ x15, 9)
            x11 ^= rotl(x7 &+ x3, 13); x15 ^= rotl(x11 &+ x7, 18)
            x1 ^= rotl(x0 &+ x3, 7); x2 ^= rotl(x1 &+ x0, 9)
            x3 ^= rotl(x2 &+ x1, 13); x0 ^= rotl(x3 &+ x2, 18)
            x6 ^= rotl(x5 &+ x4, 7); x7 ^= rotl(x6 &+ x5, 9)
            x4 ^= rotl(x7 &+ x6, 13); x5 ^= rotl(x4 &+ x7, 18)
            x11 ^= rotl(x10 &+ x9, 7); x8 ^= rotl(x11 &+ x10, 9)
            x9 ^= rotl(x8 &+ x11, 13); x10 ^= rotl(x9 &+ x8, 18)
            x12 ^= rotl(x15 &+ x14, 7); x13 ^= rotl(x12 &+ x15, 9)
            x14 ^= rotl(x13 &+ x12, 13); x15 ^= rotl(x14 &+ x13, 18)
        }
        b[0] &+= x0; b[1] &+= x1; b[2] &+= x2; b[3] &+= x3
        b[4] &+= x4; b[5] &+= x5; b[6] &+= x6; b[7] &+= x7
        b[8] &+= x8; b[9] &+= x9; b[10] &+= x10; b[11] &+= x11
        b[12] &+= x12; b[13] &+= x13; b[14] &+= x14; b[15] &+= x15
    }
}

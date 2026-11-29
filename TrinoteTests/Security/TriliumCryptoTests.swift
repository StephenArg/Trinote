import XCTest
@testable import Trinote

/// Trilium's protected-note encryption in Swift, checked against RFC 7914's scrypt vectors and against data made with
/// Trilium's own algorithm (Node's crypto, as `data_encryption.ts` and `scrypt.ts` do it).
final class TriliumCryptoTests: XCTestCase {
    private enum Fixture {
        static let password = "correct horse battery staple ✓"
        static let passwordDerivedKeySalt = "VN+lgztnaRB9iZ7jH7U4ssiw7N1uU5KE0NA63xcJRzQ="
        static let passwordKeyHex = "e9f7a624c6cfc5ae424d41a628e18301bc98ca2c367822207b2e87b91bf7c1a1"
        static let encryptedDataKey = "zy91FSaG9csgmLQh5/AmYszGE7fUucCUh/xxRzgV71IIM0PzONJ10ceo2VcUZz2PJsrs/azxEksN57eosjcRJw=="
        static let dataKeyHex = "68349e4cbc1223e7792bf1dd6bc2b2dd1070006fa7ee81084fda915486ca1e7b"
        static let title = "Secret title ✓"
        static let encryptedTitle = "vP+o40na+lqka2eW/lxYI1428yizlulvoHtjZdNr51dfMsYipBKd/tycGC8iz5ew"
        static let body = "<p>Body of a protected note</p>"
        static let encryptedBody = "oq8biCwFD34UfIcAGfSa/N5d60VLNJh//eug7zGpE1b9NOgrISi8Z4CjH7qnyDTDlpzMuOccCqhGox9iusWFdw=="
        static let legacyBody = "old note"
        static let legacyEncryptedBody = "37fU/9FZKONwhuVjYpNOKYmZ4i9mlWeFAUhM1WQ="
    }

    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    private func data(hex: String) -> Data {
        var bytes = [UInt8]()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return Data(bytes)
    }

    func testScryptMatchesRFC7914() {
        let empty = TriliumCrypto.scrypt(password: Data(), salt: Data(), n: 16, r: 1, p: 1, length: 64)
        XCTAssertEqual(hex(empty), "77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442fcd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906")
        let nacl = TriliumCrypto.scrypt(password: Data("password".utf8), salt: Data("NaCl".utf8), n: 1024, r: 8, p: 16, length: 64)
        XCTAssertEqual(hex(nacl), "fdbabe1c9d3472007856e7190d01e9fe7c6ad7cbc8237830e77376634b3731622eaf30d92e22a3886ff109279d9830dac727afb94a83ee6d8360cbdfa2cc0640")
    }

    func testPasswordKeyMatchesTrilium() {
        let key = TriliumCrypto.passwordKey(password: Fixture.password, salt: Fixture.passwordDerivedKeySalt)
        XCTAssertEqual(hex(key), Fixture.passwordKeyHex)
    }

    func testTheDataKeyOpensOnlyWithTheRightPassword() throws {
        let dataKey = try XCTUnwrap(TriliumCrypto.dataKey(
            password: Fixture.password,
            passwordDerivedKeySalt: Fixture.passwordDerivedKeySalt,
            encryptedDataKey: Fixture.encryptedDataKey
        ))
        XCTAssertEqual(hex(dataKey), Fixture.dataKeyHex)
        XCTAssertNil(TriliumCrypto.dataKey(
            password: "wrong",
            passwordDerivedKeySalt: Fixture.passwordDerivedKeySalt,
            encryptedDataKey: Fixture.encryptedDataKey
        ))
    }

    func testTriliumEncryptedTitlesAndBodiesDecrypt() {
        let key = data(hex: Fixture.dataKeyHex)
        XCTAssertEqual(TriliumCrypto.decryptString(key: key, base64: Fixture.encryptedTitle), Fixture.title)
        XCTAssertEqual(TriliumCrypto.decryptString(key: key, base64: Fixture.encryptedBody), Fixture.body)
        XCTAssertEqual(TriliumCrypto.decryptString(key: key, base64: Fixture.legacyEncryptedBody), Fixture.legacyBody, "old 13-byte IVs still open")
        XCTAssertNil(TriliumCrypto.decryptString(key: data(hex: Fixture.passwordKeyHex), base64: Fixture.encryptedTitle), "another key fails the check value")
    }

    func testWhatTrinoteEncryptsOpensTheSameWay() {
        let key = data(hex: Fixture.dataKeyHex)
        let sealed = TriliumCrypto.encryptToBase64(key: key, string: Fixture.title)
        XCTAssertNotEqual(sealed, Fixture.encryptedTitle, "a fresh IV each time")
        XCTAssertEqual(TriliumCrypto.decryptString(key: key, base64: sealed), Fixture.title)
        let bytes = Data((0..<1000).map { UInt8($0 % 251) })
        XCTAssertEqual(TriliumCrypto.decrypt(key: key, data: TriliumCrypto.encrypt(key: key, plain: bytes)), bytes)
    }
}

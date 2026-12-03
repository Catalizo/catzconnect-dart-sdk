// Run on a Mac: `swift test` in sdk/dart/ios_extension.
import CryptoKit
import Foundation
import XCTest
@testable import CatzNotificationService

final class CatzSealedBoxTests: XCTestCase {
    private func hex(_ s: String) -> [UInt8] {
        var out = [UInt8]()
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            out.append(UInt8(s[i..<j], radix: 16)!)
            i = j
        }
        return out
    }

    private func toHex(_ b: [UInt8]) -> String {
        return b.map { String(format: "%02x", $0) }.joined()
    }

    // The server's fixture (sdk/dart/test/fixtures/vectors.json, "push"):
    // sealed by sodiumoxide's crypto_box_seal.
    private let devicePublicKey = "xE5CklF3Hsdhl8eh+OoomhjKPden4QK6fMhN9rVcvho="
    private let devicePrivateKey = "TzcNYUbekZzBzkcol3ddmmwoNMUJ4I4U78srUhiPlK4="
    private let otherPublicKey = "kOaL6HjHyuJgI08k+XRXlNFgXVoTwO7JcWleRFV7WAA="
    private let otherPrivateKey = "rj8kj4D/BN4gqC/hK9NVGIcWjjctI5kyzoEtCZLTQDg="
    private let sealed1 = "HmTxe/6nfV3ss6WjQAiSDnNaJG5UP4CvJhorI+rfNz6lTAIhx1FD4b7eFey3ZzhKVnk2GpuV3aicf9YpHypn2As5sBfDkC5i5pYbOW2rjyQxcZAd+mxP+LdK4nvj78sXrbYS1J8ioHJm3NR1YzJ3kqBRrgC2xHSN1eNuXs/5bQDvgArchqez276Upb+VKeQxiq7Ji+RLtf4mgPK0as1c7zIE+Q=="
    private let sealed2 = "ZbEiWVpwkYWOwjpJRPgPtp1JV7tFtWwlDdm00voEzR7Q6OMFtC+lohMeby5bvJnki/62ExBHBVIT4oBgoQ=="

    func testOpensTheServerFixture() throws {
        let pk = CatzBase64.decode(devicePublicKey)!
        let sk = CatzBase64.decode(devicePrivateKey)!

        let opened1 = try CatzSealedBox.open(CatzBase64.decode(sealed1)!, publicKey: pk, privateKey: sk)
        XCTAssertEqual(
            String(data: opened1, encoding: .utf8),
            "{\"title\":\"Inbox\",\"body\":\"You have mail \u{1F4EC}\",\"data\":{\"order\":\"42\"},\"image\":\"https://example.com/i.png\",\"link\":null}"
        )
        let payload = CatzPushPayload(json: opened1)!
        XCTAssertEqual(payload.title, "Inbox")
        XCTAssertEqual(payload.body, "You have mail \u{1F4EC}")
        XCTAssertEqual(payload.data, ["order": "42"])
        XCTAssertEqual(payload.image, "https://example.com/i.png")
        XCTAssertNil(payload.link)

        let opened2 = try CatzSealedBox.open(CatzBase64.decode(sealed2)!, publicKey: pk, privateKey: sk)
        XCTAssertEqual(String(data: opened2, encoding: .utf8), "{\"body\":\"Hi\"}")

        let fromUserInfo = CatzPushPayload.open(
            userInfo: ["catz_v": "1", "catz_sealed": sealed2, "catz_id": "p-1"],
            keys: (pk, sk)
        )
        XCTAssertEqual(fromUserInfo?.body, "Hi")
        XCTAssertNil(fromUserInfo?.title)
    }

    func testRefusesAnotherKeyAndTampering() throws {
        let otherPk = CatzBase64.decode(otherPublicKey)!
        let otherSk = CatzBase64.decode(otherPrivateKey)!
        XCTAssertThrowsError(try CatzSealedBox.open(CatzBase64.decode(sealed1)!, publicKey: otherPk, privateKey: otherSk))

        var tampered = [UInt8](CatzBase64.decode(sealed1)!)
        tampered[tampered.count - 1] ^= 1
        XCTAssertThrowsError(try CatzSealedBox.open(
            Data(tampered),
            publicKey: CatzBase64.decode(devicePublicKey)!,
            privateKey: CatzBase64.decode(devicePrivateKey)!
        ))
        XCTAssertThrowsError(try CatzSealedBox.open(Data(count: 47), publicKey: otherPk, privateKey: otherSk))
    }

    func testBlake2b() {
        // RFC 7693 appendix A: BLAKE2b-512("abc").
        XCTAssertEqual(
            toHex(Blake2b.hash(Array("abc".utf8), outputLength: 64)),
            "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d1"
                + "7d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923"
        )
        // BLAKE2b-512("") and BLAKE2b-192 of 200 bytes 0..199 (hashlib).
        XCTAssertEqual(
            toHex(Blake2b.hash([], outputLength: 64)),
            "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419"
                + "d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce"
        )
        XCTAssertEqual(
            toHex(Blake2b.hash((0..<200).map { UInt8($0) }, outputLength: 24)),
            "e9183c766451ac26ddd03b280b4b6000802b4b7230c78bb3"
        )
    }

    func testPoly1305() {
        // RFC 8439 section 2.5.2.
        let key = hex("85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b")
        XCTAssertEqual(
            toHex(Poly1305.tag(key: key, message: Array("Cryptographic Forum Research Group".utf8))),
            "a8061dc1305136c6c22b8baf0c0127a9"
        )
    }

    func testBoxKeyFromTheNaClVectors() throws {
        // NaCl's box test vectors: alice's secret key, bob's public key, and
        // their crypto_box_beforenm key.
        let aliceSk = Data(hex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"))
        let bobPk = Data(hex("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"))
        let sk = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: aliceSk)
        let pk = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: bobPk)
        let shared = try sk.sharedSecretFromKeyAgreement(with: pk).withUnsafeBytes { Array($0) }
        XCTAssertEqual(
            toHex(Salsa20.hsalsa20(key: shared, input: [UInt8](repeating: 0, count: 16))),
            "1b27556473e985d462cd51197a9a46c76009549eac6474f206c4ee0844f68389"
        )
    }

    func testBase64() {
        XCTAssertEqual(CatzBase64.decode("AQID"), Data([1, 2, 3]))
        XCTAssertEqual(CatzBase64.decode("AQI"), Data([1, 2]))
        XCTAssertEqual(CatzBase64.decode(" -_8= \n"), Data([0xfb, 0xff]))
        XCTAssertNil(CatzBase64.decode("A"))
    }

    func testFileExtension() {
        let url = URL(string: "https://example.com/a/pic.PNG?x=1")!
        XCTAssertEqual(CatzNotificationService.fileExtension(mimeType: "image/jpeg", url: url), "jpg")
        XCTAssertEqual(CatzNotificationService.fileExtension(mimeType: nil, url: url), "png")
        XCTAssertNil(CatzNotificationService.fileExtension(mimeType: "image/webp", url: URL(string: "https://e.com/x")!))
    }
}

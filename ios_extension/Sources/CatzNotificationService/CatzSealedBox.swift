// libsodium's crypto_box_seal_open in Swift, for the Notification Service
// Extension. Catz Connect seals push content with crypto_box_seal
// (server/src/services/push/seal.rs, sodiumoxide):
//
//   sealed = ephemeral_pk (32) || mac (16) || ciphertext
//   nonce  = BLAKE2b-192(ephemeral_pk || recipient_pk)          (no key)
//   k      = HSalsa20(X25519(recipient_sk, ephemeral_pk), 0^16) (crypto_box_beforenm)
//   secretbox_open(mac || ciphertext, nonce, k):
//     subkey     = HSalsa20(k, nonce[0..<16])
//     stream     = Salsa20(subkey, nonce[16..<24]), counter from 0
//     poly_key   = stream[0..<32];  check Poly1305(poly_key, ciphertext) == mac
//     plaintext  = ciphertext XOR stream[32...]
//
// CryptoKit provides X25519 only; BLAKE2b, HSalsa20, Salsa20 and Poly1305
// are implemented here. The same steps were checked against libsodium
// (PyNaCl) and the server's fixture; CatzSealedBoxTests holds the vectors.

import CryptoKit
import Foundation

/// Opens libsodium sealed boxes (`crypto_box_seal_open`).
public enum CatzSealedBox {
    /// Why a sealed box did not open.
    public enum Failure: Error {
        /// A key is not 32 bytes.
        case badKey
        /// The box is shorter than its 48-byte overhead.
        case malformed
        /// Sealed for another key, or altered.
        case wrongKey
    }

    /// Opens [sealed] with this device's keypair (32 bytes each).
    public static func open(_ sealed: Data, publicKey: Data, privateKey: Data) throws -> Data {
        guard publicKey.count == 32, privateKey.count == 32 else { throw Failure.badKey }
        let c = [UInt8](sealed)
        guard c.count >= 48 else { throw Failure.malformed }

        let ephemeral = Array(c[0..<32])
        let nonce = Blake2b.hash(ephemeral + [UInt8](publicKey), outputLength: 24)

        let shared: [UInt8]
        do {
            let sk = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
            let epk = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(ephemeral))
            let secret = try sk.sharedSecretFromKeyAgreement(with: epk)
            shared = secret.withUnsafeBytes { Array($0) }
        } catch {
            throw Failure.wrongKey
        }
        // libsodium refuses an all-zero shared secret (a low-order point).
        guard shared.count == 32, shared.contains(where: { $0 != 0 }) else { throw Failure.wrongKey }

        let k = Salsa20.hsalsa20(key: shared, input: [UInt8](repeating: 0, count: 16))
        let subkey = Salsa20.hsalsa20(key: k, input: Array(nonce[0..<16]))
        let streamNonce = Array(nonce[16..<24])

        let mac = Array(c[32..<48])
        let ciphertext = Array(c[48...])

        let block0 = Salsa20.block(key: subkey, nonce: streamNonce, counter: 0)
        let polyKey = Array(block0[0..<32])
        guard constantTimeEqual(Poly1305.tag(key: polyKey, message: ciphertext), mac) else {
            throw Failure.wrongKey
        }

        var plaintext = [UInt8](repeating: 0, count: ciphertext.count)
        var stream = Array(block0[32..<64])
        var position = 0
        var counter: UInt64 = 0
        for i in 0..<ciphertext.count {
            if position == stream.count {
                counter += 1
                stream = Salsa20.block(key: subkey, nonce: streamNonce, counter: counter)
                position = 0
            }
            plaintext[i] = ciphertext[i] ^ stream[position]
            position += 1
        }
        return Data(plaintext)
    }

    static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }
}

/// Base64 as the SDK and the server write it (standard alphabet, padded),
/// also accepting URL-safe characters, whitespace and missing padding.
public enum CatzBase64 {
    /// The decoded bytes, or nil when [string] is not base64.
    public static func decode(_ string: String) -> Data? {
        var s = string.filter { !$0.isWhitespace }
        s = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.hasSuffix("=") {
            s.removeLast()
        }
        let remainder = s.count % 4
        if remainder == 1 { return nil }
        if remainder != 0 {
            s += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: s)
    }
}

// MARK: - BLAKE2b (RFC 7693), unkeyed

enum Blake2b {
    static let iv: [UInt64] = [
        0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
        0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179,
    ]

    static let sigma: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
        [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
        [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
        [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
        [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
        [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
        [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
        [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
        [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
    ]

    /// BLAKE2b of [input] with an [outputLength]-byte digest (1...64).
    static func hash(_ input: [UInt8], outputLength: Int) -> [UInt8] {
        precondition(outputLength >= 1 && outputLength <= 64)
        var h = iv
        h[0] ^= 0x0101_0000 ^ UInt64(outputLength)

        var counter: UInt64 = 0
        let blocks = max(1, (input.count + 127) / 128)
        for b in 0..<blocks {
            let start = b * 128
            let end = min(start + 128, input.count)
            var block = [UInt8](repeating: 0, count: 128)
            if end > start {
                for j in start..<end {
                    block[j - start] = input[j]
                }
                counter &+= UInt64(end - start)
            }
            compress(&h, block: block, counter: counter, last: b == blocks - 1)
        }

        var out = [UInt8]()
        out.reserveCapacity(64)
        for word in h {
            for k in 0..<8 {
                out.append(UInt8(truncatingIfNeeded: word >> UInt64(8 * k)))
            }
        }
        return Array(out[0..<outputLength])
    }

    private static func rotr(_ x: UInt64, _ n: UInt64) -> UInt64 {
        return (x >> n) | (x << (64 - n))
    }

    private static func compress(_ h: inout [UInt64], block: [UInt8], counter: UInt64, last: Bool) {
        var m = [UInt64](repeating: 0, count: 16)
        for i in 0..<16 {
            var w: UInt64 = 0
            for k in 0..<8 {
                w |= UInt64(block[i * 8 + k]) << UInt64(8 * k)
            }
            m[i] = w
        }

        var v = h + iv
        v[12] ^= counter
        if last {
            v[14] = ~v[14]
        }

        func g(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt64, _ y: UInt64) {
            v[a] = v[a] &+ v[b] &+ x
            v[d] = rotr(v[d] ^ v[a], 32)
            v[c] = v[c] &+ v[d]
            v[b] = rotr(v[b] ^ v[c], 24)
            v[a] = v[a] &+ v[b] &+ y
            v[d] = rotr(v[d] ^ v[a], 16)
            v[c] = v[c] &+ v[d]
            v[b] = rotr(v[b] ^ v[c], 63)
        }

        for round in 0..<12 {
            let s = sigma[round % 10]
            g(0, 4, 8, 12, m[s[0]], m[s[1]])
            g(1, 5, 9, 13, m[s[2]], m[s[3]])
            g(2, 6, 10, 14, m[s[4]], m[s[5]])
            g(3, 7, 11, 15, m[s[6]], m[s[7]])
            g(0, 5, 10, 15, m[s[8]], m[s[9]])
            g(1, 6, 11, 12, m[s[10]], m[s[11]])
            g(2, 7, 8, 13, m[s[12]], m[s[13]])
            g(3, 4, 9, 14, m[s[14]], m[s[15]])
        }

        for i in 0..<8 {
            h[i] ^= v[i] ^ v[i + 8]
        }
    }
}

// MARK: - Salsa20 / HSalsa20

enum Salsa20 {
    // "expand 32-byte k"
    private static let constants: [UInt32] = [0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574]

    private static func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
        return UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
    }

    private static func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 {
        return (x << n) | (x >> (32 - n))
    }

    /// The initial state for a 32-byte key and a 16-byte input (an 8-byte
    /// nonce and an 8-byte counter, or HSalsa20's 16-byte input).
    private static func state(key: [UInt8], input: [UInt8]) -> [UInt32] {
        return [
            constants[0], le32(key, 0), le32(key, 4), le32(key, 8),
            le32(key, 12), constants[1], le32(input, 0), le32(input, 4),
            le32(input, 8), le32(input, 12), constants[2], le32(key, 16),
            le32(key, 20), le32(key, 24), le32(key, 28), constants[3],
        ]
    }

    /// 20 rounds (10 double rounds) in place.
    private static func rounds(_ x: inout [UInt32]) {
        func qr(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            x[b] ^= rotl(x[a] &+ x[d], 7)
            x[c] ^= rotl(x[b] &+ x[a], 9)
            x[d] ^= rotl(x[c] &+ x[b], 13)
            x[a] ^= rotl(x[d] &+ x[c], 18)
        }
        for _ in 0..<10 {
            // Columns.
            qr(0, 4, 8, 12)
            qr(5, 9, 13, 1)
            qr(10, 14, 2, 6)
            qr(15, 3, 7, 11)
            // Rows.
            qr(0, 1, 2, 3)
            qr(5, 6, 7, 4)
            qr(10, 11, 8, 9)
            qr(15, 12, 13, 14)
        }
    }

    private static func bytes(_ words: [UInt32]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(words.count * 4)
        for w in words {
            out.append(UInt8(truncatingIfNeeded: w))
            out.append(UInt8(truncatingIfNeeded: w >> 8))
            out.append(UInt8(truncatingIfNeeded: w >> 16))
            out.append(UInt8(truncatingIfNeeded: w >> 24))
        }
        return out
    }

    /// HSalsa20: a 32-byte key from a 32-byte key and a 16-byte input.
    static func hsalsa20(key: [UInt8], input: [UInt8]) -> [UInt8] {
        var x = state(key: key, input: input)
        rounds(&x)
        return bytes([x[0], x[5], x[10], x[15], x[6], x[7], x[8], x[9]])
    }

    /// One 64-byte Salsa20 keystream block.
    static func block(key: [UInt8], nonce: [UInt8], counter: UInt64) -> [UInt8] {
        var input = nonce
        for k in 0..<8 {
            input.append(UInt8(truncatingIfNeeded: counter >> UInt64(8 * k)))
        }
        let j = state(key: key, input: input)
        var x = j
        rounds(&x)
        var out = [UInt32](repeating: 0, count: 16)
        for i in 0..<16 {
            out[i] = x[i] &+ j[i]
        }
        return bytes(out)
    }
}

// MARK: - Poly1305 (26-bit limbs, after poly1305-donna)

enum Poly1305 {
    private static func le32(_ b: [UInt8], _ i: Int) -> UInt32 {
        return UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
    }

    /// The 16-byte tag of [message] under a one-time 32-byte [key].
    static func tag(key: [UInt8], message m: [UInt8]) -> [UInt8] {
        let mask: UInt32 = 0x3ff_ffff

        let r0 = UInt64(le32(key, 0) & 0x3ff_ffff)
        let r1 = UInt64((le32(key, 3) >> 2) & 0x3ff_ff03)
        let r2 = UInt64((le32(key, 6) >> 4) & 0x3ff_c0ff)
        let r3 = UInt64((le32(key, 9) >> 6) & 0x3f0_3fff)
        let r4 = UInt64((le32(key, 12) >> 8) & 0x00f_ffff)
        let s1 = r1 * 5
        let s2 = r2 * 5
        let s3 = r3 * 5
        let s4 = r4 * 5

        var h0: UInt32 = 0
        var h1: UInt32 = 0
        var h2: UInt32 = 0
        var h3: UInt32 = 0
        var h4: UInt32 = 0

        var offset = 0
        while offset < m.count {
            let n = min(16, m.count - offset)
            var block = [UInt8](repeating: 0, count: 16)
            for j in 0..<n {
                block[j] = m[offset + j]
            }
            var hibit: UInt32 = 1 << 24
            if n < 16 {
                block[n] = 1
                hibit = 0
            }

            h0 = h0 &+ (le32(block, 0) & mask)
            h1 = h1 &+ ((le32(block, 3) >> 2) & mask)
            h2 = h2 &+ ((le32(block, 6) >> 4) & mask)
            h3 = h3 &+ ((le32(block, 9) >> 6) & mask)
            h4 = h4 &+ ((le32(block, 12) >> 8) | hibit)

            let x0 = UInt64(h0)
            let x1 = UInt64(h1)
            let x2 = UInt64(h2)
            let x3 = UInt64(h3)
            let x4 = UInt64(h4)

            var d0 = x0 * r0
            d0 += x1 * s4
            d0 += x2 * s3
            d0 += x3 * s2
            d0 += x4 * s1
            var d1 = x0 * r1
            d1 += x1 * r0
            d1 += x2 * s4
            d1 += x3 * s3
            d1 += x4 * s2
            var d2 = x0 * r2
            d2 += x1 * r1
            d2 += x2 * r0
            d2 += x3 * s4
            d2 += x4 * s3
            var d3 = x0 * r3
            d3 += x1 * r2
            d3 += x2 * r1
            d3 += x3 * r0
            d3 += x4 * s4
            var d4 = x0 * r4
            d4 += x1 * r3
            d4 += x2 * r2
            d4 += x3 * r1
            d4 += x4 * r0

            var c = d0 >> 26
            h0 = UInt32(truncatingIfNeeded: d0) & mask
            d1 += c
            c = d1 >> 26
            h1 = UInt32(truncatingIfNeeded: d1) & mask
            d2 += c
            c = d2 >> 26
            h2 = UInt32(truncatingIfNeeded: d2) & mask
            d3 += c
            c = d3 >> 26
            h3 = UInt32(truncatingIfNeeded: d3) & mask
            d4 += c
            c = d4 >> 26
            h4 = UInt32(truncatingIfNeeded: d4) & mask
            h0 = h0 &+ UInt32(truncatingIfNeeded: c) &* 5
            let carry = h0 >> 26
            h0 &= mask
            h1 = h1 &+ carry

            offset += 16
        }

        // Fully carry h.
        var c = h1 >> 26
        h1 &= mask
        h2 = h2 &+ c
        c = h2 >> 26
        h2 &= mask
        h3 = h3 &+ c
        c = h3 >> 26
        h3 &= mask
        h4 = h4 &+ c
        c = h4 >> 26
        h4 &= mask
        h0 = h0 &+ c &* 5
        c = h0 >> 26
        h0 &= mask
        h1 = h1 &+ c

        // g = h + 5 - 2^130; use g when it does not underflow.
        var g0 = h0 &+ 5
        c = g0 >> 26
        g0 &= mask
        var g1 = h1 &+ c
        c = g1 >> 26
        g1 &= mask
        var g2 = h2 &+ c
        c = g2 >> 26
        g2 &= mask
        var g3 = h3 &+ c
        c = g3 >> 26
        g3 &= mask
        var g4 = h4 &+ c &- (1 << 26)

        let select = (g4 >> 31) &- 1 // all ones when g4 did not underflow
        g0 &= select
        g1 &= select
        g2 &= select
        g3 &= select
        g4 &= select
        let keep = ~select
        h0 = (h0 & keep) | g0
        h1 = (h1 & keep) | g1
        h2 = (h2 & keep) | g2
        h3 = (h3 & keep) | g3
        h4 = (h4 & keep) | g4

        // h mod 2^128, as four 32-bit words.
        let w0 = h0 | (h1 << 26)
        let w1 = (h1 >> 6) | (h2 << 20)
        let w2 = (h2 >> 12) | (h3 << 14)
        let w3 = (h3 >> 18) | (h4 << 8)

        // tag = (h + s) mod 2^128
        var f = UInt64(w0) + UInt64(le32(key, 16))
        let t0 = UInt32(truncatingIfNeeded: f)
        f = UInt64(w1) + UInt64(le32(key, 20)) + (f >> 32)
        let t1 = UInt32(truncatingIfNeeded: f)
        f = UInt64(w2) + UInt64(le32(key, 24)) + (f >> 32)
        let t2 = UInt32(truncatingIfNeeded: f)
        f = UInt64(w3) + UInt64(le32(key, 28)) + (f >> 32)
        let t3 = UInt32(truncatingIfNeeded: f)

        var out = [UInt8]()
        out.reserveCapacity(16)
        for w in [t0, t1, t2, t3] {
            out.append(UInt8(truncatingIfNeeded: w))
            out.append(UInt8(truncatingIfNeeded: w >> 8))
            out.append(UInt8(truncatingIfNeeded: w >> 16))
            out.append(UInt8(truncatingIfNeeded: w >> 24))
        }
        return out
    }
}

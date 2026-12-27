import XCTest
@testable import MiniSkydiveIOS

/// Cross-checks `SecureEnvelope` against golden vectors produced by the iCTRL
/// Python reference implementation (hmac/HMAC-SHA256 + PRF-CTR keystream).
final class SecureEnvelopeVectorTests: XCTestCase {

    // Fixed inputs shared with the Python generator.
    private let keyHex = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
    private let nonceHex = "00112233445566778899aabbccddeeff"
    private let ts = 1_767_225_600
    private let expectedTokenID = "630dcd29"
    private let expectedKEncReqHex = "5f97a343358e56043a544336ad5a371e8da014fa5f73cac9dea6c1b64c1e2260"
    private let expectedKEncRespHex = "b92847fb399e717d89a0f4304c99a284471f40dc16c70dc79e2db4debf8fe3a1"
    private let expectedKMacHex = "0c7f6d177823595594e2622b220f6edc2fbfe08e992f864a299a430f79f2f7d9"
    private let expectedKeystreamHex = "bec7f4929c0c6704ca22225f4c619a1de9c0c360363dd6d596537614ee33b7f75091a2873ca9728a710242ebe63b964772b17ca77d21abb8975477e2a77584f0acf8d4664050fc66b99fe8a765b6324dd7ecf36ac2a7c77a7a48124be5091f2b1205299e4efc221b0521a4219ac279fb3707b37c8b80330026e6113c695edb85"
    private let requestBodyString = "{\"jsonrpc\":\"2.0\",\"method\":\"tap\",\"params\":{\"x\":201.0,\"y\":215.0},\"id\":1}"
    private let expectedRequestCTBase64 = "xeWe4fNiFXSpABh9fk+qP8XirgVCVbmxtGlUYI9Dldty4cP1XcQBqEt5YJPEAaR3Q59Mi19YiYKlZULMlwio0sWc9lxxLQ=="
    private let expectedRequestTagHex = "623c75a5c6ff981606c9cc3af305b7390efb992e73be645fb6da7c2f5365bdc7"
    private let responseBodyString = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"message\":\"Tapped at (201, 215)\"}}"
    private let expectedResponseCTBase64 = "MaGR83q99s9Yg+TMcimiVTic5qSU+GN+SqmIjHf3xLYdQi7jYH8IjGAmVP1zO7LXGnt7Ra3F7+IbN1Pr++Fd1jWtrMc="
    private let expectedResponseTagHex = "93505913e5d65abf6d0518c176fd1cf40f3b084826edaee7ec75fb67a38fd2ae"
    private let longBodyString = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    private let expectedLongCTHex = "8ef6c6a1a8395133f21b433d2f05ff7bd9f1f1530208e0e2ae6a17768d57d29160a090b4089c44bd493b2389855ff32142804e9449149d8faf6d1680c411e1969cc9e6557465ca5181a689c506d2572be7ddc159f692f14d42717329866d7a4d22341bad7ac9142c3d18c543f9a61c9d0736814fbfb505371edf705e0a3abee3"

    private var key: Data { SecureEnvelope.data(hexString: keyHex)! }
    private var nonce: Data { SecureEnvelope.data(hexString: nonceHex)! }

    // MARK: - Primitives

    func testTokenIDMatchesPythonSHA256Prefix() {
        XCTAssertEqual(SecureEnvelope.tokenID(for: key), expectedTokenID)
    }

    func testDerivedKeysMatchPythonHMAC() {
        let kEncReq = SecureEnvelope.hmac(key, Data(SecureEnvelope.labelEncRequest.utf8) + nonce)
        let kEncResp = SecureEnvelope.hmac(key, Data(SecureEnvelope.labelEncResponse.utf8) + nonce)
        let kMac = SecureEnvelope.hmac(key, Data(SecureEnvelope.labelMac.utf8) + nonce)
        XCTAssertEqual(SecureEnvelope.hexString(kEncReq), expectedKEncReqHex)
        XCTAssertEqual(SecureEnvelope.hexString(kEncResp), expectedKEncRespHex)
        XCTAssertEqual(SecureEnvelope.hexString(kMac), expectedKMacHex)
    }

    func testKeystreamMatchesPythonFirstFourBlocks() {
        let kEncReq = SecureEnvelope.hmac(key, Data(SecureEnvelope.labelEncRequest.utf8) + nonce)
        let zeros = Data(repeating: 0, count: 128)
        let stream = SecureEnvelope.keystreamXOR(key: kEncReq, nonce: nonce, data: zeros)
        XCTAssertEqual(SecureEnvelope.hexString(stream), expectedKeystreamHex)
        XCTAssertEqual(stream.count, 128)
    }

    func testMultiBlockKeystreamMatchesPython() {
        // 128 bytes -> 4 keystream blocks (> 32 and > 64 byte bodies).
        let body = Data(longBodyString.utf8)
        XCTAssertEqual(body.count, 128)
        let kEncReq = SecureEnvelope.hmac(key, Data(SecureEnvelope.labelEncRequest.utf8) + nonce)
        let ct = SecureEnvelope.keystreamXOR(key: kEncReq, nonce: nonce, data: body)
        XCTAssertEqual(SecureEnvelope.hexString(ct), expectedLongCTHex)
        // XOR is its own inverse.
        let roundTrip = SecureEnvelope.keystreamXOR(key: kEncReq, nonce: nonce, data: ct)
        XCTAssertEqual(roundTrip, body)
    }

    func testKeystreamEmptyInput() {
        let out = SecureEnvelope.keystreamXOR(key: key, nonce: nonce, data: Data())
        XCTAssertEqual(out, Data())
    }

    // MARK: - Request envelope

    func testSealRequestMatchesPythonVector() throws {
        let envelope = SecureEnvelope.sealRequest(jsonBody: Data(requestBodyString.utf8),
                                                  key: key, nonce: nonce, ts: ts)
        XCTAssertEqual(envelope["v"] as? Int, 1)
        XCTAssertEqual(envelope["tok"] as? String, expectedTokenID)
        XCTAssertEqual(envelope["ts"] as? Int, ts)
        XCTAssertEqual(envelope["nonce"] as? String, nonceHex)
        XCTAssertEqual(envelope["ct"] as? String, expectedRequestCTBase64)
        XCTAssertEqual(envelope["tag"] as? String, expectedRequestTagHex)
        XCTAssertEqual(Set(envelope.keys), ["v", "tok", "ts", "nonce", "ct", "tag"])

        // The same envelope opens back to the exact plaintext.
        let opened = try SecureEnvelope.openRequest(envelope, key: key)
        XCTAssertEqual(opened, Data(requestBodyString.utf8))
    }

    func testOpenRequestRejectsTampering() throws {
        var envelope = SecureEnvelope.sealRequest(jsonBody: Data(requestBodyString.utf8),
                                                  key: key, nonce: nonce, ts: ts)

        // Tampered ciphertext (different valid base64) -> badTag.
        var ctBytes = Data(base64Encoded: expectedRequestCTBase64)!
        ctBytes[0] ^= 0x01
        var tamperedCT = envelope
        tamperedCT["ct"] = ctBytes.base64EncodedString()
        XCTAssertThrowsError(try SecureEnvelope.openRequest(tamperedCT, key: key)) { error in
            guard case SecureEnvelopeError.badTag = error else {
                return XCTFail("篡改 ct 应抛 badTag，实际：\(error)")
            }
        }

        // Tampered tag -> badTag.
        var tamperedTag = envelope
        var tag = SecureEnvelope.data(hexString: expectedRequestTagHex)!
        tag[0] ^= 0x80
        tamperedTag["tag"] = SecureEnvelope.hexString(tag)
        XCTAssertThrowsError(try SecureEnvelope.openRequest(tamperedTag, key: key)) { error in
            guard case SecureEnvelopeError.badTag = error else {
                return XCTFail("篡改 tag 应抛 badTag，实际：\(error)")
            }
        }

        // Wrong key -> badTag.
        let wrongKey = Data(repeating: 0x42, count: 32)
        XCTAssertThrowsError(try SecureEnvelope.openRequest(envelope, key: wrongKey)) { error in
            guard case SecureEnvelopeError.badTag = error else {
                return XCTFail("错误密钥应抛 badTag，实际：\(error)")
            }
        }

        // Tampered timestamp breaks the MAC.
        var tamperedTS = envelope
        tamperedTS["ts"] = ts + 1
        XCTAssertThrowsError(try SecureEnvelope.openRequest(tamperedTS, key: key)) { error in
            guard case SecureEnvelopeError.badTag = error else {
                return XCTFail("篡改 ts 应抛 badTag，实际：\(error)")
            }
        }

        // Malformed fields -> badEnvelope.
        var badBase64 = envelope
        badBase64["ct"] = "!!!not-base64!!!"
        XCTAssertThrowsError(try SecureEnvelope.openRequest(badBase64, key: key)) { error in
            guard case SecureEnvelopeError.badEnvelope = error else {
                return XCTFail("非法 base64 应抛 badEnvelope，实际：\(error)")
            }
        }
        var badHex = envelope
        badHex["tag"] = "zzzz"
        XCTAssertThrowsError(try SecureEnvelope.openRequest(badHex, key: key)) { error in
            guard case SecureEnvelopeError.badEnvelope = error else {
                return XCTFail("非法 hex tag 应抛 badEnvelope，实际：\(error)")
            }
        }
        var badNonce = envelope
        badNonce["nonce"] = "0011"
        XCTAssertThrowsError(try SecureEnvelope.openRequest(badNonce, key: key)) { error in
            guard case SecureEnvelopeError.badEnvelope = error else {
                return XCTFail("太短 nonce 应抛 badEnvelope，实际：\(error)")
            }
        }
        var negativeTS = envelope
        negativeTS["ts"] = -1
        XCTAssertThrowsError(try SecureEnvelope.openRequest(negativeTS, key: key)) { error in
            guard case SecureEnvelopeError.badEnvelope = error else {
                return XCTFail("负时间戳应抛 badEnvelope，实际：\(error)")
            }
        }
        var wrongVersion = envelope
        wrongVersion["v"] = 2
        XCTAssertThrowsError(try SecureEnvelope.openRequest(wrongVersion, key: key)) { error in
            guard case SecureEnvelopeError.badEnvelope = error else {
                return XCTFail("不支持的版本应抛 badEnvelope，实际：\(error)")
            }
        }
        // Silence unused mutation warnings for the first variable.
        envelope = tamperedCT
        XCTAssertThrowsError(try SecureEnvelope.openRequest(envelope, key: key))
    }

    func testOpenRequestRejectsInvalidUTF8() throws {
        let badPlaintext = Data([0xff, 0xfe, 0xfd, 0x80])
        let tokID = SecureEnvelope.tokenID(for: key)
        let tok4 = SecureEnvelope.data(hexString: tokID)!
        let kEncReq = SecureEnvelope.hmac(key, Data(SecureEnvelope.labelEncRequest.utf8) + nonce)
        let kMac = SecureEnvelope.hmac(key, Data(SecureEnvelope.labelMac.utf8) + nonce)
        let ct = SecureEnvelope.keystreamXOR(key: kEncReq, nonce: nonce, data: badPlaintext)
        let tag = SecureEnvelope.hmac(kMac, Data("v1".utf8) + tok4 + SecureEnvelope.be64(UInt64(ts)) + nonce + ct)
        let envelope: [String: Any] = [
            "v": 1,
            "tok": tokID,
            "ts": ts,
            "nonce": nonceHex,
            "ct": ct.base64EncodedString(),
            "tag": SecureEnvelope.hexString(tag),
        ]
        XCTAssertThrowsError(try SecureEnvelope.openRequest(envelope, key: key)) { error in
            guard case SecureEnvelopeError.notUTF8 = error else {
                return XCTFail("非法 UTF-8 应抛 notUTF8，实际：\(error)")
            }
        }
    }

    // MARK: - Response envelope

    func testSealResponseMatchesPythonVector() throws {
        let envelope = SecureEnvelope.sealResponse(jsonBody: Data(responseBodyString.utf8),
                                                   key: key, nonce: nonce, nonceHex: nonceHex)
        XCTAssertEqual(envelope["v"] as? Int, 1)
        XCTAssertEqual(envelope["nonce"] as? String, nonceHex)
        XCTAssertEqual(envelope["ct"] as? String, expectedResponseCTBase64)
        XCTAssertEqual(envelope["tag"] as? String, expectedResponseTagHex)
        XCTAssertEqual(Set(envelope.keys), ["v", "nonce", "ct", "tag"])

        let opened = try SecureEnvelope.openResponse(envelope, key: key, nonce: nonce)
        XCTAssertEqual(opened, Data(responseBodyString.utf8))
    }

    func testOpenResponseRejectsTampering() throws {
        let envelope = SecureEnvelope.sealResponse(jsonBody: Data(responseBodyString.utf8),
                                                   key: key, nonce: nonce, nonceHex: nonceHex)

        // Wrong key -> badTag.
        XCTAssertThrowsError(try SecureEnvelope.openResponse(envelope, key: Data(repeating: 7, count: 32), nonce: nonce)) { error in
            guard case SecureEnvelopeError.badTag = error else {
                return XCTFail("错误密钥应抛 badTag，实际：\(error)")
            }
        }

        // Tampered tag -> badTag.
        var tamperedTag = envelope
        var tag = SecureEnvelope.data(hexString: expectedResponseTagHex)!
        tag[31] ^= 0x01
        tamperedTag["tag"] = SecureEnvelope.hexString(tag)
        XCTAssertThrowsError(try SecureEnvelope.openResponse(tamperedTag, key: key, nonce: nonce)) { error in
            guard case SecureEnvelopeError.badTag = error else {
                return XCTFail("篡改 tag 应抛 badTag，实际：\(error)")
            }
        }

        // Tampered ciphertext -> badTag.
        var tamperedCT = envelope
        var ctBytes = Data(base64Encoded: expectedResponseCTBase64)!
        ctBytes[ctBytes.count - 1] ^= 0x01
        tamperedCT["ct"] = ctBytes.base64EncodedString()
        XCTAssertThrowsError(try SecureEnvelope.openResponse(tamperedCT, key: key, nonce: nonce)) { error in
            guard case SecureEnvelopeError.badTag = error else {
                return XCTFail("篡改 ct 应抛 badTag，实际：\(error)")
            }
        }

        // Different request nonce -> badEnvelope.
        let otherNonce = Data(repeating: 0xAA, count: 16)
        XCTAssertThrowsError(try SecureEnvelope.openResponse(envelope, key: key, nonce: otherNonce)) { error in
            guard case SecureEnvelopeError.badEnvelope = error else {
                return XCTFail("nonce 不一致应抛 badEnvelope，实际：\(error)")
            }
        }

        // Malformed fields -> badEnvelope.
        var badBase64 = envelope
        badBase64["ct"] = "@@@"
        XCTAssertThrowsError(try SecureEnvelope.openResponse(badBase64, key: key, nonce: nonce)) { error in
            guard case SecureEnvelopeError.badEnvelope = error else {
                return XCTFail("非法 base64 应抛 badEnvelope，实际：\(error)")
            }
        }
        var badTagHex = envelope
        badTagHex["tag"] = "not-hex!"
        XCTAssertThrowsError(try SecureEnvelope.openResponse(badTagHex, key: key, nonce: nonce)) { error in
            guard case SecureEnvelopeError.badEnvelope = error else {
                return XCTFail("非法 hex tag 应抛 badEnvelope，实际：\(error)")
            }
        }
        var missingNonce = envelope
        missingNonce["nonce"] = nil
        XCTAssertThrowsError(try SecureEnvelope.openResponse(missingNonce, key: key, nonce: nonce)) { error in
            guard case SecureEnvelopeError.badEnvelope = error else {
                return XCTFail("缺少 nonce 应抛 badEnvelope，实际：\(error)")
            }
        }
    }

    func testOpenResponseRejectsInvalidUTF8() {
        let badPlaintext = Data([0xc3, 0x28])
        let kEncResp = SecureEnvelope.hmac(key, Data(SecureEnvelope.labelEncResponse.utf8) + nonce)
        let kMac = SecureEnvelope.hmac(key, Data(SecureEnvelope.labelMac.utf8) + nonce)
        let ct = SecureEnvelope.keystreamXOR(key: kEncResp, nonce: nonce, data: badPlaintext)
        let tag = SecureEnvelope.hmac(kMac, Data("resp".utf8) + nonce + ct)
        let envelope: [String: Any] = [
            "v": 1,
            "nonce": nonceHex,
            "ct": ct.base64EncodedString(),
            "tag": SecureEnvelope.hexString(tag),
        ]
        XCTAssertThrowsError(try SecureEnvelope.openResponse(envelope, key: key, nonce: nonce)) { error in
            guard case SecureEnvelopeError.notUTF8 = error else {
                return XCTFail("非法 UTF-8 应抛 notUTF8，实际：\(error)")
            }
        }
    }

    // MARK: - Misc

    func testRandomNonceIs16BytesAndVaries() throws {
        let a = try XCTUnwrap(SecureEnvelope.randomNonce())
        let b = try XCTUnwrap(SecureEnvelope.randomNonce())
        XCTAssertEqual(a.count, 16)
        XCTAssertEqual(b.count, 16)
        XCTAssertNotEqual(a, b)
    }

    func testValidateTimestampWindow() throws {
        let exact = Date(timeIntervalSince1970: TimeInterval(ts))
        XCTAssertNoThrow(try SecureEnvelope.validateTimestamp(ts, now: exact))
        XCTAssertNoThrow(try SecureEnvelope.validateTimestamp(ts, now: exact.addingTimeInterval(119)))
        XCTAssertNoThrow(try SecureEnvelope.validateTimestamp(ts, now: exact.addingTimeInterval(-119)))
        XCTAssertThrowsError(try SecureEnvelope.validateTimestamp(ts, now: exact.addingTimeInterval(121))) { error in
            guard case SecureEnvelopeError.timestampSkew = error else {
                return XCTFail("时间偏差应抛 timestampSkew，实际：\(error)")
            }
        }
    }

    func testHexRoundTrip() {
        let data = Data([0x00, 0x0f, 0xa5, 0xff])
        XCTAssertEqual(SecureEnvelope.hexString(data), "000fa5ff")
        XCTAssertEqual(SecureEnvelope.data(hexString: "000FA5ff"), data)
        XCTAssertNil(SecureEnvelope.data(hexString: "0"))
        XCTAssertNil(SecureEnvelope.data(hexString: "zz"))
    }
}

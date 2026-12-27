// Adapted from iCTRL (https://github.com/OpenMinis/iCTRL, Apache-2.0, Copyright OpenMinis) — protocol v1 envelope
//
// iCTRL protocol v1 crypto primitives + envelope sealing/opening.
// Wire-compatible with the iCTRL runner's /rpc endpoint (same labels, same
// construction). All crypto on the request path is HMAC-SHA256 only:
//
//     K          = 32B token key
//     tok        = first 4 bytes of SHA256(K), 8 hex chars (lookup id only)
//     nonce      = 16 random bytes per request
//     ts         = unix seconds (server accepts |ts - now| <= 120)
//
//     K_enc_req  = HMAC(K, "ictrl-v1|enc-req"  || nonce)
//     K_enc_resp = HMAC(K, "ictrl-v1|enc-resp" || nonce)
//     K_mac      = HMAC(K, "ictrl-v1|mac"      || nonce)
//
//     keystream(Kx) = HMAC(Kx, nonce || be32(0)) || HMAC(Kx, nonce || be32(1)) || ...
//     ct  = plaintext XOR keystream(K_enc_req)
//     tag = HMAC(K_mac, "v1" || tok_4B || be64(ts) || nonce || ct)
//
//     response:
//     ct  = plaintext XOR keystream(K_enc_resp)
//     tag = HMAC(K_mac, "resp" || nonce || ct)          (same nonce as the request)
//
// Encrypt-then-MAC: the tag covers the ciphertext, so a forged body is rejected
// before any decryption happens.

import CryptoKit
import Foundation
import Security

enum SecureEnvelopeError: Error, LocalizedError, Equatable, Sendable {
    case badEnvelope(String)
    case badTag(String)
    case timestampSkew(String)
    case notUTF8(String)

    var errorDescription: String? {
        switch self {
        case .badEnvelope(let detail): return "信封格式错误：\(detail)"
        case .badTag(let detail): return "MAC 校验失败：\(detail)"
        case .timestampSkew(let detail): return "时间戳超出允许窗口：\(detail)"
        case .notUTF8(let detail): return "解密内容不是合法的 UTF-8：\(detail)"
        }
    }
}

enum SecureEnvelope {

    /// Domain-separation labels. Changing these breaks the wire protocol.
    static let labelMac = "ictrl-v1|mac"
    static let labelEncRequest = "ictrl-v1|enc-req"
    static let labelEncResponse = "ictrl-v1|enc-resp"

    /// Requests older/newer than this are rejected by the server (replay + clock-skew bound).
    static let timestampWindow: TimeInterval = 120

    static let keyLength = 32
    static let nonceLength = 16

    // MARK: - Primitives

    static func hmac(_ key: Data, _ data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    /// Constant-time tag verification.
    static func tagMatches(_ tag: Data, message: Data, key: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: message, using: SymmetricKey(data: key))
    }

    /// PRF-CTR stream cipher: keystream_i = HMAC-SHA256(key, nonce || be32(i)).
    static func keystreamXOR(key: Data, nonce: Data, data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        var stream = Data(capacity: data.count + 32)
        var counter: UInt32 = 0
        while stream.count < data.count {
            stream.append(hmac(key, nonce + be32(counter)))
            counter &+= 1
        }
        return Data(zip(data, stream).map { $0 ^ $1 })
    }

    static func be32(_ value: UInt32) -> Data {
        var be = value.bigEndian
        return Data(bytes: &be, count: 4)
    }

    static func be64(_ value: UInt64) -> Data {
        var be = value.bigEndian
        return Data(bytes: &be, count: 8)
    }

    /// The lookup id derived from a key: first 4 bytes of SHA256(K), lowercase hex (8 chars).
    static func tokenID(for key: Data) -> String {
        hexString(Data(SHA256.hash(data: key)).prefix(4))
    }

    static func randomBytes(_ count: Int) -> Data? {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes)
    }

    /// 16 random bytes for one request envelope.
    static func randomNonce() -> Data? {
        randomBytes(nonceLength)
    }

    // MARK: - Hex helpers (kept local to avoid colliding with other module helpers)

    static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func data(hexString hex: String) -> Data? {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let hi = hexNibble(chars[index]), let lo = hexNibble(chars[index + 1]) else { return nil }
            bytes.append((hi << 4) | lo)
            index += 2
        }
        return Data(bytes)
    }

    private static func hexNibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48            // 0-9
        case 65...70: return c - 55            // A-F
        case 97...102: return c - 87           // a-f
        default: return nil
        }
    }

    // MARK: - Envelope sealing

    /// Seal a JSON-RPC request body as a v1 request envelope:
    /// `{v:1, tok, ts, nonce, ct, tag}`.
    static func sealRequest(jsonBody: Data, key: Data, nonce: Data, ts: Int) -> [String: Any] {
        let tok = tokenID(for: key)
        let tok4 = data(hexString: tok) ?? Data()
        let kEncReq = hmac(key, Data(labelEncRequest.utf8) + nonce)
        let kMac = hmac(key, Data(labelMac.utf8) + nonce)
        let ct = keystreamXOR(key: kEncReq, nonce: nonce, data: jsonBody)
        let signed = Data("v1".utf8) + tok4 + be64(UInt64(max(ts, 0))) + nonce + ct
        let tag = hmac(kMac, signed)
        return [
            "v": 1,
            "tok": tok,
            "ts": ts,
            "nonce": hexString(nonce),
            "ct": ct.base64EncodedString(),
            "tag": hexString(tag),
        ]
    }

    /// Seal a JSON-RPC response body under the request's nonce with the response-direction key:
    /// `{v:1, nonce, ct, tag}`.
    static func sealResponse(jsonBody: Data, key: Data, nonce: Data, nonceHex: String) -> [String: Any] {
        let kMac = hmac(key, Data(labelMac.utf8) + nonce)
        let kEncResp = hmac(key, Data(labelEncResponse.utf8) + nonce)
        let ct = keystreamXOR(key: kEncResp, nonce: nonce, data: jsonBody)
        let tag = hmac(kMac, Data("resp".utf8) + nonce + ct)
        return [
            "v": 1,
            "nonce": nonceHex,
            "ct": ct.base64EncodedString(),
            "tag": hexString(tag),
        ]
    }

    // MARK: - Envelope opening

    /// True if the JSON object looks like a v1 request envelope.
    static func looksLikeEnvelope(_ obj: [String: Any]) -> Bool {
        intValue(obj["v"]) == 1 && obj["tok"] is String && obj["ct"] is String
    }

    /// Parse the timestamp out of a request envelope (for callers that want to
    /// enforce the skew window before/after verifying the tag).
    static func requestTimestamp(_ envelope: [String: Any]) -> Int? {
        guard let ts = intValue(envelope["ts"]), ts >= 0 else { return nil }
        return ts
    }

    /// Throws `.timestampSkew` when `ts` is outside ±`timestampWindow` of `now`.
    static func validateTimestamp(_ ts: Int, now: Date = Date()) throws {
        if abs(now.timeIntervalSince1970 - Double(ts)) > timestampWindow {
            throw SecureEnvelopeError.timestampSkew("时间戳偏差超过 \(Int(timestampWindow)) 秒")
        }
    }

    /// Verifies a request envelope's tag and decrypts its body.
    /// Timestamp-window validation is the caller's responsibility (see `validateTimestamp`),
    /// because replay/skew policy belongs to the server side.
    static func openRequest(_ envelope: [String: Any], key: Data) throws -> Data {
        if let v = intValue(envelope["v"]), v != 1 {
            throw SecureEnvelopeError.badEnvelope("不支持的协议版本 v=\(v)")
        }
        guard let tokId = envelope["tok"] as? String,
              let ts = intValue(envelope["ts"]), ts >= 0,
              let nonceHex = envelope["nonce"] as? String,
              let ctB64 = envelope["ct"] as? String,
              let tagHex = envelope["tag"] as? String,
              let nonce = data(hexString: nonceHex), nonce.count == nonceLength,
              let ct = Data(base64Encoded: ctB64),
              let tag = data(hexString: tagHex), tag.count == 32,
              let tok4 = data(hexString: tokId), tok4.count == 4 else {
            throw SecureEnvelopeError.badEnvelope("请求信封字段格式错误")
        }
        let kMac = hmac(key, Data(labelMac.utf8) + nonce)
        let signed = Data("v1".utf8) + tok4 + be64(UInt64(ts)) + nonce + ct
        guard tagMatches(tag, message: signed, key: kMac) else {
            throw SecureEnvelopeError.badTag("请求 MAC 校验失败")
        }
        let kEncReq = hmac(key, Data(labelEncRequest.utf8) + nonce)
        let plaintext = keystreamXOR(key: kEncReq, nonce: nonce, data: ct)
        guard String(data: plaintext, encoding: .utf8) != nil else {
            throw SecureEnvelopeError.notUTF8("请求解密内容不是合法的 UTF-8")
        }
        return plaintext
    }

    /// Verifies a response envelope's tag (against the request nonce) and decrypts its body.
    static func openResponse(_ envelope: [String: Any], key: Data, nonce: Data) throws -> Data {
        if let v = intValue(envelope["v"]), v != 1 {
            throw SecureEnvelopeError.badEnvelope("不支持的协议版本 v=\(v)")
        }
        guard let nonceHex = envelope["nonce"] as? String,
              let envNonce = data(hexString: nonceHex), envNonce.count == nonceLength else {
            throw SecureEnvelopeError.badEnvelope("响应信封缺少有效的 nonce")
        }
        guard envNonce == nonce else {
            throw SecureEnvelopeError.badEnvelope("响应 nonce 与请求不一致")
        }
        guard let ctB64 = envelope["ct"] as? String,
              let ct = Data(base64Encoded: ctB64),
              let tagHex = envelope["tag"] as? String,
              let tag = data(hexString: tagHex), tag.count == 32 else {
            throw SecureEnvelopeError.badEnvelope("响应信封字段格式错误")
        }
        let kMac = hmac(key, Data(labelMac.utf8) + nonce)
        guard tagMatches(tag, message: Data("resp".utf8) + nonce + ct, key: kMac) else {
            throw SecureEnvelopeError.badTag("响应 MAC 校验失败")
        }
        let kEncResp = hmac(key, Data(labelEncResponse.utf8) + nonce)
        let plaintext = keystreamXOR(key: kEncResp, nonce: nonce, data: ct)
        guard String(data: plaintext, encoding: .utf8) != nil else {
            throw SecureEnvelopeError.notUTF8("响应解密内容不是合法的 UTF-8")
        }
        return plaintext
    }

    // MARK: - Number helpers

    /// JSONSerialization bridges JSON numbers to NSNumber; accept Int/Double/NSNumber uniformly.
    private static func intValue(_ any: Any?) -> Int? {
        if let n = any as? NSNumber {
            // Reject booleans masquerading as numbers.
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            let d = n.doubleValue
            guard d.isFinite, d == d.rounded(), abs(d) <= 9_007_199_254_740_992 else { return nil }
            return n.intValue
        }
        if let i = any as? Int { return i }
        return nil
    }
}

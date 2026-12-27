import XCTest
@testable import MiniSkydiveIOS

final class ASRClientTests: XCTestCase {
    private var session: URLSession!
    private var client: OpenAICompatibleASRClient!

    override func setUp() {
        super.setUp()
        W3URLProtocol.reset()
        session = w3MakeTestSession()
        client = OpenAICompatibleASRClient(session: session)
    }

    override func tearDown() {
        session?.invalidateAndCancel()
        W3URLProtocol.reset()
        client = nil
        session = nil
        super.tearDown()
    }

    private func makeSettings(
        baseURL: String = "https://asr.test/v1",
        apiKey: String = "asr-key",
        model: String = "whisper-large-v3",
        language: String = "zh"
    ) -> ASRSettings {
        ASRSettings(provider: .openAICompatible, enabled: true, baseURL: baseURL, apiKey: apiKey, model: model, language: language)
    }

    // MARK: - Multipart + JSON response

    func testTranscribeBuildsMultipartAndParsesJSON() async throws {
        // 含非 UTF-8 字节的二进制音频，验证原样写入 multipart。
        let audio = Data([0x00, 0x01, 0x02, 0xFE, 0xFF, 0xAB, 0xCD, 0x41, 0x42])
        let responseBody = try JSONSerialization.data(withJSONObject: ["text": "你好"])
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [responseBody])
        }

        let text = try await client.transcribe(
            audio: audio,
            filename: "task.m4a",
            settings: makeSettings(apiKey: "  asr-key  ", model: "whisper-large-v3", language: "zh")
        )
        XCTAssertEqual(text, "你好")

        let request = try XCTUnwrap(W3URLProtocol.capturedRequests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://asr.test/v1/audio/transcriptions")
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.header("Authorization"), "Bearer asr-key", "Authorization 应使用去空白后的 key")

        let contentType = try XCTUnwrap(request.header("Content-Type"))
        XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary="), "Content-Type 应为 multipart/form-data：\(contentType)")
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        XCTAssertFalse(boundary.isEmpty)

        let body = try XCTUnwrap(request.body, "multipart 请求体不应为空")
        let bodyText = String(decoding: body, as: UTF8.self)

        XCTAssertTrue(bodyText.contains("--\(boundary)\r\n"), "应包含 boundary 分隔行")
        XCTAssertTrue(bodyText.contains("Content-Disposition: form-data; name=\"file\"; filename=\"task.m4a\""))
        XCTAssertTrue(bodyText.contains("Content-Type: audio/mp4"), "m4a 文件的 Content-Type 应为 audio/mp4")
        XCTAssertTrue(bodyText.contains("Content-Disposition: form-data; name=\"model\""))
        XCTAssertTrue(bodyText.contains("whisper-large-v3"))
        XCTAssertTrue(bodyText.contains("Content-Disposition: form-data; name=\"language\""))
        XCTAssertTrue(bodyText.contains("\r\n\r\nzh\r\n"))
        XCTAssertTrue(bodyText.hasSuffix("--\(boundary)--\r\n"), "multipart 应以结束 boundary 收尾")

        XCTAssertNotNil(body.range(of: audio), "multipart 请求体应原样包含音频字节")
        // 音频字节应位于 file part 内，且最后一个结束 boundary 之后无多余数据。
        let fileHeader = Data("Content-Disposition: form-data; name=\"file\"; filename=\"task.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8)
        let headerRange = try XCTUnwrap(body.range(of: fileHeader))
        let audioRange = try XCTUnwrap(body.range(of: audio))
        XCTAssertGreaterThanOrEqual(audioRange.lowerBound, headerRange.upperBound, "音频字节应紧跟在 file part 头部之后")
    }

    // MARK: - Plain text response / wav / no key / default language fallback

    func testPlainTextResponseReturnedAsIsAndNoAuthorizationWithoutKey() async throws {
        let audio = Data([0x11, 0x22, 0x33, 0x44])
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "text/plain"],
                chunks: [Data("  你好 世界\n\n".utf8)]
            )
        }

        let text = try await client.transcribe(
            audio: audio,
            filename: "note.wav",
            settings: makeSettings(
                baseURL: "http://localhost:11434/v1/",
                apiKey: "",
                model: "whisper-1",
                language: ""
            )
        )
        XCTAssertEqual(text, "你好 世界", "纯文本响应应去首尾空白后原样返回")

        let request = try XCTUnwrap(W3URLProtocol.capturedRequests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://localhost:11434/v1/audio/transcriptions")
        XCTAssertNil(request.header("Authorization"), "ASR API Key 为空时不应带 Authorization 头")

        let body = try XCTUnwrap(request.body)
        let bodyText = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(bodyText.contains("Content-Disposition: form-data; name=\"file\"; filename=\"note.wav\""))
        XCTAssertTrue(bodyText.contains("Content-Type: audio/wav"), "wav 文件的 Content-Type 应为 audio/wav")
        XCTAssertFalse(bodyText.contains("name=\"language\""), "language 为空时不应附加 language 字段")
    }

    // MARK: - Errors

    func testTranscribeHTTPErrorWithJSONBody() async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "error": ["message": "Incorrect API key provided"]
        ])
        W3URLProtocol.configure { _ in
            W3StubResponse(statusCode: 401, headers: ["Content-Type": "application/json"], chunks: [body])
        }
        do {
            _ = try await client.transcribe(
                audio: Data([1, 2, 3]),
                filename: "task.m4a",
                settings: makeSettings()
            )
            XCTFail("401 应抛错")
        } catch let error as ASRError {
            XCTAssertEqual(error, .http(status: 401, message: "Incorrect API key provided"))
            let description = error.errorDescription ?? ""
            XCTAssertTrue(description.contains("Incorrect API key provided"))
            XCTAssertTrue(description.contains("401"))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testTranscribeHTTPErrorWithPlainBody() async {
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 500,
                headers: ["Content-Type": "text/plain"],
                chunks: [Data("service down".utf8)]
            )
        }
        do {
            _ = try await client.transcribe(
                audio: Data([1, 2, 3]),
                filename: "task.m4a",
                settings: makeSettings()
            )
            XCTFail("500 应抛错")
        } catch let error as ASRError {
            XCTAssertEqual(error, .http(status: 500, message: "HTTP 500: service down"))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testTranscribeEmptyAudioThrowsEmptyResponse() async {
        do {
            _ = try await client.transcribe(
                audio: Data(),
                filename: "task.m4a",
                settings: makeSettings()
            )
            XCTFail("空音频应抛错")
        } catch let error as ASRError {
            XCTAssertEqual(error, .emptyResponse("没有录到声音"))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
        XCTAssertTrue(W3URLProtocol.capturedRequests.isEmpty, "空音频不应发出网络请求")
    }

    func testTranscribeNotConfiguredWhenBaseURLEmpty() async {
        do {
            _ = try await client.transcribe(
                audio: Data([1, 2, 3]),
                filename: "task.m4a",
                settings: makeSettings(baseURL: "   ")
            )
            XCTFail("未配置应抛错")
        } catch let error as ASRError {
            XCTAssertEqual(error, .notConfigured)
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
        XCTAssertTrue(W3URLProtocol.capturedRequests.isEmpty)
    }

    func testTranscribeMalformedJSONResponseThrowsDecoding() async {
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [Data("{not valid json".utf8)]
            )
        }
        do {
            _ = try await client.transcribe(
                audio: Data([1, 2, 3]),
                filename: "task.m4a",
                settings: makeSettings()
            )
            XCTFail("非法 JSON 应抛 decoding")
        } catch let error as ASRError {
            guard case .decoding = error else {
                XCTFail("应为 ASRError.decoding，实际：\(error)")
                return
            }
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    func testTranscribeNetworkErrorMapsToNetwork() async {
        W3URLProtocol.configure { _ in
            W3StubResponse(error: URLError(.timedOut))
        }
        do {
            _ = try await client.transcribe(
                audio: Data([1, 2, 3]),
                filename: "task.m4a",
                settings: makeSettings()
            )
            XCTFail("网络错误应抛错")
        } catch let error as ASRError {
            guard case .network = error else {
                XCTFail("应为 ASRError.network，实际：\(error)")
                return
            }
            XCTAssertTrue((error.errorDescription ?? "").hasPrefix("网络错误："))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
    }

    // MARK: - URL resolution via transcribe

    func testTranscribeResolvesHostOnlyBaseURL() async throws {
        W3URLProtocol.configure { _ in
            W3StubResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [Data("{\"text\":\"ok\"}".utf8)]
            )
        }
        _ = try await client.transcribe(
            audio: Data([1, 2, 3]),
            filename: "task.m4a",
            settings: makeSettings(baseURL: "http://192.168.1.5:11434", apiKey: "")
        )
        let request = try XCTUnwrap(W3URLProtocol.capturedRequests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://192.168.1.5:11434/v1/audio/transcriptions")
    }
}

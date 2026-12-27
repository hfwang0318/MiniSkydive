import Foundation

/// OpenAI 兼容的云端语音识别客户端（`/audio/transcriptions`，multipart/form-data）。
/// 行为对齐 Android `OpenAICompatibleClient.transcribeWav` 的请求/响应约定，并适配录音文件（m4a 等）。
final class OpenAICompatibleASRClient: ASRService, @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession = OpenAICompatibleASRClient.makeDefaultSession()) {
        self.session = session
    }

    /// ephemeral、无缓存；请求超时 60s、资源 180s；保留系统默认代理配置。
    static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 180
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.httpAdditionalHeaders = ["Accept-Language": "zh-CN"]
        return URLSession(configuration: config)
    }

    /// 由用户填写的 Base URL / 完整端点推导 `/audio/transcriptions` 地址（对齐 Kotlin `resolveAudioTranscriptionsUrl`）。
    static func resolveAudioTranscriptionsURL(baseOrEndpoint: String) -> URL? {
        var trimmed = baseOrEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.isEmpty {
            return validatedURL(string: "https://api.openai.com/v1/audio/transcriptions")
        }
        if trimmed.hasSuffix("/audio/transcriptions") {
            return validatedURL(string: trimmed)
        }
        guard var components = URLComponents(string: trimmed) else { return nil }
        let path = components.path
        if path.isEmpty || path == "/" {
            components.path = "/v1/audio/transcriptions"
        } else {
            components.path = path + "/audio/transcriptions"
        }
        return validated(components.url)
    }

    private static func validatedURL(string: String) -> URL? {
        guard let url = URL(string: string) else { return nil }
        return validated(url)
    }

    private static func validated(_ url: URL?) -> URL? {
        guard let url,
              let scheme = url.scheme, !scheme.isEmpty,
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    // MARK: - ASRService

    func transcribe(audio: Data, filename: String, settings: ASRSettings) async throws -> String {
        guard !audio.isEmpty else {
            throw ASRError.emptyResponse("没有录到声音")
        }
        guard settings.isConfigured else {
            throw ASRError.notConfigured
        }
        guard let url = Self.resolveAudioTranscriptionsURL(baseOrEndpoint: settings.baseURL) else {
            throw ASRError.invalidURL(settings.baseURL)
        }

        let rawModel = Self.sanitizeHeaderValue(settings.model)
        let model = rawModel.isEmpty ? "whisper-1" : rawModel
        let language = Self.sanitizeHeaderValue(settings.language)
        let apiKey = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let boundary = "MiniSkydive-\(UUID().uuidString)"
        let body = Self.buildMultipartBody(
            audio: audio,
            filename: filename,
            model: model,
            language: language,
            boundary: boundary
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        // 参考 Android 读超时 65s。
        request.timeoutInterval = 65
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        if Task.isCancelled { throw ASRError.cancelled }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw Self.mapError(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw ASRError.network("无效的 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw ASRError.http(
                status: http.statusCode,
                message: Self.formatHttpError(status: http.statusCode, body: bodyText)
            )
        }

        let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.hasPrefix("{") {
            return raw
        }
        guard let json = try? JSONSerialization.jsonObject(with: Data(raw.utf8)),
              let obj = json as? [String: Any] else {
            throw ASRError.decoding("语音识别响应不是有效的 JSON")
        }
        if let errorValue = obj["error"], !(errorValue is NSNull) {
            let message: String
            if let dict = errorValue as? [String: Any], let m = dict["message"] as? String {
                message = m
            } else if let s = errorValue as? String {
                message = s
            } else {
                message = "未知错误"
            }
            throw ASRError.http(status: http.statusCode, message: message)
        }
        let text = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text
    }

    // MARK: - Multipart body

    static func buildMultipartBody(
        audio: Data,
        filename: String,
        model: String,
        language: String,
        boundary: String
    ) -> Data {
        let safeFilename = sanitizeFilename(filename)
        let safeModel = sanitizeHeaderValue(model)
        let safeLanguage = sanitizeHeaderValue(language)

        var body = Data()
        func appendText(_ text: String) {
            body.append(Data(text.utf8))
        }
        appendText("--\(boundary)\r\n")
        appendText("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeFilename)\"\r\n")
        appendText("Content-Type: \(audioMimeType(for: safeFilename))\r\n\r\n")
        body.append(audio)
        appendText("\r\n")
        appendText("--\(boundary)\r\n")
        appendText("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
        appendText("\(safeModel)\r\n")
        if !safeLanguage.isEmpty {
            appendText("--\(boundary)\r\n")
            appendText("Content-Disposition: form-data; name=\"language\"\r\n\r\n")
            appendText("\(safeLanguage)\r\n")
        }
        appendText("--\(boundary)--\r\n")
        return body
    }

    static func audioMimeType(for filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "m4a", "mp4":
            return "audio/mp4"
        case "wav":
            return "audio/wav"
        case "mp3":
            return "audio/mpeg"
        case "caf":
            return "audio/x-caf"
        case "aac":
            return "audio/aac"
        case "ogg":
            return "audio/ogg"
        case "webm":
            return "audio/webm"
        case "flac":
            return "audio/flac"
        default:
            return "audio/mp4"
        }
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: "\"", with: "")
        value = value.replacingOccurrences(of: "\r", with: "")
        value = value.replacingOccurrences(of: "\n", with: "")
        return value.isEmpty ? "recording.m4a" : value
    }

    private static func sanitizeHeaderValue(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.replacingOccurrences(of: "\r", with: "")
        value = value.replacingOccurrences(of: "\n", with: "")
        return value
    }

    // MARK: - Error helpers

    static func formatHttpError(status: Int, body: String?) -> String {
        let trimmed = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"),
           let raw = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)),
           let obj = raw as? [String: Any] {
            var candidate: String?
            if let errorDict = obj["error"] as? [String: Any], let message = errorDict["message"] as? String {
                candidate = message
            }
            if candidate?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                if let topMessage = obj["message"] as? String {
                    candidate = topMessage
                } else if let errorString = obj["error"] as? String {
                    candidate = errorString
                }
            }
            if let message = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
                return String(message.prefix(180))
            }
        }
        if !trimmed.isEmpty {
            return "HTTP \(status): \(String(trimmed.prefix(160)))"
        }
        return "HTTP \(status)"
    }

    static func mapError(_ error: Error) -> ASRError {
        if let asrError = error as? ASRError { return asrError }
        if error is CancellationError { return .cancelled }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return .cancelled }
            return .network(urlError.localizedDescription)
        }
        if Task.isCancelled { return .cancelled }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return .cancelled
        }
        return .network(error.localizedDescription)
    }
}

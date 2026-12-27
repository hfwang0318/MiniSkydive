import Foundation

struct ChatMessage: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case system, user, assistant }
    var role: Role
    var text: String
    var imageJPEGBase64: String?     // 非 nil 时 LLM 请求按多模态 content 数组发送（text + image_url data URL）

    init(role: Role, text: String, imageJPEGBase64: String? = nil) {
        self.role = role
        self.text = text
        self.imageJPEGBase64 = imageJPEGBase64
    }
}

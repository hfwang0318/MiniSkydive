import Foundation

protocol ScreenshotSource: Sendable {
    func captureScreenshot() async throws -> ScreenSnapshot
}

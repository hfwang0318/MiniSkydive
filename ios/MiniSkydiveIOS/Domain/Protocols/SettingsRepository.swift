import Foundation

protocol SettingsRepository: AnyObject {
    func load() -> AppSettings
    func save(_ settings: AppSettings)
}

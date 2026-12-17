import Foundation

/// Свой UserDefaults на каждый тест, чтобы тесты не трогали настройки приложения и друг друга.
func makeTestDefaults() -> UserDefaults {
    let name = "zorko.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name) ?? .standard
    defaults.removePersistentDomain(forName: name)
    return defaults
}

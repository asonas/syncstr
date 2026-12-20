import XCTest

extension XCUIApplication {
    /// UI tests assert Japanese labels, so every launch path starts in Japanese.
    static let japaneseLaunchArguments = ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
}

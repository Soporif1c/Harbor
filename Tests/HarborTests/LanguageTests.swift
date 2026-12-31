import Observation
import XCTest
@testable import Harbor

final class LanguageTests: XCTestCase {
    func testSystemAndFallback() {
        for code in ["ru", "ru_RU", "ru-KZ", "ru-Cyrl-RU"] {
            XCTAssertEqual(LanguageChoice.system.resolved(preferred: [code, "en"]), .russian)
        }
        for list in [[], ["en-GB", "ru"], ["de-DE", "ru"], ["fr"]] {
            XCTAssertEqual(LanguageChoice.system.resolved(preferred: list), .english)
        }
    }

    func testChoiceSurvivesRelaunchAndCanReturnToSystem() throws {
        let suite = "Harbor.Language." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let settings = LanguageSettings(defaults: store, preferred: { ["ru-RU"] })
        XCTAssertEqual(settings.choice, .system)
        XCTAssertEqual(settings.text("Settings", "Настройки"), "Настройки")
        settings.choice = .english
        let next = LanguageSettings(defaults: store, preferred: { ["ru-RU"] })
        XCTAssertEqual(next.locale.identifier, "en")
        XCTAssertEqual(next.text("Settings", "Настройки"), "Settings")
        next.choice = .russian
        XCTAssertEqual(LanguageSettings(defaults: store, preferred: { ["en"] }).language, .russian)
        next.choice = .system
        XCTAssertEqual(next.language, .russian)
        XCTAssertEqual(LanguageSettings(defaults: store, preferred: { ["en"] }).language, .english)
    }

    func testChangingLanguageInvalidatesObservedLabels() throws {
        let suite = "Harbor.Language." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let settings = LanguageSettings(defaults: store, preferred: { ["en-US"] })
        let changed = expectation(description: "UI invalidated")
        let label = withObservationTracking {
            settings.text("Overview", "Обзор")
        } onChange: {
            changed.fulfill()
        }
        XCTAssertEqual(label, "Overview")
        settings.choice = .russian
        wait(for: [changed], timeout: 1)
        XCTAssertEqual(settings.text("Overview", "Обзор"), "Обзор")
    }
}

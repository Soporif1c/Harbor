import Foundation
import Observation

enum LanguageChoice: String {
    case system, english = "en", russian = "ru"

    func resolved(preferred: [String]) -> LanguageChoice {
        guard self == .system else { return self }
        guard let first = preferred.first else { return .english }
        let primary = Locale(identifier: first).language.languageCode?.identifier
        return primary == "ru" ? .russian : .english
    }
}

// Read the preference on demand, including for errors produced on worker queues.
// Observation invalidates SwiftUI labels without rebuilding live terminal sessions.
final class LanguageSettings: Observable {
    static let shared = LanguageSettings()
    private let registrar = ObservationRegistrar()
    private let defaults: UserDefaults
    private let preferred: () -> [String]
    private let key = "interfaceLanguage"

    init(defaults: UserDefaults = .standard, preferred: @escaping () -> [String] = { Locale.preferredLanguages }) {
        self.defaults = defaults
        self.preferred = preferred
    }

    var choice: LanguageChoice {
        get {
            registrar.access(self, keyPath: \.choice)
            return defaults.string(forKey: key).flatMap(LanguageChoice.init(rawValue:)) ?? .system
        }
        set {
            guard newValue != choice else { return }
            registrar.withMutation(of: self, keyPath: \.choice) {
                defaults.set(newValue.rawValue, forKey: key)
            }
        }
    }

    var language: LanguageChoice {
        let selection = choice
        return selection == .system ? selection.resolved(preferred: preferred()) : selection
    }

    var locale: Locale { Locale(identifier: language.rawValue) }

    func text(_ english: String, _ russian: String) -> String {
        language == .russian ? russian : english
    }
}

func L(_ english: String, _ russian: String) -> String {
    LanguageSettings.shared.text(english, russian)
}

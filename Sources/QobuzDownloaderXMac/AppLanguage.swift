import Foundation

enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case automatic
    case english
    case chinese
    case french
    case german
    case italian
    case japanese
    case korean
    case portuguese
    case russian
    case spanish

    var id: String { rawValue }

    /// English is always first, followed by the remaining languages in
    /// alphabetical order by their English names.
    static let supported: [AppLanguage] = [
        .english, .chinese, .french, .german, .italian,
        .japanese, .korean, .portuguese, .russian, .spanish
    ]

    var displayName: String {
        switch self {
        case .automatic: "Автоматический выбор"
        case .english: "English"
        case .chinese: "Chinese"
        case .french: "French"
        case .german: "German"
        case .italian: "Italian"
        case .japanese: "Japanese"
        case .korean: "Korean"
        case .portuguese: "Portuguese"
        case .russian: "Russian"
        case .spanish: "Spanish"
        }
    }

    var localeIdentifier: String {
        switch self {
        case .automatic: Self.systemPreferred.localeIdentifier
        case .english: "en"
        case .chinese: "zh-Hans"
        case .french: "fr"
        case .german: "de"
        case .italian: "it"
        case .japanese: "ja"
        case .korean: "ko"
        case .portuguese: "pt-BR"
        case .russian: "ru"
        case .spanish: "es"
        }
    }

    var resolvedLocale: Locale { Locale(identifier: localeIdentifier) }

    private var systemCodes: [String] {
        switch self {
        case .automatic: []
        case .english: ["en"]
        case .chinese: ["zh"]
        case .french: ["fr"]
        case .german: ["de"]
        case .italian: ["it"]
        case .japanese: ["ja"]
        case .korean: ["ko"]
        case .portuguese: ["pt"]
        case .russian: ["ru"]
        case .spanish: ["es"]
        }
    }

    static var systemPreferred: AppLanguage {
        for identifier in Locale.preferredLanguages {
            let locale = Locale(identifier: identifier)
            let code = locale.language.languageCode?.identifier
                ?? identifier.split(separator: "-").first.map(String.init)
                ?? identifier
            if let match = supported.first(where: { $0.systemCodes.contains(code) }) {
                return match
            }
        }
        return .english
    }
}


enum L10n {
    nonisolated(unsafe) static var language: AppLanguage = .automatic

    static func string(_ key: String) -> String {
        let bundle = bundle(for: language)
        return bundle.localizedString(forKey: key, value: key, table: "Localizable")
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), arguments: arguments)
    }

    static func trackCount(_ count: Int) -> String {
        if language == .russian {
            if (11...14).contains(count % 100) { return "\(count) треков" }
            return switch count % 10 {
            case 1: "\(count) трек"
            case 2...4: "\(count) трека"
            default: "\(count) треков"
            }
        }
        return count == 1 ? string("1 track") : format("%ld tracks", count)
    }

    private static func bundle(for language: AppLanguage) -> Bundle {
        for identifier in [language.localeIdentifier] {
            if let path = Bundle.main.path(forResource: identifier, ofType: "lproj"),
               let bundle = Bundle(path: path) {
                return bundle
            }
        }
        return Bundle.main
    }
}

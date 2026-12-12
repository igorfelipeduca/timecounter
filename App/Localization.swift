import AppKit
import Foundation

/// The app's language. English unless the person picked another one in Preferences.
enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case portuguese = "pt-BR"
    case spanish = "es"

    var id: String { rawValue }

    /// Each language in its own words, so anyone finds theirs whatever language the app is in.
    var name: String {
        switch self {
        case .english: "English"
        case .portuguese: "Português"
        case .spanish: "Español"
        }
    }

    static var current: AppLanguage {
        UserDefaults.standard.string(forKey: "language").flatMap(AppLanguage.init) ?? .english
    }

    /// Makes the app's strings follow `current`. Runs before any view, since the bundle keeps the language it starts with.
    static func applySaved() {
        UserDefaults.standard.set([current.rawValue], forKey: "AppleLanguages")
    }

    /// Saves `language` and reopens the app in it: menus, notifications and formats only change on a fresh start.
    static func switchTo(_ language: AppLanguage) {
        guard language != current else { return }
        UserDefaults.standard.set(language.rawValue, forKey: "language")
        applySaved()
        UserDefaults.standard.synchronize()
        let reopen = Process()
        reopen.executableURL = URL(fileURLWithPath: "/bin/sh")
        reopen.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundleURL.path]
        try? reopen.run()
        NSApp.terminate(nil)
    }
}

/// Formats for dates and numbers: the app's language with the Mac's region, so English on a Brazilian Mac
/// still writes 24-hour times.
var appLocale: Locale {
    var components = Locale.Components(locale: Locale(identifier: AppLanguage.current.rawValue))
    if let region = Locale.current.region { components.region = region }
    return Locale(components: components)
}

/// The currency of hourly rates and amounts. Starts as the Mac region's currency; changing it relabels amounts
/// without converting them.
enum Currency {
    static let choices = ["BRL", "USD", "EUR", "GBP", "CAD", "AUD", "MXN", "ARS", "CLP", "COP", "CHF", "JPY"]

    static var code: String {
        UserDefaults.standard.string(forKey: "currency") ?? Locale.current.currency?.identifier ?? "USD"
    }

    /// "Real brasileiro (R$)" in the app's language.
    static func name(_ code: String) -> String {
        let name = appLocale.localizedString(forCurrencyCode: code) ?? code
        return "\(name.prefix(1).uppercased() + name.dropFirst()) (\(symbol(code)))"
    }

    /// The SF Symbol for the chosen currency, for the hours/amount switch.
    static var systemImage: String {
        switch code {
        case "BRL": "brazilianrealsign"
        case "EUR": "eurosign"
        case "GBP": "sterlingsign"
        case "JPY": "yensign"
        case "CHF": "francsign"
        default: "dollarsign"
        }
    }

    /// "R$", "US$", "€".
    static func symbol(_ code: String = code) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = appLocale
        formatter.currencyCode = code
        return formatter.currencySymbol
    }
}

extension Decimal {
    /// An amount in the chosen currency: "R$ 1.074,44", "$1,074.44".
    var money: String { formatted(.currency(code: Currency.code).locale(appLocale)) }
}

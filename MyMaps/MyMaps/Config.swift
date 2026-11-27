import Foundation

/// The OpenRouteService key. The GitHub build fills it in from the repository secret ORS_API_KEY,
/// so the key never has to be in the code. If it is empty, paste the key in the app (gear button).
enum Config {
    static let builtInOrsKey = "__ORS_API_KEY__"

    static var orsKey: String {
        let saved = UserDefaults.standard.string(forKey: "orsKey") ?? ""
        if !saved.trimmingCharacters(in: .whitespaces).isEmpty { return saved.trimmingCharacters(in: .whitespaces) }
        return builtInOrsKey.hasPrefix("__") ? "" : builtInOrsKey
    }

    static let userAgent = "MyMaps/1.0 (personal motorcycle dashboard)"
}

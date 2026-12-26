import Foundation
import Observation

@Observable final class Localization {
    static let shared = Localization()
    static let resources: URL = {
        // The signed app has standard .lproj folders. SwiftPM uses a separate resource bundle.
        if let root = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath:root.appendingPathComponent("en.lproj/Localizable.strings").path) {
            return root
        }
        return Bundle.module.resourceURL!
    }()

    let catalogs: [String:[String:String]]
    private let defaults: UserDefaults

    init(root: URL = Localization.resources, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var translations = [String:[String:String]]()
        let folders = (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
        for folder in folders where folder.pathExtension == "lproj" {
            let code = folder.deletingPathExtension().lastPathComponent
            guard let data = try? Data(contentsOf:folder.appendingPathComponent("Localizable.strings")),
                  let strings = try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:String],
                  let name = strings["language.name"], !name.isEmpty else { continue }
            translations[code] = strings
        }
        catalogs = translations
    }

    var languages: [String] { catalogs.keys.sorted() }

    // UserDefaults also serves lookups from background file operations.
    var language: String {
        get {
            access(keyPath: \.language)
            let code = defaults.string(forKey:"interfaceLanguage") ?? "en"
            return catalogs[code] == nil ? "en" : code
        }
        set {
            guard catalogs[newValue] != nil, newValue != language else { return }
            withMutation(keyPath: \.language) { defaults.set(newValue,forKey:"interfaceLanguage") }
        }
    }

    var locale: Locale { Locale(identifier:language) }

    func text(_ key: String, _ values: [String:String] = [:]) -> String {
        let template = catalogs[language]?[key] ?? catalogs["en"]?[key] ?? key
        guard !values.isEmpty else { return template }
        // Substitute once so a file name containing another placeholder stays literal.
        return template.replacing(#/\{([A-Za-z]+)\}/#) { match in
            values[String(match.1)] ?? String(match.0)
        }
    }
}

func tr(_ key: String, _ values: [String:String] = [:]) -> String {
    Localization.shared.text(key,values)
}

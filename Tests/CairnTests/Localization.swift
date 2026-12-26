import Foundation
import Testing
@testable import Cairn

private func readStrings(_ url: URL) throws -> [String:String] {
    let plist = try PropertyListSerialization.propertyList(from:Data(contentsOf:url),format:nil)
    return try #require(plist as? [String:String])
}

@Test func translationCatalogs() throws {
    let project = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let sources = project.appendingPathComponent("Sources/Cairn")
    let root = sources.appendingPathComponent("Localization")
    let folders = try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).filter { $0.pathExtension == "lproj" }
    let built = Localization.shared
    #expect(built.languages.contains("en"))
    #expect(built.languages.contains("fr"))

    let english = try readStrings(root.appendingPathComponent("en.lproj/Localizable.strings"))
    let privacy = try readStrings(root.appendingPathComponent("en.lproj/InfoPlist.strings"))
    let data = try Data(contentsOf:project.appendingPathComponent("Resources/Info.plist"))
    let info = try #require(PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any])
    #expect(privacy == info.filter { $0.key.hasSuffix("UsageDescription") }.compactMapValues { $0 as? String })

    var used: Set<String> = ["language.name"]
    for file in try fm.contentsOfDirectory(at:sources,includingPropertiesForKeys:nil) where file.pathExtension == "swift" {
        let source = try String(contentsOf:file,encoding:.utf8)
        for match in source.matches(of:#/tr\("([^"]+)"/#) { used.insert(String(match.1)) }
    }
    #expect(used == Set(english.keys))

    func placeholders(_ text: String) -> [String] {
        text.matches(of:#/\{[A-Za-z]+\}/#).map { String($0.0) }.sorted()
    }
    for folder in folders {
        let code = folder.deletingPathExtension().lastPathComponent
        let strings = try readStrings(folder.appendingPathComponent("Localizable.strings"))
        let prompts = try readStrings(folder.appendingPathComponent("InfoPlist.strings"))
        #expect(built.catalogs[code] == strings, "Resources for \(code) are missing or stale")
        #expect(Set(strings.keys) == Set(english.keys), "Check the keys in \(code)/Localizable.strings")
        #expect(Set(prompts.keys) == Set(privacy.keys), "Check the keys in \(code)/InfoPlist.strings")
        for (key,value) in strings.merging(prompts,uniquingKeysWith:{ a,_ in a }) {
            #expect(!value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, "\(code) has no value for \(key)")
            #expect(placeholders(value) == placeholders(english[key] ?? privacy[key] ?? ""), "Check placeholders in \(code) for \(key)")
        }
    }
}

@Test func languageSelection() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let strings = Localization(defaults:defaults)
    #expect(strings.language == "en")
    #expect(strings.text("menu.open") == "Open")
    strings.language = "fr"
    #expect(strings.text("menu.open") == "Ouvrir")
    #expect(strings.text("sync.apply",["add":"2","replace":"3"]) == "Ajouter 2 · Remplacer 3")
    #expect(Localization(defaults:defaults).language == "fr")
    strings.language = "en"
    #expect(strings.text("menu.open") == "Open")
}

@Test func newTranslationAndFallback() throws {
    let sandbox = try Sandbox()
    defer { sandbox.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let english = Localization.resources.appendingPathComponent("en.lproj")
    try fm.copyItem(at:english,to:sandbox.dir.appendingPathComponent("en.lproj"))
    let extra = sandbox.dir.appendingPathComponent("it.lproj")
    try fm.createDirectory(at:extra,withIntermediateDirectories:false)
    try """
    "language.name" = "Italiano";
    "job.copy" = "{destination} ← {count}";
    """.write(to:extra.appendingPathComponent("Localizable.strings"),atomically:true,encoding:.utf8)
    let strings = Localization(root:sandbox.dir,defaults:defaults)
    #expect(strings.languages == ["en","it"])
    strings.language = "it"
    #expect(strings.text("job.copy",["count":"2","destination":"{count} 100%"]) == "{count} 100% ← 2")
    #expect(strings.text("menu.open") == "Open")
    #expect(Localization(root:sandbox.a.url!,defaults:defaults).language == "en")
}

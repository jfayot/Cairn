import Foundation
import Testing
@testable import Cairn

@Test func presetFavoritesAreUnique() throws {
    let presets = PresetFavorites.all
    #expect(!presets.isEmpty)
    #expect(Set(presets.map(\.id)).count == presets.count)
    #expect(presets.first?.place.path == home.path)
    #expect(!presets.contains { $0.title.isEmpty })
}

@Test @MainActor func importPreferencesOnce() throws {
    let source = UUID().uuidString
    let destination = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:destination))
    defer {
        defaults.removePersistentDomain(forName:source)
        defaults.removePersistentDomain(forName:destination)
    }

    let places = [Place("/Documents"),Place("/Projects",on:"lab")]
    let pane = Snapshot(places:places,index:1,mode:.columns)
    let spaces = [Workspace(name:"Work",left:pane,right:pane)]
    defaults.setPersistentDomain([
        "favorites":try JSONEncoder().encode(places),
        "spaces":try JSONEncoder().encode(spaces),
        "interfaceLanguage":"fr", "hidden":true, "git":false, "theme":2,
        "unrelatedSetting":"ignored"
    ],forName:source)
    defaults.set(1,forKey:"theme")
    CairnApp.importPreferences(into:defaults,from:source)

    let favorites = try #require(defaults.data(forKey:"favorites"))
    let workspaces = try #require(defaults.data(forKey:"spaces"))
    #expect(try JSONDecoder().decode([Place].self,from:favorites) == places)
    #expect(try JSONDecoder().decode([Workspace].self,from:workspaces).first?.left.places == places)
    #expect(Localization(defaults:defaults).language == "fr")
    #expect(defaults.bool(forKey:"hidden"))
    #expect(defaults.object(forKey:"git") as? Bool == false)
    #expect(defaults.integer(forKey:"theme") == 1)
    #expect(defaults.object(forKey:"unrelatedSetting") == nil)

    defaults.removeObject(forKey:"favorites")
    CairnApp.importPreferences(into:defaults,from:source)
    #expect(defaults.data(forKey:"favorites") == nil)
    #expect(defaults.persistentDomain(forName:source)?["favorites"] as? Data == favorites)
}

@Test @MainActor func sessionRestoresActiveTab() throws {
    let pane = Pane(home)
    pane.tabs = [Tab(place:Place("/one")),Tab(place:Place("/two"),past:[Place("/")])]
    pane.index = 1
    pane.mode = .columns
    let restored = Pane(home)
    let encoded = try JSONEncoder().encode(pane.session)
    restored.restoreSession(try JSONDecoder().decode(SessionPane.self,from:encoded))
    #expect(restored.current == Place("/two"))
    #expect(restored.tabs[restored.index].past == [Place("/")])
    #expect(restored.mode == .columns)

    var legacy = pane.session
    legacy.index = nil
    restored.restoreSession(try JSONDecoder().decode(SessionPane.self,from:JSONEncoder().encode(legacy)))
    #expect(restored.current == Place("/one"))
    legacy.index = 99
    restored.restoreSession(legacy)
    #expect(restored.index == 0)
    legacy.tabs = []
    restored.restoreSession(legacy)
    #expect(restored.current == Place("/one"))
}

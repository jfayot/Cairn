import SwiftUI
import QuickLook
import Quartz

@main
enum CairnMain {
    static func main() {
        SSHAskPass.runIfRequested()
        CairnApp.main()
    }
}

struct CairnApp: App {
    @NSApplicationDelegateAdaptor(TransferAppDelegate.self) private var appDelegate
    @State private var app: Browser

    init() {
        let defaults = UserDefaults.standard
        Self.importPreferences(into:defaults)
        _app = State(initialValue:Browser())

        // AppKit creates its standard menus at launch. Keep the override local to this process.
        var arguments = defaults.volatileDomain(forName:UserDefaults.argumentDomain)
        arguments["AppleLanguages"] = [Localization.shared.language]
        defaults.setVolatileDomain(arguments,forName:UserDefaults.argumentDomain)
    }

    static func importPreferences(into defaults: UserDefaults, from domain: String = "local.traverse.browser") {
        guard !defaults.bool(forKey:"didImportPreviousPreferences") else { return }
        if let previous = defaults.persistentDomain(forName:domain) {
            for key in ["favorites", "spaces", "interfaceLanguage", "theme", "hidden", "git"] {
                if defaults.object(forKey:key) == nil, let value = previous[key] {
                    defaults.set(value,forKey:key)
                }
            }
        }
        defaults.set(true,forKey:"didImportPreviousPreferences")
    }

    var body: some Scene {
        Window("Cairn",id:"browser") {
            MainView().environment(app).environment(\.locale,Localization.shared.locale)
                .frame(minWidth:860,minHeight:490)
                .onAppear {
                    appDelegate.browser = app
                    app.transfers.dock = { TransferDock.display($0,paused:$1) }
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps:true)
                    app.refresh()
                }
        }
        .defaultSize(width:1220,height:740)
        .windowToolbarStyle(.unified(showsTitle:false))
        .commands { Shortcuts(app:app) }
        Settings { Preferences().environment(\.locale,Localization.shared.locale).environment(app) }
    }
}

struct Preferences: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label(tr("settings.general"),systemImage:"gearshape") }
            FilesSettings()
                .tabItem { Label(tr("settings.filesViews"),systemImage:"folder") }
            FavoritesSettings()
                .tabItem { Label(tr("sidebar.favorites"),systemImage:"star") }
        }
    }
}

struct GeneralSettings: View {
    @AppStorage("theme") var theme = 0
    @AppStorage("restoreSession") var restoreSession = false
    @AppStorage("startupLeft") var startupLeft = ""
    @AppStorage("startupRight") var startupRight = ""
    var body: some View {
        @Bindable var localization = Localization.shared
        Form {
            Picker(tr("settings.language"),selection:$localization.language) {
                ForEach(localization.languages,id:\.self) { code in
                    Text(localization.catalogs[code]?["language.name"] ?? code).tag(code)
                }
            }.help(tr("help.language"))
            if localization.language != Bundle.main.preferredLocalizations.first {
                Text(tr("settings.restart")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Picker(tr("settings.appearance"),selection:$theme) {
                Text(tr("settings.system")).tag(0); Text(tr("settings.light")).tag(1); Text(tr("settings.dark")).tag(2)
            }.pickerStyle(.segmented).help(tr("help.appearance"))
            Section(tr("settings.session")) {
                Toggle(tr("settings.restoreSession"),isOn:$restoreSession)
                if !restoreSession {
                    FolderField(label:tr("settings.startupLeft"),path:$startupLeft)
                    FolderField(label:tr("settings.startupRight"),path:$startupRight)
                }
            }
        }.padding(24).frame(width:430)
    }
}

struct FilesSettings: View {
    @Environment(Browser.self) var app
    @AppStorage("hidden") var hidden = false
    @AppStorage("git") var git = true
    @AppStorage("density") var density = 1
    @AppStorage("defaultView") var defaultView = Mode.list.rawValue
    @AppStorage("defaultSort") var defaultSort = 0
    @AppStorage("defaultAscending") var ascending = true
    var body: some View {
        @Bindable var app = app
        Form {
            Toggle(tr("settings.showTree"),isOn:$app.treeVisible)
            Toggle(tr("settings.hidden"),isOn:$hidden).help(tr("help.hidden"))
            Toggle(tr("settings.git"),isOn:$git).help(tr("help.gitBadges"))
            Picker(tr("settings.density"),selection:$density) {
                Text(tr("settings.compact")).tag(0); Text(tr("settings.normal")).tag(1); Text(tr("settings.comfortable")).tag(2)
            }.pickerStyle(.segmented)
            Picker(tr("settings.defaultView"),selection:$defaultView) {
                ForEach(Mode.allCases,id:\.self) { Text($0.title).tag($0.rawValue) }
            }.pickerStyle(.segmented)
            Picker(tr("settings.defaultSort"),selection:$defaultSort) {
                ForEach(SortKey.allCases.indices,id:\.self) { Text(SortKey.allCases[$0].title).tag($0) }
            }
            Toggle(tr("settings.ascending"),isOn:$ascending)
        }.padding(24).frame(width:430)
    }
}

struct FavoritesSettings: View {
    @Environment(Browser.self) var app
    var body: some View {
        Form {
            Section(tr("sidebar.favorites")) {
                ForEach(PresetFavorites.all) { preset in
                    Toggle(preset.title,isOn:Binding(get:{!app.hiddenFavorites.contains(preset.id)},set:{_ in app.toggleHidden(preset.place)}))
                        .help(tr("help.presetFavorite"))
                }
                if !app.favorites.isEmpty {
                    ScrollView {
                        ForEach(app.favorites) { favorite in
                            HStack {
                                Text(favorite.title).lineLimit(1).help(favorite.id)
                                Spacer()
                                Button { app.removeFavorite(favorite) } label: { Image(systemName:"minus.circle") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary)
                                    .accessibilityLabel(tr("sidebar.unfavorite")).help(tr("sidebar.unfavorite"))
                            }
                        }
                    }.frame(maxHeight:120)
                }
            }
        }.padding(24).frame(width:430)
    }
}

struct FolderField: View {
    let label: String
    @Binding var path: String
    @State private var picking = false
    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Button(path.isEmpty ? tr("settings.startupDefault") : (path as NSString).lastPathComponent) { picking = true }
                .lineLimit(1).truncationMode(.middle).frame(maxWidth:200)
                .help(path.isEmpty ? label : path)
        }
        .fileImporter(isPresented:$picking,allowedContentTypes:[.directory]) { result in
            if case let .success(url) = result { path = url.path }
        }
    }
}

struct Shortcuts: Commands {
    @Bindable var app: Browser
    @AppStorage("hidden") var hidden = false
    var body: some Commands {
        CommandGroup(replacing:.newItem) {
            Button(tr("menu.newTab")) { app.active.go(app.active.current,new:true) }.keyboardShortcut("t")
            Button(tr("menu.closeTab")) { app.active.close(app.active.index) }.keyboardShortcut("w").disabled(app.active.tabs.count == 1)
            Divider()
            Button(tr("menu.newFolder")) { app.show(.folder) }.keyboardShortcut("n",modifiers:[.command,.shift])
            Button(tr("menu.newFile")) { app.show(.file) }.keyboardShortcut("n")
            Button(tr("menu.connect")) { app.show(.connect) }.keyboardShortcut("k")
            Button(tr("menu.search")) { app.show(.search) }.keyboardShortcut("f")
        }
        CommandMenu(tr("menu.navigation")) {
            Button(tr("menu.quickOpen")) { app.show(.quick) }.keyboardShortcut("p")
            Button(tr("menu.parent")) { app.parent() }.keyboardShortcut(.upArrow)
            Button(tr("menu.open")) { if let e = app.selected.first { app.openItem(e,in:app.active) } }.keyboardShortcut(.downArrow)
            Button(tr("menu.goTo")) { app.show(.path,app.active.current.path) }.keyboardShortcut("g",modifiers:[.command,.shift])
            Button(tr("menu.refresh")) { app.refresh(app.active) }.keyboardShortcut("r")
            Toggle(tr("menu.hidden"),isOn:$hidden).keyboardShortcut(".",modifiers:[.command,.shift])
            Toggle(tr("settings.showTree"),isOn:$app.treeVisible).keyboardShortcut("b",modifiers:[.command,.shift])
            Button(tr("menu.switchPane")) { app.displayedTerminal.switchPane(in:app) }.keyboardShortcut("p",modifiers:.control).disabled(!app.dual)
            Button(tr("menu.inspector")) { app.inspector.toggle() }.keyboardShortcut("i")
            Button(tr("menu.favorite")) { app.bookmark(app.active.current) }.keyboardShortcut("d")
            Toggle(tr("terminal.toggle"),isOn:Bindable(app.shell).expanded).keyboardShortcut("`",modifiers:.control)
            Button(app.active.current.isSSH ? tr("ssh.openTerminal") : tr("menu.terminal")) {
                app.openTerminal(app.active.current)
            }.keyboardShortcut("t",modifiers:[.command,.shift])
                .disabled(app.active.current.remote != nil && !app.active.current.isSSH)
        }
        CommandMenu(tr("menu.operations")) {
            Button(tr("menu.copyToOther")) { app.send(false) }.keyboardShortcut("c",modifiers:[.command,.shift]).disabled(!app.dual)
            Button(tr("menu.moveToOther")) { app.send(true) }.keyboardShortcut("m",modifiers:[.command,.shift]).disabled(!app.dual || app.active.current.remote != app.other.current.remote)
            Button(tr("git.status")) { app.show(.gitStatus) }
                .keyboardShortcut("g",modifiers:[.command,.option])
                .disabled(app.active.current.remote != nil || app.dialog != nil || app.gitOperation != nil)
            Button(tr("menu.compareFiles")) { app.show(.diff) }.disabled(!app.dual || app.left.chosen.count != 1 || app.right.chosen.count != 1)
            Button(tr("menu.compareFolders")) { app.show(.compare) }.keyboardShortcut("s",modifiers:[.command,.shift]).disabled(!app.dual)
            Divider()
            Button(tr("menu.copyFiles")) { app.clipboard() }.keyboardShortcut("c",modifiers:[.command,.option])
            Button(tr("menu.pasteFiles")) { app.paste() }.keyboardShortcut("v",modifiers:[.command,.option])
            Button(tr("menu.rename")) { app.show(app.selected.count == 1 ? .rename : .multi,app.selected.first?.name ?? "") }
                .keyboardShortcut("r",modifiers:[.command,.shift]).disabled(app.selected.isEmpty)
            Button(tr("menu.duplicate")) { app.duplicate() }
                .keyboardShortcut("d",modifiers:[.command,.shift]).disabled(app.selected.isEmpty)
            Button(tr("menu.trash")) { app.trash = app.selected.map(\.place) }
                .keyboardShortcut(.delete).disabled(app.selected.isEmpty || app.active.current.remote != nil)
        }
        CommandGroup(replacing:.help) {
            Button(tr("dialog.help")) { app.show(.help) }.keyboardShortcut("?")
        }
    }
}
@MainActor func terminal(_ place: Place) {
    guard let u = place.url, let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.Terminal") else { return }
    NSWorkspace.shared.open([u],withApplicationAt:terminal,configuration:NSWorkspace.OpenConfiguration())
}

struct MainView: View {
    @Environment(Browser.self) var app
    @Environment(\.undoManager) var undoManager
    @AppStorage("theme") var theme = 0
    @AppStorage("hidden") var hidden = false
    @AppStorage("git") var git = true
    var body: some View {
        @Bindable var app = app
        GeometryReader { bounds in
            VStack(spacing:0) {
                workspace.frame(maxWidth:.infinity,maxHeight:.infinity)
                TerminalPanel(maximum:bounds.size.height - (app.dual && app.stacked ? 312 : 155))
            }
        }
        .onChange(of:undoManager,initial:true) { _,manager in app.undoManager = manager }
        .onDisappear { app.stopTerminals(); SSHConnections.shared.closeAll() }
        .onChange(of:app.sessionRemotes) { old,new in
            for remote in old.subtracting(new) { SSHConnections.shared.disconnect(remote) }
        }
        .toolbar { bar }
        .preferredColorScheme(theme == 0 ? nil : (theme == 1 ? .light : .dark))
        .onChange(of:hidden) { app.left.refresh(); app.right.refresh() }
        .onChange(of:git) { app.left.refresh(); app.right.refresh() }
        .quickLookPreview($app.preview)
        .sheet(item:$app.dialog) { dialog in DialogView(type:dialog).environment(app) }
        .sheet(item:Binding(get:{ app.dialog == nil ? app.transfers.conflict : nil },set:{ _ in })) { conflict in
            ConflictDialog(conflict:conflict,manager:app.transfers).id(conflict.id)
        }
        .alert(tr("alert.interrupted"),isPresented:Binding(get:{app.error != nil},set:{ if !$0 {app.error = nil} })) {
            Button(tr("action.ok")) { app.error = nil }
        } message: { Text(app.error ?? "") }
        .confirmationDialog(app.trash.count == 1 ? tr("alert.trashOne") : tr("alert.trashMany",["count":String(app.trash.count)]),isPresented:Binding(get:{!app.trash.isEmpty},set:{ if !$0 {app.trash = []} }),titleVisibility:.visible) {
            Button(tr("menu.trash"),role:.destructive) { app.remove() }
        } message: { Text(app.trash.prefix(5).map(\.title).joined(separator:"\n")) }
    }
    private var workspace: some View {
        HSplitView {
            if app.sidebar { Sidebar().frame(minWidth:178,idealWidth:240,maxWidth:420) }
            Group {
                if !app.dual { PaneView(pane:app.active) }
                else if app.stacked {
                    VSplitView { PaneView(pane:app.left).frame(minHeight:155); PaneView(pane:app.right).frame(minHeight:155) }
                } else {
                    HSplitView { PaneView(pane:app.left).frame(minWidth:296); PaneView(pane:app.right).frame(minWidth:296) }
                }
            }.layoutPriority(1)
            if app.inspector { Inspector().frame(minWidth:190,idealWidth:255,maxWidth:390) }
        }
    }
    @ToolbarContentBuilder var bar: some ToolbarContent {
        @Bindable var app = app
        @Bindable var pane = app.active
        let tab = pane.tabs[pane.index]
        ToolbarItemGroup(placement:.navigation) {
            Button { app.sidebar.toggle() } label: { Label(tr("toolbar.sidebar"),systemImage:"sidebar.left") }
                .help(app.sidebar ? tr("help.hideSidebar") : tr("help.showSidebar"))
            ControlGroup {
                Button { pane.back() } label: { Label(tr("toolbar.back"),systemImage:"chevron.left") }
                    .disabled(tab.past.isEmpty)
                    .help(tab.past.last.map { tr("help.back",["path":$0.id]) } ?? tr("toolbar.back"))
                Button { pane.back(true) } label: { Label(tr("toolbar.forward"),systemImage:"chevron.right") }
                    .disabled(tab.future.isEmpty)
                    .help(tab.future.last.map { tr("help.forward",["path":$0.id]) } ?? tr("toolbar.forward"))
            }
        }
        ToolbarItemGroup {
            Button { app.show(.connect) } label: { Label(tr("toolbar.connect"),systemImage:"network") }.help(tr("toolbar.connectHelp"))
            Menu {
                Button(tr("menu.newFolder")) { app.show(.folder) }
                Button(tr("menu.newFile")) { app.show(.file) }
                Button(tr("menu.newTab")) { pane.go(pane.current,new:true) }
                Button(tr("menu.saveWorkspace")) { app.show(.workspace) }
            } label: { Label(tr("toolbar.create"),systemImage:"folder.badge.plus") }
                .help(tr("help.create"))
            Picker(tr("toolbar.view"),selection:$pane.mode) {
                ForEach(Mode.allCases,id:\.self) { mode in Image(systemName:mode.rawValue).accessibilityLabel(mode.title).help(mode.title).tag(mode) }
            }.pickerStyle(.segmented).frame(width:111)
            Menu {
                Toggle(tr("toolbar.dual"),isOn:$app.dual)
                Toggle(tr("toolbar.stacked"),isOn:$app.stacked)
                Toggle(tr("toolbar.linked"),isOn:$app.linked)
                Toggle(tr("terminal.toggle"),isOn:Bindable(app.shell).expanded)
                Toggle(tr("settings.showTree"),isOn:$app.treeVisible)
                Toggle(tr("menu.hidden"),isOn:$hidden)
            } label: { Label(tr("toolbar.layout"),systemImage:app.stacked ? "rectangle.split.1x2":"rectangle.split.2x1") }
                .help(tr("help.layout"))
            Button { app.send(false) } label: { Label(tr("toolbar.copy"),systemImage:"doc.on.doc") }
                .help(tr("menu.copyToOther")).disabled(!app.dual || pane.selection.isEmpty)
            Button { app.show(.compare) } label: { Label(tr("toolbar.compare"),systemImage:"arrow.triangle.2.circlepath") }.help(tr("dialog.compare")).disabled(!app.dual)
            Button { app.openTerminal(pane.current) } label: {
                Label(pane.current.isSSH ? tr("ssh.openTerminal") : tr("menu.terminal"),systemImage:"terminal")
            }
            .disabled(pane.current.remote != nil && !pane.current.isSSH)
            .help(pane.current.isSSH ? tr("ssh.openTerminal") : tr("help.terminal"))
            Menu {
                if let folder = pane.current.url {
                    Button(tr("git.status")) { app.show(.gitStatus) }
                    Button(tr("git.diff")) { app.show(.gitDiff) }
                        .disabled(app.selected.count != 1 || app.selected.first?.folder != false)
                    Button(tr("git.refresh")) { pane.refresh() }
                    Divider()
                    Button(tr("git.stage")) { app.git(.stage(app.selected.map(\.id)),at:folder) }
                        .disabled(pane.selection.isEmpty)
                    Button(tr("git.commit")) { app.show(.commit) }
                    Divider()
                    Button(tr("git.fetch")) { app.git(.fetch,at:folder) }
                    Button(tr("git.pull")) { app.git(.pull,at:folder) }
                    Button(tr("git.push")) { app.git(.push,at:folder) }
                }
            } label: { Label(tr("git.title"),systemImage:"point.3.connected.trianglepath.dotted") }
                .disabled(pane.current.remote != nil || app.gitOperation != nil).help(tr("help.git"))
            Button { app.show(.search) } label: { Label(tr("toolbar.search"),systemImage:"magnifyingglass") }
                .help(tr("help.search"))
            Button { app.inspectorPage = 1; app.inspector = true } label: {
                if app.transfers.isHeld || (app.transfers.running == nil && app.transfers.paused) {
                    Image(systemName:"pause.circle")
                } else if app.busy { ProgressView().controlSize(.small) }
                else { Label(tr("toolbar.activity"),systemImage:"list.bullet.rectangle") }
            }.accessibilityLabel(tr("toolbar.activity")).help(tr("help.activity"))
            Button { app.inspector.toggle() } label: { Label(tr("menu.inspector"),systemImage:"sidebar.right") }
                .help(app.inspector ? tr("help.hideInspector") : tr("help.showInspector"))
        }
    }
}

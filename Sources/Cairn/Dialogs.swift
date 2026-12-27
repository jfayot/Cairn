import SwiftUI

struct DialogView: View {
    @Environment(Browser.self) var app
    let type: Dialog
    @State private var find = ""
    @State private var replace = ""
    @State private var prefix = ""
    @State private var content = false
    @State private var profiles = [String]()
    @State private var warning = ""
    @State private var original: Data?
    @State private var text = ""
    @State private var saving = false
    @FocusState private var focus: Bool
    var body: some View {
        if type == .help { HelpGuide() }
        else if type == .gitStatus || type == .gitDiff || type == .commit {
            GitSheet(folder:app.active.current, file:type == .gitDiff ? app.editing?.place : nil,
                     focusCommit:type == .commit)
        } else { form }
    }
    private var form: some View {
        @Bindable var app = app
        return VStack(alignment:.leading,spacing:15) {
            Label(type.title,systemImage:type == .connect ? "network" : "folder")
                .font(.title3.bold())
            if type == .compare { Comparison() }
            else if type == .quick { QuickOpen() }
            else if type == .archive || type == .diff { Inspection(archive:type == .archive) }
            else {
                if type == .multi { multiple }
                else if type == .edit { editor }
                else {
                    TextField(hint,text:$app.input).textFieldStyle(.roundedBorder).focused($focus).help(hint)
                    if type == .search {
                        Toggle(tr("search.contents"),isOn:$content).disabled(app.active.current.remote != nil)
                        Text(tr("search.limit")).foregroundStyle(.secondary)
                    }
                    if type == .connect { connections }
                    if type == .tag { Text(tr("tags.hint")) }
                }
                if !warning.isEmpty { Text(warning).foregroundStyle(.orange).textSelection(.enabled).lineLimit(5) }
                HStack {
                    if saving { ProgressView().controlSize(.small) }
                    Spacer()
                    Button(tr("action.cancel")) { app.dialog = nil }.keyboardShortcut(.cancelAction)
                    Button(type == .edit ? tr("action.save") : tr("action.confirm")) {
                        do { try submit() } catch { warning = error.localizedDescription }
                    }.keyboardShortcut(.defaultAction)
                        .disabled(type == .edit ? original == nil : (app.input.isEmpty && type != .tag && type != .multi))
                }.disabled(saving)
            }
        }.padding(22).frame(width:[.compare,.edit,.archive,.diff].contains(type) ? 720 : 490)
            .onAppear { focus = true }
            .interactiveDismissDisabled(saving)
    }
    var hint: String {
        switch type {
        case .connect: return tr("hint.server")
        case .path: return "~/Documents"
        case .search: return tr("hint.search")
        case .tag: return tr("hint.tags")
        default: return tr("pane.name")
        }
    }
    var multiple: some View {
        VStack {
            TextField(tr("rename.find"),text:$find).help(tr("help.find"))
            TextField(tr("rename.replace"),text:$replace).help(tr("help.replace"))
            TextField(tr("rename.prefix"),text:$prefix).help(tr("help.prefix"))
            let pairs = try? Storage.renamePlan(app.selected,find:find,replacement:replace,prefix:prefix)
            List(pairs ?? [],id:\.0) { pair in
                HStack { Text(pair.0.title).help(pair.0.id); Spacer(); Image(systemName:"arrow.right"); Text(pair.1.title).help(pair.1.id) }
            }.frame(height:170)
        }
    }
    var connections: some View {
        VStack(alignment:.leading,spacing:9) {
            Text(tr("connect.mount"))
            Divider()
            Text(tr("connect.profiles")).font(.headline)
            if profiles.isEmpty {
                Text(tr("connect.setup"))
                Text("brew install rclone\nrclone config").font(.body.monospaced()).textSelection(.enabled)
            } else {
                Picker(tr("toolbar.connect"),selection:Binding(get:{app.input},set:{app.input = $0})) {
                    Text(tr("connect.choose")).tag("")
                    ForEach(profiles,id:\.self) { Text($0).tag($0 + ":/") }
                }.help(tr("connect.choose"))
            }
        }.task {
            profiles = await Task.detached { (try? Tool.remotes()) ?? [] }.value
        }
    }
    var editor: some View {
        VStack(alignment:.leading) {
            if let path = app.editing?.id {
                Text(path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(path)
            }
            TextEditor(text:$text).font(.body.monospaced()).frame(height:390).disabled(original == nil || saving)
        }.task {
            guard let file = app.editing, !file.folder, file.size <= 4_194_304, !file.link else {
                warning = tr("error.editSize"); return
            }
            do {
                let data = try await Task.detached { try Data(contentsOf: Storage.localCopy(file.place)) }.value
                guard !data.contains(0), let value = String(data:data,encoding:.utf8) else { throw Problem(tr("error.encoding")) }
                original = data; text = value
            } catch { warning = error.localizedDescription }
        }
    }

    func submit() throws {
        let value = app.input, pane = app.active, root = pane.current, selected = app.selected
        switch type {
        case .folder,.file,.rename:
            try Place.validate(value)
            let dest = root.child(value)
            if type == .rename, let src = selected.first?.place {
                app.enqueue([(src,src.parent.child(value))],move:true)
            } else if type == .folder {
                app.work(tr("log.create",["name":value])) { try Storage.mkdir(dest) }
            } else if type == .file {
                app.work(tr("log.create",["name":value])) {
                    if let url = dest.url { try Data().write(to:url,options:.withoutOverwriting) }
                    else {
                        let temp = try Storage.temporary(value)
                        try Data().write(to:temp)
                        try Storage.transfer(Place(temp.path),to:dest)
                    }
                }
            }
        case .path:
            let path = (value as NSString).expandingTildeInPath
            pane.go(path.hasPrefix("/") ? Place(path,on:pane.current.remote) : root.child(path))
        case .workspace: app.saveSpace(value)
        case .multi:
            let pairs = try Storage.renamePlan(selected,find:find,replacement:replace,prefix:prefix)
            app.work(tr("dialog.multi")) {
                for (_,dest) in pairs where try Storage.exists(dest) { throw Problem(tr("error.nameTaken",["name":dest.title])) }
                for (src,dest) in pairs { try Storage.transfer(src,to:dest,moving:true) }
            }
        case .search: pane.refresh(query:value,content:content)
        case .connect:
            if let url = URL(string:value), ["smb","afp","https","http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil, url.password == nil {
                app.work(tr("log.mount"),refreshAfter:false,{
                    let script = "on run argv\nset v to mount volume (item 1 of argv)\nreturn POSIX path of v\nend run"
                    return String(decoding:try Tool.run("/usr/bin/osascript",["-e",script,value]),as:UTF8.self).trimmingCharacters(in:.newlines)
                }) { path in if path.hasPrefix("/") { pane.go(Place(path)) } }
            } else if let colon = value.firstIndex(of:":"), profiles.contains(String(value[..<colon])) {
                let path = String(value[value.index(after:colon)...])
                pane.go(Place(path.hasPrefix("/") ? path : "/" + path,on:String(value[..<colon])))
            } else { throw Problem(tr("error.address")) }
        case .tag:
            let tags = value.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
            app.work(tr("log.tags")) {
                for e in selected {
                    guard let url = e.place.url else { continue }
                    try (url as NSURL).setResourceValue(tags, forKey:.tagNamesKey)
                }
            }
        case .edit:
            guard !saving else { return }
            guard let file = app.editing, let original else { throw Problem(tr("error.selection")) }
            let bytes = Data(text.utf8)
            saving = true
            warning = ""
            app.work(tr("log.save",["name":file.name]), onFailure: { message in
                saving = false
                warning = message
            }, {
                try Storage.saveText(bytes,to:file.place,original:original)
            }) { app.dialog = nil }
            return
        case .compare,.diff,.archive,.quick,.help,.gitStatus,.gitDiff,.commit: break
        }
        app.dialog = nil
    }
}

struct Comparison: View {
    @Environment(Browser.self) var app
    @State private var changes = [Change]()
    @State private var direction = 0
    @State private var busy = true
    @State private var failure = ""
    @State private var checked = Set<String>()
    var body: some View {
        let a = app.left.current, b = app.right.current
        let pairs = Sync.additions(changes.filter { checked.contains($0.id) },left:a,right:b,direction:direction)
        let updates = changes.filter { checked.contains($0.id) }.compactMap { Sync.updatePair($0,direction:direction) }
        VStack(alignment:.leading,spacing:12) {
            HStack { Text(a.id).help(a.id); Spacer(); Image(systemName:"arrow.left.arrow.right"); Spacer(); Text(b.id).help(b.id) }
                .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Picker(tr("toolbar.copy"),selection:$direction) {
                Text(tr("sync.leftToRight")).tag(0)
                Text(tr("sync.rightToLeft")).tag(1)
                Text(tr("sync.both")).tag(2)
            }.pickerStyle(.segmented).help(tr("help.direction"))
            List(changes) { change in
                HStack {
                    Toggle(tr("help.includeChange"),isOn:Binding(get:{checked.contains(change.id)},set:{ on in
                        if on { checked.insert(change.id) } else { checked.remove(change.id) }
                    })).labelsHidden().disabled(change.left != nil && change.right != nil && Sync.updatePair(change,direction:direction) == nil)
                        .help(tr("help.includeChange"))
                    Text(change.relative).lineLimit(1).truncationMode(.middle).help(change.relative)
                    Spacer()
                    Text(change.status).foregroundStyle(change.conflict ? Color.orange : .secondary)
                }
            }.frame(height:300).overlay {
                if busy { ProgressView() }
                else if !failure.isEmpty { Text(failure).foregroundStyle(.orange).padding() }
                else if changes.isEmpty { Text(tr("sync.noChanges")) }
            }
            Text(tr("sync.explanation")).font(.callout).foregroundStyle(.secondary)
            if changes.contains(where: \.insidePackage) {
                Text(tr("sync.packageWarning")).font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Button(tr("sync.uncheck")) { checked.removeAll() }
                Spacer()
                Button(tr("action.close")) { app.dialog = nil }.keyboardShortcut(.cancelAction)
                Button(tr("sync.apply",["add":String(pairs.count),"replace":String(updates.count)])) {
                    app.dialog = nil
                    if updates.isEmpty { app.enqueue(pairs) }
                    else {
                        app.work(tr("log.sync"), { [app] in
                            try await Sync.applyUpdates(updates) { path in
                                app.log(tr("log.backup",["path":path]))
                            }
                        }) { app.enqueue(pairs) }
                    }
                }.buttonStyle(.borderedProminent).disabled(pairs.isEmpty && updates.isEmpty).help(tr("help.applySync"))
            }
        }.task {
            let hidden = UserDefaults.standard.bool(forKey:"hidden")
            let job = Task.detached { try Sync.compare(a,b,hidden:hidden) }
            do {
                changes = try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() })
                checked = Set(changes.filter(\.selectedByDefault).map(\.id))
            } catch { failure = error.localizedDescription }
            busy = false
        }
    }
}

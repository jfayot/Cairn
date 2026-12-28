import SwiftUI

struct DialogView: View {
    @Environment(Browser.self) var app
    let type: Dialog
    @State private var find = ""
    @State private var replace = ""
    @State private var prefix = ""
    @State private var content = false
    @State private var warning = ""
    @State private var original: Data?
    @State private var snapshot: SSHDocument?
    @State private var text = ""
    @State private var saving = false
    @State private var discardingDraft = false
    @FocusState private var focus: Bool
    var body: some View {
        if type == .help { HelpGuide() }
        else if type == .connect { Connections() }
        else if type == .permissions, let item = app.editing { SSHPermissions(item:item) }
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
                    if type == .tag { Text(tr("tags.hint")) }
                }
                if !warning.isEmpty { Text(warning).foregroundStyle(.orange).textSelection(.enabled).lineLimit(5) }
                HStack {
                    if saving { ProgressView().controlSize(.small) }
                    Spacer()
                    if type == .edit, snapshot != nil {
                        Button(tr("ssh.copyDraft")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text,forType:.string)
                        }
                    }
                    Button(tr("action.cancel")) {
                        if type == .edit, app.unsavedDraft { discardingDraft = true }
                        else { app.dialog = nil }
                    }.keyboardShortcut(.cancelAction)
                    Button(type == .edit ? tr("action.save") : tr("action.confirm")) {
                        do { try submit() } catch { warning = error.localizedDescription }
                    }.keyboardShortcut(.defaultAction)
                        .disabled(type == .edit ? original == nil : (app.input.isEmpty && type != .tag && type != .multi))
                }.disabled(saving)
            }
        }.padding(22).frame(width:[.compare,.edit,.archive,.diff].contains(type) ? 720 : 490)
            .onAppear { focus = true }
            .interactiveDismissDisabled(saving || app.unsavedDraft)
            .confirmationDialog(tr("edit.discardPrompt"),isPresented:$discardingDraft,titleVisibility:.visible) {
                Button(tr("edit.discard"),role:.destructive) { app.dialog = nil }
                Button(tr("action.cancel"),role:.cancel) {}
            }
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
    var editor: some View {
        VStack(alignment:.leading) {
            if let path = app.editing?.id {
                Text(path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(path)
            }
            if app.editing?.place.isSSH == true {
                Label(tr("ssh.editNotice"),systemImage:"network")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            TextEditor(text:$text).font(.body.monospaced()).frame(height:390).disabled(original == nil || saving)
        }.onChange(of:text) { _,value in
            app.unsavedDraft = original.map { Data(value.utf8) != $0 } ?? false
        }.onDisappear { app.unsavedDraft = false }
        .task {
            guard let file = app.editing, !file.folder, file.size <= 4_194_304, !file.link else {
                warning = tr("error.editSize"); return
            }
            do {
                let data: Data
                if file.place.isSSH, let endpoint = file.place.remote {
                    let doc = try await Tool.browse {
                        try SSHConnections.shared.use(endpoint) { try $0.document(file.place) }
                    }
                    guard !Task.isCancelled else { return }
                    snapshot = doc
                    data = doc.bytes
                } else {
                    data = try await Task.detached { try Data(contentsOf: Storage.localCopy(file.place)) }.value
                }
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
            let path = root.isSSH ? value : (value as NSString).expandingTildeInPath
            pane.go(path.hasPrefix("/") ? Place(path,on:pane.current.remote) : root.child(path))
        case .workspace: app.saveSpace(value)
        case .multi:
            let pairs = try Storage.renamePlan(selected,find:find,replacement:replace,prefix:prefix)
            app.renameBatch(pairs)
        case .search: pane.refresh(query:value,content:content)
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
            let bytes = Data(text.utf8), document = snapshot
            saving = true
            warning = ""
            app.work(tr("log.save",["name":file.name]), onFailure: { message in
                saving = false
                warning = message
            }, {
                try Storage.saveText(bytes,to:file.place,original:original,snapshot:document)
            }) { app.dialog = nil }
            return
        case .permissions,.connect,.compare,.diff,.archive,.quick,.help,.gitStatus,.gitDiff,.commit: break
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
                            try await Sync.applyUpdates(updates) { backup in
                                app.transfers.remember(backup)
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

struct ConflictDialog: View {
    let conflict: CopyConflict
    let manager: TransferManager
    @State private var applyToAll = false

    private func choose(_ choice: CopyConflict.Choice) {
        manager.resolve(conflict.id,choice,all:applyToAll)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Label(tr("conflict.title",["name":conflict.item.destination.title]),systemImage:"doc.on.doc")
                .font(.headline).lineLimit(2).truncationMode(.middle)
            VStack(alignment:.leading,spacing:10) {
                path(conflict.item.source,title:tr("conflict.source"),version:conflict.replacement?.source)
                path(conflict.item.destination,title:tr("conflict.destination"),version:conflict.replacement?.destination)
            }
            Text(conflict.replacement == nil ? tr("conflict.limited") : tr("conflict.backup"))
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if conflict.multiple {
                Toggle(tr("conflict.all"),isOn:$applyToAll)
            }
            HStack {
                Button(tr("conflict.skip")) { choose(.skip) }.keyboardShortcut(.cancelAction)
                Spacer()
                if conflict.replacement != nil {
                    Button(tr("conflict.replace"),role:.destructive) { choose(.replace) }
                }
                Button(tr("conflict.keep")) { choose(.keepBoth) }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width:480).interactiveDismissDisabled()
    }

    private func path(_ place: Place, title: String, version: LocalVersion?) -> some View {
        VStack(alignment:.leading,spacing:3) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                if let version {
                    Text(formatBytes(version.size))
                    Text(Date(timeIntervalSince1970:TimeInterval(version.modified)),format:.dateTime.year().month().day().hour().minute().second())
                }
            }.font(.callout).foregroundStyle(.secondary)
            Text(place.id).lineLimit(2).truncationMode(.middle).help(place.id).textSelection(.enabled)
        }
    }
}

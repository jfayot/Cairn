import SwiftUI
import UniformTypeIdentifiers

struct FileIcon: View {
    let entry: Entry
    var size: CGFloat = 17
    var body: some View {
        Group {
            if entry.folder {
                Image(systemName: "folder.fill").resizable().scaledToFit()
                    .foregroundStyle(LinearGradient(colors:[.cyan, .blue.opacity(0.82)],startPoint:.top,endPoint:.bottom))
            } else {
                Image(nsImage: entry.place.url.map { NSWorkspace.shared.icon(forFile:$0.path) } ??
                      NSWorkspace.shared.icon(for: UTType(filenameExtension:entry.ext) ?? .data)).resizable().scaledToFit()
            }
        }.frame(width:size,height:size)
        .overlay(alignment:.bottomLeading) {
            if entry.link { Image(systemName:"arrow.turn.up.right").font(.caption2.bold()).help(tr("help.link")) }
        }
    }
}

struct PaneView: View {
    @Bindable var pane: Pane
    @Environment(Browser.self) var app
    @AppStorage("density") private var densityRaw = 1
    private var density: Density { Density(rawValue:densityRaw) ?? .normal }
    @State private var dropping = false
    @FocusState private var focused: Bool
    var active: Bool { app.active === pane }
    func activate() { app.isLeft = pane === app.left }
    var body: some View {
        VStack(spacing:0) {
            tabBar
            Divider()
            crumbs
            Divider()
            contents
                .background(Color(nsColor:.textBackgroundColor))
                .overlay { if dropping { RoundedRectangle(cornerRadius:7).stroke(Color.accentColor,lineWidth:3) } }
                .dropDestination(for:URL.self) { urls,_ in
                    let root = pane.current
                    let items = urls.compactMap { app.dragSource($0) }.map { ($0,root.child($0.title)) }
                    app.enqueue(items)
                    return !items.isEmpty
                } isTargeted: { dropping = $0 }
            Divider()
            footer
        }
        .background(.background)
        .simultaneousGesture(TapGesture().onEnded { activate() })
        .onChange(of: app.shell.expanded) { _,open in if !open && active { focused = true } }
        .onChange(of: active) { _, value in if value { focused = true } }
        .onChange(of: focused) { _, value in if value { activate() } }
        .onChange(of: pane.current) { _,_ in if active && !app.tree.focused { focused = true } }
    }
    private var tabBar: some View {
        HStack(spacing:4) {
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing:3) {
                        ForEach(Array(pane.tabs.enumerated()),id:\.element.id) { i,tab in
                            HStack(spacing:6) {
                                Image(systemName:tab.place.remote == nil ? "folder" : "network")
                                    .foregroundStyle(active && i == pane.index ? Color.accentColor : .secondary)
                                    .help(tab.place.id)
                                Text(tab.place.title).lineLimit(1).truncationMode(.middle).frame(maxWidth:145).help(tab.place.id)
                                if pane.tabs.count > 1 {
                                    Button { pane.close(i) } label: { Image(systemName:"xmark").font(.caption2) }
                                        .buttonStyle(.borderless).accessibilityLabel(tr("menu.closeTab")).help(tr("menu.closeTab"))
                                }
                            }.padding(.horizontal,9).frame(height:25)
                                .background(i == pane.index ? Color(nsColor:.controlBackgroundColor) : .clear,in:RoundedRectangle(cornerRadius:6))
                                .contentShape(Rectangle()).onTapGesture { activate(); pane.index = i; pane.reset() }
                                .id(tab.id)
                        }
                    }
                }.scrollIndicators(.hidden)
                    .onChange(of:pane.tabs[pane.index].id) { _,id in reader.scrollTo(id) }
            }
            Button { activate(); pane.go(pane.current,new:true) } label: { Image(systemName:"plus").frame(width:22) }
                .buttonStyle(.borderless).accessibilityLabel(tr("menu.newTab")).help(tr("menu.newTab"))
        }.padding(.horizontal,6).frame(height:34).font(.system(size:12,weight:.medium))
            .background(active ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.07))
    }
    private var crumbs: some View {
        let isFavorite = app.favorites.contains(pane.current)
        let favoriteAction = isFavorite ? tr("sidebar.unfavorite") : tr("help.addFavorite")
        return HStack(spacing:6) {
            Button { activate(); app.parent() } label: { Image(systemName:"arrow.up") }
                .disabled(pane.current.path == "/").accessibilityLabel(tr("menu.parent")).help(tr("menu.parent"))
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing:5) {
                        if pane.current.ancestors.count > 4 {
                            Menu("…") {
                                ForEach(pane.current.ancestors.dropLast(3)) { p in
                                    Button(p.title) { pane.go(p) }
                                }
                            }.fixedSize().accessibilityLabel(tr("help.ancestors")).help(tr("help.ancestors"))
                        }
                        ForEach(pane.current.ancestors.suffix(pane.current.ancestors.count > 4 ? 3 : 4)) { part in
                            if part.path != "/" { Image(systemName:"chevron.right").font(.system(size:8,weight:.semibold)).foregroundStyle(.tertiary) }
                            Button { pane.go(part) } label: {
                                if part.path == "/" { Image(systemName:part.remote == nil ? "internaldrive" : "network") }
                                else { Text(part.title).lineLimit(1).truncationMode(.middle).fontWeight(part == pane.current ? .semibold : .regular).frame(maxWidth:112) }
                            }.id(part).help(part.id)
                        }
                    }.frame(height:29)
                }.scrollIndicators(.hidden)
                    .onAppear { proxy.scrollTo(pane.current,anchor:.trailing) }
                    .onChange(of:pane.current) { _,x in proxy.scrollTo(x,anchor:.trailing) }
            }
            if pane.loading { ProgressView().controlSize(.small).help(tr("pane.loading")) }
            Button { app.bookmark(pane.current) } label: {
                Image(systemName:isFavorite ? "star.fill":"star")
            }.accessibilityLabel(favoriteAction).help(favoriteAction)
            Button { app.refresh(pane) } label: { Image(systemName:"arrow.clockwise") }
                .accessibilityLabel(tr("menu.refresh")).help(tr("menu.refresh"))
        }.font(.system(size:12)).buttonStyle(.plain).padding(.horizontal,10).frame(height:32)
    }

    @ViewBuilder private var contents: some View {
        let items = pane.visible
        VStack(spacing:0) {
            if !pane.search.isEmpty {
                HStack {
                    Text(tr("pane.search",["query":pane.search])).lineLimit(1).help(pane.search)
                    Spacer()
                    Button(tr("action.close")) { pane.refresh() }.buttonStyle(.link).help(tr("help.closeSearch"))
                }.padding(7).background(.quaternary)
            }
            Group {
                if let msg = pane.message {
                    ContentUnavailableView(tr("pane.inaccessible"),systemImage:"folder.badge.questionmark",description:Text(msg))
                } else if items.isEmpty {
                    ContentUnavailableView(pane.loading ? tr("pane.loading") : (pane.filter.isEmpty && pane.search.isEmpty ? tr("pane.empty") : tr("pane.noResults")),systemImage:pane.loading ? "ellipsis" : "folder")
                } else {
                    switch pane.mode {
                    case .list: table(items)
                    case .grid: grid(items)
                    case .columns:
                        HSplitView {
                            ColumnBrowser(pane:pane).frame(minWidth:110,idealWidth:150,maxWidth:260)
                            table(items)
                        }
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
    private func gitBadge(_ status: String) -> some View {
        Text(status).font(.system(size:10,weight:.bold,design:.monospaced))
            .foregroundStyle(status == "??" ? Color.green : .orange)
            .help(status == "??" ? tr("help.untracked") : tr("help.gitStatus",["status":status]))
    }
    private func table(_ items: [Entry]) -> some View {
        Table(of:Entry.self,selection:$pane.selection,sortOrder:$pane.sortOrder) {
            TableColumn(tr("pane.name"),sortUsing:EntrySort(.name)) { e in
                HStack(spacing:6) {
                    FileIcon(entry:e,size:density.listIcon)
                    Text(e.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:0)
                    if !e.tags.isEmpty { Image(systemName:"tag.fill").font(.caption2).foregroundStyle(.orange).help(e.tags.joined(separator:", ")) }
                    if !e.git.isEmpty { gitBadge(e.git).lineLimit(1).layoutPriority(1) }
                }.help(e.id)
            }.width(min:110,ideal:245)
            TableColumn(tr("pane.size"),sortUsing:EntrySort(.size)) { e in
                Text(e.bytes).foregroundStyle(.secondary).monospacedDigit().frame(maxWidth:.infinity,alignment:.trailing)
            }.width(min:58,ideal:75,max:116)
            TableColumn(tr("pane.modified"),sortUsing:EntrySort(.date)) { e in Text(e.modified).foregroundStyle(.secondary).lineLimit(1) }.width(min:90,ideal:128)
            TableColumn(tr("pane.kind"),sortUsing:EntrySort(.kind)) { e in Text(e.kind).foregroundStyle(.secondary).lineLimit(1) }.width(min:70,ideal:100,max:180)
        } rows: {
            ForEach(items) { entry in
                // A drag gesture on the name cell can swallow mouseUp before the table selects the row.
                TableRow(entry).itemProvider {
                    app.dragProvider(entry)
                }
            }
        }.font(.system(size:density.listFont)).tableStyle(.inset(alternatesRowBackgrounds:true))
        .contextMenu(forSelectionType:String.self) { ids in
            FileMenu(pane:pane,ids:ids)
        } primaryAction: { ids in
            if let e = items.first(where:{ ids.contains($0.id) }) { app.openItem(e,in:pane) }
        }
        .focused($focused)
        .onCopyCommand {
            pane.chosen.compactMap { entry in entry.place.url.map { NSItemProvider(object:$0 as NSURL) } }
        }
        .onPasteCommand(of:[.fileURL]) { _ in activate(); app.paste() }
        .onKeyPress(.space) { app.previewItem(); return .handled }
        .onKeyPress(.return) { if let e = pane.chosen.first { app.openItem(e,in:pane) }; return .handled }
        .onKeyPress(.tab) { if app.dual { app.isLeft.toggle() }; return .handled }
        .id(pane.current)
    }
    private func grid(_ items: [Entry]) -> some View {
        ScrollView {
            LazyVGrid(columns:[GridItem(.adaptive(minimum:density.gridMin),spacing:8)],spacing:10) {
                ForEach(items) { e in
                    VStack(spacing:5) {
                        FileIcon(entry:e,size:density.gridIcon)
                            .overlay(alignment:.bottomTrailing) {
                                if !e.git.isEmpty {
                                    gitBadge(e.git).fixedSize().padding(.horizontal,4).padding(.vertical,1)
                                        .background(.background,in:Capsule())
                                }
                            }
                        Text(e.name).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center).font(.callout)
                    }.padding(5).frame(maxWidth:.infinity,minHeight:98,alignment:.top)
                    .background(pane.selection.contains(e.id) ? Color.accentColor.opacity(0.22) : .clear,in:RoundedRectangle(cornerRadius:8))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        activate()
                        // Use the system click count so the first click selects without waiting for a second.
                        let event = NSApp.currentEvent
                        if event?.modifierFlags.contains(.command) == true {
                            pane.selection.formSymmetricDifference([e.id])
                        } else if event?.type == .leftMouseUp, event?.clickCount == 2 {
                            app.openItem(e,in:pane)
                        } else {
                            pane.selection = [e.id]
                        }
                    }
                    .onDrag { app.dragProvider(e) ?? NSItemProvider() }
                    .contextMenu { FileMenu(pane:pane,ids:[e.id]) }
                    .help(e.id)
                }
            }.padding(10)
        }
    }
    private var footer: some View {
        HStack(spacing:7) {
            Menu {
                Picker(tr("pane.sort"),selection:$pane.sort) { ForEach(SortKey.allCases,id:\.self) { Text($0.title).tag($0) } }
                Toggle(tr("pane.ascending"),isOn:$pane.ascending)
            } label: { Image(systemName:"arrow.up.arrow.down") }.menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(tr("pane.sort"))
                .help(pane.ascending ? tr("help.sortAscending",["key":pane.sort.title]) : tr("help.sortDescending",["key":pane.sort.title]))
            if pane.selection.isEmpty {
                Text(pane.visible.count == 1 ? tr("pane.item") : tr("pane.items",["count":String(pane.visible.count)]))
            } else {
                Text(pane.selection.count == 1 ? tr("pane.selectedOne") : tr("pane.selectedMany",["count":String(pane.selection.count)]))
            }
            if let free = pane.free, free > 0 { Text(tr("pane.free",["size":formatBytes(free)])).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength:0)
            Image(systemName:"line.3.horizontal.decrease").foregroundStyle(.secondary).help(tr("help.filter"))
            TextField(tr("pane.filter"),text:$pane.filter).textFieldStyle(.plain).frame(minWidth:55,idealWidth:85,maxWidth:135)
                .help(tr("help.filter"))
                .onChange(of:pane.filter) { _,_ in pane.selection = [] }
            if !pane.filter.isEmpty {
                Button { pane.filter = "" } label: { Image(systemName:"xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel(tr("help.clearFilter")).help(tr("help.clearFilter"))
            }
        }.font(.system(size:11)).padding(.horizontal,9).frame(height:29)
        .background(.bar)
    }
}

struct ColumnBrowser: View {
    let pane: Pane
    @State private var siblings = [Entry]()
    var body: some View {
        List(siblings) { e in
            Button { pane.go(e.place) } label: {
                Label(e.name,systemImage:"folder").lineLimit(1).foregroundStyle(e.place == pane.current ? Color.accentColor : .primary)
            }.buttonStyle(.plain).help(e.id)
        }.task(id:pane.current) {
            let root = pane.current.parent
            let result = (try? await Tool.browse { try Storage.list(root,hidden:false) }) ?? []
            if !Task.isCancelled { siblings = result.filter(\.folder).sorted { $0.name < $1.name } }
        }
    }
}

struct FileMenu: View {
    @Environment(Browser.self) var app
    let pane: Pane
    let ids: Set<String>
    func select() { app.isLeft = pane === app.left; pane.selection = ids }
    var body: some View {
        if let item = pane.visible.first(where:{ ids.contains($0.id) }) {
            Button(tr("menu.open")) { select(); app.openItem(item,in:pane) }
            if let url = item.place.url, !item.folder {
                Menu(tr("menu.openWith")) {
                    ForEach(NSWorkspace.shared.urlsForApplications(toOpen:url),id:\.self) { target in
                        Button(target.deletingPathExtension().lastPathComponent) {
                            NSWorkspace.shared.open([url],withApplicationAt:target,configuration:NSWorkspace.OpenConfiguration())
                        }
                    }
                }
            }
            if item.folder {
                Button(tr("menu.openNewTab")) { select(); pane.go(item.place,new:true) }
                Button(tr("menu.toggleFavorite")) { app.bookmark(item.place) }
            } else {
                Button(tr("menu.quickLook")) { select(); app.previewItem() }
                Button(tr("menu.edit")) { select(); app.show(.edit) }
                    .disabled(ids.count != 1 || item.link || (item.place.isSSH && item.sshAttributes?.regular != true))
            }
            Divider()
            Button(tr("menu.rename")) { select(); app.show(ids.count == 1 ? .rename : .multi,item.name) }
            if item.canSetPermissions {
                Button(tr("ssh.chmod")) { select(); app.show(.permissions) }.disabled(ids.count != 1)
            }
            Button(tr("menu.copyPath")) { select(); app.clipboard(paths:true) }
            if app.dual {
                let destination = (pane === app.left ? app.right : app.left).current
                let copyLabel = item.place.isSSH && destination.remote == nil ? tr("ssh.download") :
                    (item.place.remote == nil && destination.isSSH ? tr("ssh.upload") : tr("menu.copyToOther"))
                Button(copyLabel) { select(); app.send(false) }
                Button(tr("menu.moveToOther")) { select(); app.send(true) }.disabled(pane.current.remote != (pane === app.left ? app.right : app.left).current.remote)
            }
            if let url = item.place.url {
                Divider()
                if !item.folder && ids.count == 1 {
                    Button(tr("git.diff")) { select(); app.show(.gitDiff) }.disabled(app.gitOperation != nil)
                }
                Button(tr("menu.finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button(tr("menu.tags")) { select(); app.show(.tag,item.tags.joined(separator:", ")) }
                Button(tr("menu.compress")) { select(); app.archive(extract:false) }
                if item.ext == "zip" { Button(tr("menu.extract")) { select(); app.archive(extract:true) } }
                Divider()
                Button(tr("menu.trash"),role:.destructive) { select(); app.trash = app.selected.map(\.place) }
            }
        } else {
            Button(tr("menu.newFolder")) { select(); app.show(.folder) }
            Button(tr("menu.paste")) { select(); app.paste() }
        }
    }
}

import SwiftUI
import Quartz

struct Sidebar: View {
    @Environment(Browser.self) var app
    var locations: @Sendable () -> ([MountedVolume], Place?) = {
        let url = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        return (MountedVolume.list(),fm.fileExists(atPath:url.path) ? Place(url.path) : nil)
    }
    @State private var volumes = [MountedVolume]()
    @State private var volumeRevision = 0
    @State private var cloud: Place?
    @AppStorage("hidden") private var hidden = false
    @FocusState private var focused: Bool
    private var tree: FolderTree { app.tree }

    private struct Navigation: Equatable {
        let tab: UUID
        let place: Place
        let roots: [Place]
        let hidden: Bool
    }

    static func indentationStep(width: CGFloat, deepestLevel: Int) -> CGFloat {
        // Share the available space across all levels, reserving room for the
        // sidebar insets, disclosure button, folder icon and a readable label.
        let available = max(0,width - 124)
        return min(11,available / CGFloat(max(1,deepestLevel)))
    }

    var body: some View {
        let pane = app.active
        let navigation = Navigation(tab:pane.tabs[pane.index].id,place:pane.current,roots:tree.roots,hidden:hidden)
        let rows = app.showTree ? tree.rows : []
        let deepestLevel = rows.lazy.map(\.depth).max() ?? 0
        ScrollViewReader { reader in
            GeometryReader { geometry in
                list(rows,indent:Self.indentationStep(width:geometry.size.width,deepestLevel:deepestLevel))
                    .focused($focused)
                    .onChange(of:focused) { tree.focused = app.showTree && focused }
                    .onKeyPress(keys:[.upArrow,.downArrow,.leftArrow,.rightArrow,.return]) { press in
                        guard press.modifiers.intersection([.command,.option,.control,.shift]).isEmpty else { return .ignored }
                        return move(press.key,in:rows,reader:reader)
                    }
                    .task(id:app.showTree ? navigation : nil) {
                        guard app.showTree else { return }
                        guard let place = await tree.reveal(navigation.place), !Task.isCancelled else { return }
                        tree.cursor = place
                        reader.scrollTo(place)
                    }
            }
        }
        .task(id:volumeRevision) {
            let (mounted,drive) = await Task.detached(operation:locations).value
            guard !Task.isCancelled else { return }
            for old in volumes where !mounted.contains(where:{ $0.url == old.url && $0.mountID == old.mountID }) {
                tree.collapse(Place(old.url.path))
            }
            volumes = mounted
            cloud = drive
            updateTree()
        }
        .onChange(of:hidden) { updateTree() }
        .onChange(of:app.showTree) { updateTree() }
        .onChange(of:app.openRemotes) { updateTree() }
        .onDisappear { pauseTree() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didMountNotification)) { _ in volumeRevision += 1 }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didUnmountNotification)) { _ in volumeRevision += 1 }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didRenameVolumeNotification)) { _ in volumeRevision += 1 }
    }

    private func updateTree() {
        guard app.showTree else { pauseTree(); return }
        let sshRoots = app.openRemotes.map { Place("/",on:$0) }.filter(\.isSSH)
        let local = volumes.map { Place($0.url.path) } + [cloud].compactMap { $0 }
        tree.configure(roots:local + sshRoots,hidden:hidden)
        app.left.tree = tree
        app.right.tree = tree
    }

    private func pauseTree() {
        app.left.tree = nil
        app.right.tree = nil
        tree.pause()
    }

    private func list(_ rows: [FolderTree.Row], indent: CGFloat) -> some View {
        List {
            Section(tr("sidebar.favorites")) {
                ForEach(PresetFavorites.all.filter { !app.hiddenFavorites.contains($0.id) }) { preset in
                    row(preset.title,preset.icon,preset.place)
                }
                ForEach(app.favorites) { item in
                    row(item.isSSH ? item.serverName + " · " + item.title : item.title,item.remote == nil ? "folder":"network",item)
                        .contextMenu { Button(tr("sidebar.unfavorite")) { app.bookmark(item) } }
                }
            }
            Section(tr("sidebar.locations")) {
                if app.showTree {
                    ForEach(rows) { item in treeRow(item,indent:indent) }
                } else {
                    ForEach(volumes) { volume in
                        let place = Place(volume.url.path)
                        HStack(spacing:4) {
                            row(volume.name,volumeIcon(volume),place)
                            if volume.canUnmount { ejectVolume(volume) }
                        }
                        .listRowBackground(app.active.current == place ? Color.accentColor.opacity(0.13) : Color.clear)
                        .contextMenu { if volume.canUnmount { unmountButton(volume) } }
                    }
                    if let cloud { row(tr("sidebar.icloud"),"icloud",cloud) }
                }
                ForEach(app.openRemotes,id:\.self) { remote in
                    if !app.showTree || !Place("/",on:remote).isSSH { remoteRow(remote) }
                }
                Button { app.show(.connect) } label: { Label(tr("menu.connect"),systemImage:"network") }.buttonStyle(.plain)
                    .help(tr("toolbar.connectHelp"))
            }
            Section(tr("sidebar.workspaces")) {
                ForEach(app.spaces) { s in
                    Button { app.left.restore(s.left); app.right.restore(s.right); app.dual = true } label: {
                        Label(s.name,systemImage:"rectangle.split.2x1")
                    }.buttonStyle(.plain).help(tr("help.restoreWorkspace",["name":s.name])).contextMenu {
                        Button(tr("action.remove")) { app.spaces.removeAll { $0.id == s.id }; app.save(app.spaces,"spaces") }
                    }
                }
                Button { app.show(.workspace) } label: { Label(tr("sidebar.save"),systemImage:"plus.circle") }.buttonStyle(.plain)
                    .help(tr("help.saveWorkspace"))
            }
        }.listStyle(.sidebar)
    }

    private func move(_ key: KeyEquivalent, in rows: [FolderTree.Row], reader: ScrollViewProxy) -> KeyPress.Result {
        guard let index = rows.firstIndex(where:{ $0.id == tree.cursor }) ?? rows.indices.first else { return .ignored }
        let item = rows[index]
        var destination = item.id
        switch key {
        case .upArrow:
            if index > 0 { destination = rows[index - 1].id }
        case .downArrow:
            if index + 1 < rows.count { destination = rows[index + 1].id }
        case .leftArrow:
            if tree.expanded.contains(item.id) && !tree.isLeaf(item.id) { tree.collapse(item.id) }
            else if item.depth > 0 { destination = item.id.parent }
        case .rightArrow:
            if !tree.expanded.contains(item.id) || tree.errors[item.id] != nil { tree.load(item.id) }
            else if index + 1 < rows.count, rows[index + 1].depth > item.depth { destination = rows[index + 1].id }
        case .return: open(item.id)
        default: return .ignored
        }
        tree.cursor = destination
        reader.scrollTo(destination)
        return .handled
    }

    private func open(_ place: Place) {
        tree.cursor = place
        // PaneView observes navigation before SwiftUI delivers the focus change.
        tree.focused = true
        focused = true
        if app.active.current != place { app.active.go(place) }
    }

    private func treeRow(_ item: FolderTree.Row, indent: CGFloat) -> some View {
        let place = item.id
        let volume = item.depth == 0 && place.remote == nil ? volumes.first { $0.url.path == place.path } : nil
        let title = volume?.name ?? (place == cloud ? tr("sidebar.icloud") : place.title)
        let sshRoot = place.isSSH && item.depth == 0
        let icon = sshRoot ? "network" : (volume.map(volumeIcon) ?? (place == cloud ? "icloud" : "folder.fill"))
        let expanded = tree.expanded.contains(place)
        let leaf = tree.isLeaf(place)
        let disclosure = expanded ? tr("sidebar.collapse",["name":title]) : tr("sidebar.expand",["name":title])
        return VStack(alignment:.leading,spacing:2) {
            HStack(spacing:3) {
                Button {
                    tree.cursor = place
                    focused = true
                    tree.toggle(place)
                } label: {
                    Image(systemName:expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size:10,weight:.semibold)).foregroundStyle(.secondary)
                        .frame(width:16,height:22).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(disclosure).help(disclosure)
                    .disabled(leaf).opacity(leaf ? 0 : 1).accessibilityHidden(leaf)
                Button {
                    open(place)
                    if !leaf, let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount == 2 {
                        tree.toggle(place)
                    }
                } label: {
                    HStack(spacing:5) {
                        Image(systemName:icon).foregroundStyle(Color.accentColor).frame(width:17)
                        Text(title).lineLimit(1).truncationMode(.middle)
                    }.frame(maxWidth:.infinity,alignment:.leading).frame(height:22).contentShape(Rectangle())
                }.buttonStyle(.plain).help(place.id)
                if tree.loading[place] != nil { ProgressView().controlSize(.small).help(tr("pane.loading")) }
                if let volume, volume.canUnmount { ejectVolume(volume) }
                if sshRoot, let remote = place.remote {
                    eject(tr("sidebar.disconnect",["name":title]),inProgress:false) { app.disconnect(remote:remote) }
                }
            }
            if let error = tree.errors[place] {
                Button { tree.load(place) } label: {
                    Label(tr("sidebar.retry"),systemImage:"exclamationmark.triangle")
                        .foregroundStyle(.secondary).font(.caption)
                }.buttonStyle(.plain).padding(.leading,19).help(error)
            }
        }
        .padding(.leading,CGFloat(item.depth) * indent)
        .overlay {
            if focused && tree.cursor == place {
                RoundedRectangle(cornerRadius:5).strokeBorder(Color.accentColor).allowsHitTesting(false)
            }
        }
        .listRowBackground(app.active.current == place ? Color.accentColor.opacity(0.16) : Color.clear)
        .contextMenu {
            Button(tr("menu.openNewTab")) { app.active.go(place,new:true) }
            Button(tr("menu.openOtherPane")) { app.other.go(place) }.disabled(!app.dual)
            Button(app.favorites.contains(place) ? tr("sidebar.unfavorite") : tr("help.addFavorite")) { app.bookmark(place) }
            Button(tr("menu.refresh")) { tree.load(place) }
            if sshRoot, let remote = place.remote {
                Button(tr("sidebar.disconnect",["name":title]),systemImage:"eject") { app.disconnect(remote:remote) }
            }
            if let volume, volume.canUnmount {
                Divider()
                unmountButton(volume)
            }
        }
    }

    private func volumeIcon(_ volume: MountedVolume) -> String {
        volume.kind == .network ? "network" : (volume.url.path == "/" ? "internaldrive" : "externaldrive")
    }

    private func ejectVolume(_ volume: MountedVolume) -> some View {
        eject(volume.actionTitle,inProgress:app.unmounting?.url == volume.url) {
            Task { await app.unmount(volume) }
        }
    }

    private func unmountButton(_ volume: MountedVolume) -> some View {
        Button(volume.actionTitle,systemImage:"eject") { Task { await app.unmount(volume) } }
            .disabled(app.unmounting != nil)
    }

    @ViewBuilder private func eject(_ title: String, inProgress: Bool, action: @escaping () -> Void) -> some View {
        if inProgress {
            ProgressView().controlSize(.small).accessibilityLabel(title)
        } else {
            Button(action:action) { Image(systemName:"eject.fill").frame(width:20,height:20) }
                .buttonStyle(.borderless).accessibilityLabel(title).help(title)
                .disabled(app.unmounting != nil)
        }
    }

    private func remoteRow(_ remote: String) -> some View {
        let place = Place("/",on:remote)
        let title = tr("sidebar.disconnect",["name":remote])
        return HStack(spacing:4) {
            row(place.isSSH ? place.serverName : remote + ":","network",place)
            eject(title,inProgress:false) { app.disconnect(remote:remote) }
        }
        .listRowBackground(app.active.current == place ? Color.accentColor.opacity(0.13) : Color.clear)
        .contextMenu {
            Button(title,systemImage:"eject") { app.disconnect(remote:remote) }.disabled(app.unmounting != nil)
        }
    }

    private func row(_ title: String,_ icon: String,_ place: Place) -> some View {
        Button { app.active.go(place) } label: {
            Label { Text(title).lineLimit(1) } icon: { Image(systemName:icon).foregroundStyle(Color.accentColor) }
                .frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,3).contentShape(Rectangle())
        }.buttonStyle(.plain).help(place.id)
            .listRowBackground(app.active.current == place ? Color.accentColor.opacity(0.13) : Color.clear)
    }
}

struct QuickPreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView { QLPreviewView(frame:.zero,style:.compact)! }
    func updateNSView(_ view: QLPreviewView,context:Context) { view.previewItem = url as NSURL }
}
struct Inspector: View {
    @Environment(Browser.self) var app
    var body: some View {
        @Bindable var app = app
        VStack(spacing:8) {
            Picker(tr("menu.inspector"),selection:$app.inspectorPage) {
                Text(tr("inspector.info")).help(tr("help.info")).tag(0)
                Text(tr("inspector.activity")).help(tr("help.activity")).tag(1)
                Text(tr("inspector.log")).help(tr("help.log")).tag(2)
            }.labelsHidden().pickerStyle(.segmented).padding(8)
            switch app.inspectorPage {
            case 0:
                if let e = app.selected.first {
                    if let url = e.place.url, !e.folder, app.unmounting == nil { QuickPreview(url:url).frame(height:190) }
                    else { FileIcon(entry:e,size:90).padding(20) }
                    Text(e.name).font(.headline).textSelection(.enabled).help(e.id)
                    Divider()
                    Group {
                        LabeledContent(tr("pane.kind"),value:e.kind)
                        LabeledContent(tr("pane.size"),value:e.bytes)
                        LabeledContent(tr("inspector.modified"),value:e.modified)
                        if !e.tags.isEmpty { Text(e.tags.joined(separator:", ")) }
                        if let attrs = e.sshAttributes {
                            LabeledContent(tr("ssh.permissions"),value:attrs.permissions)
                            if e.canSetPermissions, app.selected.count == 1 {
                                Button(tr("ssh.chmod")) { app.show(.permissions) }
                            }
                            if let uid = attrs.owner { LabeledContent(tr("ssh.owner"),value:String(uid)) }
                            if let gid = attrs.group { LabeledContent(tr("ssh.group"),value:String(gid)) }
                        }
                        Text(e.id).textSelection(.enabled).foregroundStyle(.secondary)
                    }.padding(.horizontal,12)
                } else { Text(tr("inspector.empty")).foregroundStyle(.secondary) }
            case 1:
                TransferInspector(manager:app.transfers)
            default:
                List(Array(app.history.enumerated()),id:\.offset) { _,line in Text(line).font(.caption).textSelection(.enabled) }
            }
            Spacer()
        }.font(.callout)
    }
}

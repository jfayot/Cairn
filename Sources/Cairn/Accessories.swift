import SwiftUI
import Quartz

struct Sidebar: View {
    @Environment(Browser.self) var app
    @State private var volumes = [URL]()
    var common: [(String,String,String)] { [(tr("sidebar.desktop"),"desktopcomputer","Desktop"),(tr("sidebar.documents"),"doc","Documents"),(tr("sidebar.downloads"),"arrow.down.circle","Downloads"),(tr("sidebar.pictures"),"photo","Pictures"),(tr("sidebar.music"),"music.note","Music"),(tr("sidebar.movies"),"film","Movies")] }
    func places() {
        volumes = fm.mountedVolumeURLs(includingResourceValuesForKeys:nil,options:[.skipHiddenVolumes]) ?? []
    }
    var body: some View {
        List {
            Section(tr("sidebar.favorites")) {
                row(home.lastPathComponent,"house",Place(home.path))
                ForEach(common,id:\.2) { title,icon,path in row(title,icon,Place(home.appendingPathComponent(path).path)) }
                row(tr("sidebar.applications"),"square.grid.2x2",Place("/Applications"))
                ForEach(app.favorites) { item in
                    row(item.title,item.remote == nil ? "folder":"network",item)
                        .contextMenu { Button(tr("sidebar.unfavorite")) { app.bookmark(item) } }
                }
            }
            Section(tr("sidebar.locations")) {
                ForEach(volumes,id:\.self) { u in
                    row(fm.displayName(atPath:u.path),u.path == "/" ? "internaldrive":"externaldrive",Place(u.path))
                }
                let cloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
                if fm.fileExists(atPath:cloud.path) { row(tr("sidebar.icloud"),"icloud",Place(cloud.path)) }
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
        }.listStyle(.sidebar).onAppear { places() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didMountNotification)) { _ in places() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didUnmountNotification)) { _ in places() }
    }
    func row(_ title: String,_ icon: String,_ place: Place) -> some View {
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
                    if let url = e.place.url, !e.folder { QuickPreview(url:url).frame(height:190) }
                    else { FileIcon(entry:e,size:90).padding(20) }
                    Text(e.name).font(.headline).textSelection(.enabled).help(e.id)
                    Divider()
                    Group {
                        LabeledContent(tr("pane.kind"),value:e.kind)
                        LabeledContent(tr("pane.size"),value:e.bytes)
                        LabeledContent(tr("inspector.modified"),value:e.modified)
                        if !e.tags.isEmpty { Text(e.tags.joined(separator:", ")) }
                        Text(e.id).textSelection(.enabled).foregroundStyle(.secondary)
                    }.padding(.horizontal,12)
                } else { Text(tr("inspector.empty")).foregroundStyle(.secondary) }
            case 1:
                if let job = app.running {
                    Text(job.title)
                    ProgressView(value:Double(app.progress),total:Double(job.items.count)).padding(.horizontal)
                        .help(tr("help.progress",["done":String(app.progress),"total":String(job.items.count)]))
                    Button(tr("inspector.stop")) { app.cancel = true }.help(tr("help.stop"))
                } else if app.pending.isEmpty { Text(tr("inspector.noTransfers")).foregroundStyle(.secondary) }
                Toggle(tr("inspector.pause"),isOn:$app.paused)
                    .help(app.paused ? tr("help.resume") : tr("help.pause"))
                    .onChange(of:app.paused) { _,_ in app.start() }
                List(app.pending) { j in
                    HStack {
                        Text(j.title).help(j.title)
                        Spacer()
                        Button("×") { app.pending.removeAll { $0.id == j.id } }
                            .accessibilityLabel(tr("help.removeTransfer")).help(tr("help.removeTransfer"))
                    }
                }
            default:
                List(Array(app.history.enumerated()),id:\.offset) { _,line in Text(line).font(.caption).textSelection(.enabled) }
            }
            Spacer()
        }.font(.callout)
    }
}

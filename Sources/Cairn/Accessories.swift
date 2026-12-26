import SwiftUI
import Quartz

struct Sidebar: View {
    @Environment(Browser.self) var app
    @State private var volumes = [MountedVolume]()
    func places() {
        volumes = MountedVolume.list()
    }
    var body: some View {
        List {
            Section(tr("sidebar.favorites")) {
                ForEach(PresetFavorites.all.filter { !app.hiddenFavorites.contains($0.id) }) { preset in
                    row(preset.title,preset.icon,preset.place)
                }
                ForEach(app.favorites) { item in
                    row(item.title,item.remote == nil ? "folder":"network",item)
                        .contextMenu { Button(tr("sidebar.unfavorite")) { app.bookmark(item) } }
                }
            }
            Section(tr("sidebar.locations")) {
                ForEach(volumes) { volume in volumeRow(volume) }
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
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didRenameVolumeNotification)) { _ in places() }
    }
    private func volumeRow(_ volume: MountedVolume) -> some View {
        let place = Place(volume.url.path)
        let title = tr("sidebar.unmount",["name":volume.name])
        let unmount: () -> Void = { Task { await app.unmount(volume) } }
        return HStack(spacing:4) {
            row(volume.name,place.path == "/" ? "internaldrive":"externaldrive",place)
            if app.unmounting == volume.url {
                ProgressView().controlSize(.small).accessibilityLabel(title)
            } else if volume.canUnmount {
                Button(action:unmount) { Image(systemName:"eject.fill").frame(width:20,height:20) }
                    .buttonStyle(.borderless).accessibilityLabel(title).help(title)
                    .disabled(app.unmounting != nil)
            }
        }
        .listRowBackground(app.active.current == place ? Color.accentColor.opacity(0.13) : Color.clear)
        .contextMenu {
            if volume.canUnmount {
                Button(title,systemImage:"eject",action:unmount).disabled(app.unmounting != nil)
            }
        }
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
                    if let url = e.place.url, !e.folder, app.unmounting == nil { QuickPreview(url:url).frame(height:190) }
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

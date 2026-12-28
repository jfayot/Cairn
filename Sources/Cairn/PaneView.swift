import SwiftUI
import AppKit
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

// SwiftUI's onDrag provides one item per tile. A native session lets a tile
// supply one pasteboard item for every selected file.
@MainActor private final class GridDragSource: NSObject, NSDraggingSource {
    private(set) var urls = [URL]()

    func begin(_ entry: Entry, in pane: Pane, app: Browser) {
        guard urls.isEmpty, let event = NSApp.currentEvent, event.type == .leftMouseDragged,
              let view = event.window?.contentView else { return }
        let entries = pane.actionIDs(for:entry).count > 1 ? pane.chosen : [entry]
        let sources = entries.compactMap { app.dragURL($0) }
        guard !sources.isEmpty, sources.count == entries.count else { return }
        let point = view.convert(event.locationInWindow,from:nil)
        let frame = NSRect(x:point.x-16,y:point.y-16,width:32,height:32)
        let symbol = sources.count > 1 ? "doc.on.doc" : (entry.folder ? "folder.fill" : "doc.fill")
        let icon = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
        let items = sources.map { url in
            let item: NSDraggingItem
            if url.isFileURL {
                item = NSDraggingItem(pasteboardWriter:url as NSURL)
            } else {
                // Keep SSH paths and session identifiers inside this process.
                let marker = NSPasteboardItem()
                marker.setString("",forType:.cairnEntry)
                item = NSDraggingItem(pasteboardWriter:marker)
            }
            item.setDraggingFrame(frame,contents:icon)
            return item
        }
        urls = sources
        view.beginDraggingSession(with:items,event:event,source:self).draggingFormation = .stack
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication || urls.allSatisfy(\.isFileURL) ? .copy : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        urls = []
    }
}

// AppKit finds the drag destination by hit-testing the view under the pointer.
// A transparent overlay registers the whole pane, including its table or grid.
private struct PaneDropTarget: NSViewRepresentable {
    @Binding var isTargeted: Bool
    let accept: ([URL]) -> Bool

    func makeNSView(context: Context) -> DropView {
        let view = DropView()
        view.update(isTargeted:$isTargeted, accept:accept)
        return view
    }
    func updateNSView(_ view: DropView, context: Context) {
        view.update(isTargeted:$isTargeted, accept:accept)
    }

    final class DropView: NSView {
        private var isTargeted: Binding<Bool>?
        private var accept: (([URL]) -> Bool)?
        private var inside = false

        override init(frame: NSRect) {
            super.init(frame:frame)
            registerForDraggedTypes([.cairnEntry,.fileURL,.URL])
        }
        required init?(coder: NSCoder) { nil }

        func update(isTargeted: Binding<Bool>, accept: @escaping ([URL]) -> Bool) {
            self.isTargeted = isTargeted
            self.accept = accept
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            setTargeted(true)
            return .copy
        }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
        override func draggingExited(_ sender: NSDraggingInfo?) { setTargeted(false) }
        override func draggingEnded(_ sender: NSDraggingInfo) { setTargeted(false) }
        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            setTargeted(false)
            if let source = sender.draggingSource as? GridDragSource {
                return accept?(source.urls) ?? false
            }
            let pb = sender.draggingPasteboard
            var urls = (pb.pasteboardItems ?? []).compactMap { item -> URL? in
                guard let value = item.string(forType:.cairnEntry) else { return nil }
                return URL(string:value)
            }
            if urls.isEmpty {
                let objects = pb.readObjects(forClasses:[NSURL.self], options:nil) ?? []
                urls = objects.compactMap { ($0 as? NSURL).map { $0 as URL } }
            }
            return accept?(urls) ?? false
        }
        private func setTargeted(_ value: Bool) {
            guard inside != value else { return }
            inside = value
            isTargeted?.wrappedValue = value
        }
    }
}

struct PaneView: View {
    @Bindable var pane: Pane
    @Environment(Browser.self) var app
    @AppStorage("density") private var densityRaw = 1
    private var density: Density { Density(rawValue:densityRaw) ?? .normal }
    @State private var dropping = false
    @State private var gridDrag = GridDragSource()
    @State private var rename = InlineRename()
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
                .overlay { PaneDropTarget(isTargeted:$dropping) { urls in app.acceptDrop(urls, into:pane) } }
            Divider()
            footer
        }
        .background(.background)
        .simultaneousGesture(TapGesture().onEnded { activate() })
        .onChange(of: app.shell.expanded) { _,open in if !open && active { focused = true } }
        .onChange(of: active) { _, value in if value { focused = true } else { rename.cancel() } }
        .onChange(of: focused) { _, value in if value { activate() } }
        .onChange(of: pane.current) { _,_ in rename.cancel(); if active && !app.tree.focused { focused = true } }
        .onChange(of: pane.selection) { _,_ in rename.cancel() }
        .onChange(of: pane.mode) { _,_ in rename.cancel() }
        .onDisappear { rename.cancel() }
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
                    ItemName(entry:e,pane:pane,app:app,rename:rename,fontSize:density.listFont)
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
            FileMenu(pane:pane,ids:ids,item:items.first { ids.contains($0.id) })
        } primaryAction: { ids in
            // A second mouse-down cancels pending edits before AppKit's double action.
            guard rename.editingID == nil, !rename.isPending else { return }
            if let e = items.first(where:{ ids.contains($0.id) }) { app.openItem(e,in:pane) }
        }
        .focused($focused)
        .onCopyCommand {
            pane.chosen.compactMap { entry in entry.place.url.map { NSItemProvider(object:$0 as NSURL) } }
        }
        .onPasteCommand(of:[.fileURL]) { _ in activate(); app.paste() }
        .onKeyPress(.space) {
            guard rename.editingID == nil else { return .ignored }
            app.previewItem(); return .handled
        }
        .onKeyPress(.return) {
            guard rename.editingID == nil else { return .ignored }
            if let e = pane.chosen.first { app.openItem(e,in:pane) }
            return .handled
        }
        .onKeyPress(.tab) {
            guard rename.editingID == nil else { return .ignored }
            if app.dual { app.isLeft.toggle() }
            return .handled
        }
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
                        ItemName(entry:e,pane:pane,app:app,rename:rename,fontSize:NSFont.smallSystemFontSize) {
                            gridClick(e,onName:true)
                        }.multilineTextAlignment(.center).font(.callout)
                    }.padding(5).frame(maxWidth:.infinity,minHeight:98,alignment:.top)
                    .background(pane.selection.contains(e.id) ? Color.accentColor.opacity(0.22) : .clear,in:RoundedRectangle(cornerRadius:8))
                    .contentShape(Rectangle())
                    .onTapGesture { gridClick(e) }
                    .gesture(DragGesture(minimumDistance:4).onChanged { _ in
                        gridDrag.begin(e,in:pane,app:app)
                    })
                    .contextMenu { FileMenu(pane:pane,ids:pane.actionIDs(for:e),item:e) }
                    .help(e.id)
                }
            }.padding(10)
        }
    }
    private func gridClick(_ entry: Entry, onName: Bool = false) {
        guard rename.editingID != entry.id else { return }
        activate()
        // Use the system click count so the first click selects without waiting for a second.
        let event = NSApp.currentEvent
        if event?.modifierFlags.contains(.command) == true {
            pane.selection.formSymmetricDifference([entry.id])
        } else if event?.type == .leftMouseUp, event?.clickCount == 2 {
            rename.cancel()
            app.openItem(entry,in:pane)
        } else if onName {
            if let event, event.type == .leftMouseUp { rename.schedule(entry,in:pane,app:app,event:event) }
        } else {
            pane.selection = [entry.id]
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

// Observe selection and editing in the cell's own view. Reading them in the
// TableColumn builder can schedule a table update after navigation removed it.
private struct ItemName: View {
    let entry: Entry
    let pane: Pane
    let app: Browser
    let rename: InlineRename
    let fontSize: CGFloat
    var gridClick: (() -> Void)?

    var body: some View {
        let label = Text(entry.name).lineLimit(gridClick == nil ? 1 : 2).truncationMode(.middle)
        if rename.editingID == entry.id {
            RenameField(entry:entry,fontSize:fontSize) { value in
                guard rename.editingID == entry.id else { return }
                rename.cancel()
                if let value { app.renameInline(entry,to:value) }
            }
        } else if pane.selection.count == 1, pane.selection.contains(entry.id) {
            // Only a label that was already selected when the click began can start editing.
            if let gridClick {
                label.onTapGesture(perform:gridClick)
            } else {
                label.background {
                    TableNameTarget { event in rename.schedule(entry,in:pane,app:app,event:event) }
                }
            }
        } else {
            label
        }
    }
}

// Observe the press without installing a gesture that competes with the table's
// double action, selection or drag tracking. Only the single selected name has a target.
private struct TableNameTarget: NSViewRepresentable {
    let press: (NSEvent) -> Void

    final class Target: NSView {
        var press: ((NSEvent) -> Void)?
        var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Target {
        let target = Target()
        target.monitor = NSEvent.addLocalMonitorForEvents(matching:.leftMouseDown) { [weak target] event in
            if let target, let window = target.window, event.window === window,
               target.visibleRect.intersection(target.bounds).contains(target.convert(event.locationInWindow,from:nil)) {
                target.press?(event)
            }
            return event
        }
        return target
    }
    func updateNSView(_ target: Target, context: Context) { target.press = press }
    static func dismantleNSView(_ target: Target, coordinator: ()) {
        if let monitor = target.monitor { NSEvent.removeMonitor(monitor) }
    }
}

@MainActor @Observable private final class InlineRename {
    private(set) var editingID: String?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var monitor: Any?
    var isPending: Bool { timer != nil }

    func cancel() {
        timer?.invalidate()
        timer = nil
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        editingID = nil
    }
    func schedule(_ entry: Entry, in pane: Pane, app: Browser, event: NSEvent) {
        cancel()
        guard let window = event.window, event.clickCount == 1, pane.selection == [entry.id],
              event.modifierFlags.isDisjoint(with:[.command,.shift,.control,.option]) else { return }
        // AppKit requests a drag provider even for clicks. Only actual movement
        // beyond normal click drift should cancel the pending rename.
        let start = event.locationInWindow
        let events: NSEvent.EventTypeMask = [.leftMouseDown,.rightMouseDown,.otherMouseDown,.leftMouseDragged,.keyDown,.scrollWheel]
        monitor = NSEvent.addLocalMonitorForEvents(matching:events) { [weak self] next in
            let point = next.locationInWindow
            if next.type != .leftMouseDragged || hypot(point.x-start.x,point.y-start.y) > 3 { self?.cancel() }
            return next
        }
        timer = Timer.scheduledTimer(withTimeInterval:NSEvent.doubleClickInterval,repeats:false) { [weak self,weak window] _ in
            MainActor.assumeIsolated {
                self?.cancel()
                guard window?.isKeyWindow == true, NSEvent.pressedMouseButtons & 1 == 0,
                      app.active === pane, pane.selection == [entry.id], app.dialog == nil else { return }
                self?.editingID = entry.id
            }
        }
    }
}

// The AppKit field editor lets us select just the stem on macOS 14.
private struct RenameField: NSViewRepresentable {
    let entry: Entry
    let fontSize: CGFloat
    let finish: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string:entry.name)
        field.font = .systemFont(ofSize:fontSize)
        field.usesSingleLineMode = true
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        field.setAccessibilityLabel(tr("dialog.rename"))
        field.delegate = context.coordinator
        RunLoop.main.perform { [weak field,weak coordinator = context.coordinator,entry] in
            MainActor.assumeIsolated {
                guard let field, let coordinator, field.delegate === coordinator else { return }
                coordinator.begin(field,entry:entry)
            }
        }
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {}
    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        field.delegate = nil
        coordinator.stopMonitoring()
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        let finish: (String?) -> Void
        private var monitor: Any?
        init(_ finish: @escaping (String?) -> Void) { self.finish = finish }
        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }
        func begin(_ field: NSTextField, entry: Entry) {
            guard let window = field.window, window.makeFirstResponder(field),
                  let editor = field.currentEditor() else { finish(nil); return }
            let name = entry.name as NSString
            let stem = entry.folder || name.pathExtension.isEmpty ? entry.name : name.deletingPathExtension
            editor.selectedRange = NSRange(location:0,length:stem.utf16.count)
            // Clicking a grid tile or empty space doesn't necessarily move keyboard focus.
            monitor = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak field] event in
                if let field, let window = field.window, event.window !== window ||
                    !field.bounds.contains(field.convert(event.locationInWindow,from:nil)) {
                    window.makeFirstResponder(nil)
                }
                return event
            }
        }
        func controlTextDidEndEditing(_ notification: Notification) {
            stopMonitoring()
            if let field = notification.object as? NSTextField { finish(field.stringValue) }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard command == #selector(NSResponder.cancelOperation(_:)) else { return false }
            stopMonitoring()
            finish(nil)
            control.abortEditing()
            return true
        }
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
    let item: Entry?
    func select() { app.isLeft = pane === app.left; pane.selection = ids }
    var body: some View {
        if let item {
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
                Button(tr("menu.quickLook")) { select(); app.previewItem(item) }
                Button(tr("menu.edit")) { select(); app.show(.edit) }
                    .disabled(ids.count != 1 || item.link || (item.place.isSSH && item.sshAttributes?.regular != true))
            }
            Divider()
            Button(tr("menu.rename")) { select(); app.show(ids.count == 1 ? .rename : .multi,item.name) }
            Button(tr("menu.duplicate")) { select(); app.duplicate() }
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
                if item.ext == "zip" { Button(tr("menu.extract")) { select(); app.archive(extract:true,item:item) } }
                Divider()
                Button(tr("menu.trash"),role:.destructive) { select(); app.trash = app.selected.map(\.place) }
            }
        } else {
            Button(tr("menu.newFolder")) { select(); app.show(.folder) }
            Button(tr("menu.paste")) { select(); app.paste() }
        }
    }
}

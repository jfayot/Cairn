import SwiftUI
import AppKit

extension NSPasteboard.PasteboardType {
    // SwiftUI can leave public URL drag data empty in the app process, so internal
    // drags also carry a private lazily resolved entry payload.
    static let cairnEntry = NSPasteboard.PasteboardType("local.cairn.entry")
}

enum Mode: String, Codable, CaseIterable {
    case list = "list.bullet", grid = "square.grid.2x2", columns = "rectangle.split.3x1"
    var title: String {
        switch self {
        case .list: tr("view.list")
        case .grid: tr("view.grid")
        case .columns: tr("view.columns")
        }
    }
}
struct Snapshot: Codable {
    var places: [Place]
    var index: Int
    var mode: Mode
}
struct Workspace: Identifiable, Codable {
    var name: String
    var left: Snapshot
    var right: Snapshot
    var id: String { name }
}
struct SessionTab: Codable { var place: Place; var past: [Place]; var future: [Place] }
struct SessionPane: Codable {
    var tabs: [SessionTab]
    var mode: Mode
    var index: Int?  // Older sessions only stored the tab list.
}
struct Session: Codable { var left: SessionPane; var right: SessionPane }

enum Density: Int, CaseIterable {
    case compact = 0, normal = 1, comfortable = 2
    var listIcon: CGFloat { [13,17,22][rawValue] }
    var listFont: CGFloat { [11,12,13][rawValue] }
    var gridIcon: CGFloat { [40,52,68][rawValue] }
    var gridMin: CGFloat { [76,90,108][rawValue] }
}
struct Tab: Identifiable {
    let id = UUID()
    var place: Place
    var past = [Place]()
    var future = [Place]()
}
enum SortKey: CaseIterable {
    case name, size, date, kind
    var title: String {
        switch self {
        case .name: tr("pane.name")
        case .size: tr("pane.size")
        case .date: tr("pane.modified")
        case .kind: tr("pane.kind")
        }
    }
}
// Sort comparator for table column headers; folders always stay on top.
struct EntrySort: Foundation.SortComparator {
    var key: SortKey
    var order: Foundation.SortOrder = .forward
    init(_ key: SortKey, ascending: Bool = true) { self.key = key; order = ascending ? .forward : .reverse }
    func compare(_ lhs: Entry, _ rhs: Entry) -> ComparisonResult {
        if lhs.folder != rhs.folder { return lhs.folder ? .orderedAscending : .orderedDescending }
        let x = order == .reverse ? rhs : lhs, y = order == .reverse ? lhs : rhs
        switch key {
        case .size where x.size != y.size: return x.size < y.size ? .orderedAscending : .orderedDescending
        case .date where x.date != y.date: return x.date < y.date ? .orderedAscending : .orderedDescending
        case .kind where x.ext != y.ext: return x.ext < y.ext ? .orderedAscending : .orderedDescending
        default: return x.name.localizedStandardCompare(y.name)
        }
    }
}

struct PresetFavorite: Identifiable {
    let place: Place
    let icon: String
    var title: String
    var id: String { place.id }
}
enum PresetFavorites {
    static var all: [PresetFavorite] { [
        PresetFavorite(place: Place(home.path), icon:"house", title: home.lastPathComponent),
        PresetFavorite(place: Place(home.appendingPathComponent("Desktop").path), icon:"desktopcomputer", title: tr("sidebar.desktop")),
        PresetFavorite(place: Place(home.appendingPathComponent("Documents").path), icon:"doc", title: tr("sidebar.documents")),
        PresetFavorite(place: Place(home.appendingPathComponent("Downloads").path), icon:"arrow.down.circle", title: tr("sidebar.downloads")),
        PresetFavorite(place: Place(home.appendingPathComponent("Pictures").path), icon:"photo", title: tr("sidebar.pictures")),
        PresetFavorite(place: Place(home.appendingPathComponent("Music").path), icon:"music.note", title: tr("sidebar.music")),
        PresetFavorite(place: Place(home.appendingPathComponent("Movies").path), icon:"film", title: tr("sidebar.movies")),
        PresetFavorite(place: Place("/Applications"), icon:"square.grid.2x2", title: tr("sidebar.applications")),
    ] }
}

@MainActor @Observable final class Pane {
    var tabs: [Tab]
    var index = 0
    var mode = Mode.list
    var selection = Set<String>()
    var rows = [Entry]() { didSet { rebuild() } }
    var filter = "" { didSet { rebuild() } }
    var search = ""
    var message: String?
    var loading = false
    var sortOrder = [EntrySort(.name)] { didSet { rebuild() } }
    var sort: SortKey {
        get { sortOrder.first?.key ?? .name }
        set { sortOrder = [EntrySort(newValue, ascending: ascending)] }
    }
    var ascending: Bool {
        get { sortOrder.first?.order != .reverse }
        set { sortOrder = [EntrySort(sort, ascending: newValue)] }
    }
    var free: Int64?
    @ObservationIgnored var task: Task<Void,Never>?
    @ObservationIgnored var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored var delayed: Task<Void,Never>?
    @ObservationIgnored weak var tree: FolderTree?
    var current: Place { tabs[index].place }
    var snapshot: Snapshot { Snapshot(places: tabs.map(\.place), index: index, mode: mode) }
    var session: SessionPane {
        SessionPane(tabs:tabs.map { SessionTab(place:$0.place,past:$0.past,future:$0.future) },mode:mode,index:index)
    }
    private(set) var visible = [Entry]()
    private func rebuild() {
        let q = filter
        let matched = q.isEmpty ? rows : rows.filter { e in
            e.name.localizedStandardContains(q) || e.tags.contains { $0.localizedStandardContains(q) }
        }
        visible = matched.sorted(using: sortOrder.first ?? EntrySort(.name))
    }
    var chosen: [Entry] { selection.isEmpty ? [] : visible.filter { selection.contains($0.id) } }
    func actionIDs(for entry: Entry) -> Set<String> {
        selection.contains(entry.id) ? selection : [entry.id]
    }
    init(_ url: URL) {
        tabs = [Tab(place: Place(url.path))]
        // Startup defaults; the footer menus and saved workspaces override them per pane.
        let defaults = UserDefaults.standard
        if let view = defaults.string(forKey:"defaultView"), let mode = Mode(rawValue:view) { self.mode = mode }
        if let index = defaults.object(forKey:"defaultSort") as? Int, SortKey.allCases.indices.contains(index) { sort = SortKey.allCases[index] }
        ascending = defaults.object(forKey:"defaultAscending") as? Bool ?? true
    }
    func restoreSession(_ s: SessionPane) {
        guard !s.tabs.isEmpty else { return }
        index = 0
        tabs = s.tabs.map { Tab(place:$0.place,past:$0.past,future:$0.future) }
        if let i = s.index, tabs.indices.contains(i) { index = i }
        mode = s.mode
    }
    func restore(_ s: Snapshot) {
        guard s.places.indices.contains(s.index) else { return }
        index = 0
        tabs = s.places.map { Tab(place: $0) }
        index = s.index
        mode = s.mode
        reset()
    }
    func reset() {
        rows = []; selection = []; filter = ""; search = ""; refresh()
    }
    func go(_ p: Place, new: Bool = false) {
        if new {
            tabs.append(Tab(place: p)); index = tabs.count - 1
        } else if p != current {
            let from = current
            tabs[index].past.append(from)
            tabs[index].future.removeAll()
            tabs[index].place = p
        }
        reset()
    }
    func back(_ reverse: Bool = false) {
        let from = current
        if reverse, let to = tabs[index].future.popLast() {
            tabs[index].past.append(from); tabs[index].place = to
        } else if !reverse, let to = tabs[index].past.popLast() {
            tabs[index].future.append(from); tabs[index].place = to
        } else { return }
        reset()
    }
    func close(_ i: Int) {
        guard tabs.indices.contains(i), tabs.count > 1 else { return }
        if i < index || index == tabs.count - 1 { index -= 1 }
        tabs.remove(at: i)
        reset()
    }
    func stopLoading() {
        task?.cancel(); delayed?.cancel(); watcher?.cancel(); watcher = nil
        loading = false
    }
    func returnHome(where matches: (Place) -> Bool) {
        let reload = matches(current)
        for (i,tab) in tabs.enumerated() where matches(tab.place) {
            tabs[i].past.append(tab.place)
            tabs[i].place = Place(home.path)
            tabs[i].future.removeAll()
        }
        if reload { reset() }
    }
    func refresh(query: String = "", content: Bool = false) {
        stopLoading()
        let target = current
        let hidden = UserDefaults.standard.bool(forKey:"hidden")
        let git = UserDefaults.standard.object(forKey:"git") as? Bool ?? true
        loading = true; message = nil; search = query; free = nil
        if !query.isEmpty { filter = ""; selection = [] }
        task = Task {
            do {
                let (result, space) = try await Tool.browse {
                    let result = try query.isEmpty ? Storage.list(target, hidden: hidden, git: git) :
                        Search.find(target, query: query, hidden: hidden, content: content)
                    let resources = try? target.url?.resourceValues(forKeys: [.volumeAvailableCapacityKey])
                    return (result, resources?.volumeAvailableCapacity.map { Int64($0) })
                }
                guard !Task.isCancelled else { return }
                rows = result; free = space
                selection.formIntersection(Set(result.map(\.id)))
                if query.isEmpty, let url = target.url { watch(url) }
            } catch {
                guard !Task.isCancelled else { return }
                rows = []; selection = []; message = error.localizedDescription
            }
            loading = false
        }
    }
    func watch(_ url: URL) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write,.rename,.delete], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.delayed?.cancel()
            self.delayed = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, !Task.isCancelled else { return }
                self.refresh()
                if let tree = self.tree, tree.expanded.contains(self.current) { tree.load(self.current) }
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        watcher = source
        source.resume()
    }
}

enum Dialog: String, Identifiable {
    case folder, file, rename, path, workspace, connect, multi, search, compare, quick, archive, diff, gitStatus, gitDiff, commit, tag, edit, permissions, help
    var id: String { rawValue }
    var title: String {
        switch self {
        case .folder: tr("dialog.newFolder")
        case .file: tr("dialog.newFile")
        case .rename: tr("dialog.rename")
        case .path: tr("dialog.goTo")
        case .workspace: tr("dialog.workspace")
        case .connect: tr("toolbar.connect")
        case .multi: tr("dialog.multi")
        case .search: tr("dialog.search")
        case .compare: tr("dialog.compare")
        case .quick: tr("dialog.quick")
        case .archive: tr("dialog.archive")
        case .diff: tr("dialog.diff")
        case .gitStatus: tr("git.status")
        case .gitDiff: tr("git.diff")
        case .commit: tr("dialog.commit")
        case .tag: tr("dialog.tags")
        case .edit: tr("dialog.edit")
        case .permissions: tr("ssh.chmod")
        case .help: tr("dialog.help")
        }
    }
}

@MainActor @Observable final class Browser {
    let shell = TerminalSession()
    var sshTerminals = [Place:TerminalSession]()
    var sshSelection: Place?
    let tree = FolderTree()
    let left = Pane(home)
    let right = Pane(home.appendingPathComponent("Downloads"))
    var isLeft = true {
        didSet { UserDefaults.standard.set(isLeft, forKey:"layoutIsLeft") }
    }
    var dual = true {
        didSet { UserDefaults.standard.set(dual, forKey:"layoutDual") }
    }
    var stacked = false {
        didSet { UserDefaults.standard.set(stacked, forKey:"layoutStacked") }
    }
    var linked = false {
        didSet { UserDefaults.standard.set(linked, forKey:"layoutLinked") }
    }
    var inspector = false {
        didSet { UserDefaults.standard.set(inspector, forKey:"layoutInspector") }
    }
    var inspectorPage = 0
    var sidebar = true {
        didSet { UserDefaults.standard.set(sidebar, forKey:"layoutSidebar") }
    }
    var showTree = true {
        didSet { UserDefaults.standard.set(showTree,forKey:"layoutFolderTree") }
    }
    // The shortcut can reveal the tree even when the entire sidebar is hidden.
    var treeVisible: Bool {
        get { sidebar && showTree }
        set {
            if newValue { sidebar = true }
            showTree = newValue
        }
    }
    var error: String?
    private(set) var unmounting: MountedVolume?
    private var previewRemote: String?
    var preview: URL? { didSet { if preview == nil { previewRemote = nil } } }
    var dialog: Dialog?
    var input = ""
    var editing: Entry?
    var unsavedDraft = false
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored var undoTask: Task<Void,Never>?
    var trash = [Place]()
    var history = [String]()
    let transfers: TransferManager
    @ObservationIgnored private var transferRefresh: Task<Void,Never>?
    var tasks = 0
    @ObservationIgnored private var duplicateTask: Task<Void,Never>?
    var recentSSH: [String] = read("recentSSH") ?? [] {
        didSet { save(recentSSH,"recentSSH") }
    }
    func rememberSSH(_ address: SSHAddress) {
        let value = address.urlString
        recentSSH = [value] + Array(recentSSH.filter { $0 != value }.prefix(9))
    }
    var favorites: [Place] = read("favorites") ?? []
    var hiddenFavorites: [String] = read("hiddenFavorites") ?? []
    var spaces: [Workspace] = read("spaces") ?? []
    var active: Pane { isLeft ? left : right }
    var other: Pane { isLeft ? right : left }
    var selected: [Entry] { active.chosen }
    var openRemotes: [String] {
        Set((left.tabs + right.tabs).compactMap(\.place.remote) + sshTerminals.keys.compactMap(\.remote)).sorted()
    }
    // A held or queued transfer may still need to launch its own ssh child
    // after the last tab has gone away.
    var sessionRemotes: Set<String> {
        var result = Set(openRemotes)
        func retain(_ item: Transfer) {
            for place in [item.source,item.destination] {
                if let remote = place.remote, remote.hasPrefix(SSHAddress.directPrefix) { result.insert(remote) }
            }
        }
        if let item = transfers.running { retain(item) }
        for item in transfers.pending { retain(item) }
        return result
    }
    var busy: Bool { transfers.hasWork || tasks > 0 || unmounting != nil }
    enum QuitState { case busy, editing, transfers, ready }
    var quitState: QuitState {
        if tasks > 0 || unmounting != nil { return .busy }
        if unsavedDraft { return .editing }
        return transfers.hasWork ? .transfers : .ready
    }
    init(manager: TransferManager? = nil) {
        transfers = manager ?? TransferManager()
        // Layout is remembered automatically; observers do not fire during init, so restore the values directly.
        let d = UserDefaults.standard
        isLeft = d.object(forKey:"layoutIsLeft") as? Bool ?? true
        dual = d.object(forKey:"layoutDual") as? Bool ?? true
        stacked = d.object(forKey:"layoutStacked") as? Bool ?? false
        linked = d.object(forKey:"layoutLinked") as? Bool ?? false
        inspector = d.object(forKey:"layoutInspector") as? Bool ?? false
        sidebar = d.object(forKey:"layoutSidebar") as? Bool ?? true
        showTree = d.object(forKey:"layoutFolderTree") as? Bool ?? true
        if d.bool(forKey:"restoreSession"), let s: Session = Browser.read("session") {
            left.restoreSession(s.left)
            right.restoreSession(s.right)
        } else {
            func startup(_ key: String, fallback: String) -> Place {
                let path = d.string(forKey:key) ?? ""
                return Place(path.isEmpty ? fallback : path)
            }
            left.tabs = [Tab(place: startup("startupLeft",fallback:home.path))]
            right.tabs = [Tab(place: startup("startupRight",fallback:home.appendingPathComponent("Downloads").path))]
        }
        transfers.finished = { [weak self] entry in self?.report(entry) }
        transfers.moved = { [weak self] steps in
            let rename = steps.allSatisfy { $0.original.deletingLastPathComponent() == $0.current.deletingLastPathComponent() }
            self?.registerUndo(steps,name:rename ? tr("dialog.rename") : tr("undo.move"))
        }
        transfers.backedUp = { [weak self] backup in self?.log(tr("log.backup",["path":backup.route])) }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSession(); self?.stopTerminals(); self?.transfers.saveHistory(); SSHConnections.shared.closeAll() }
        }
    }
    func saveSession() {
        guard UserDefaults.standard.bool(forKey:"restoreSession") else { return }
        save(Session(left:left.session,right:right.session),"session")
    }
    static func read<T: Decodable>(_ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
    func save<T: Encodable>(_ value: T, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }
    func bookmark(_ p: Place) {
        if favorites.contains(p) { favorites.removeAll { $0 == p } } else { favorites.append(p) }
        save(favorites,"favorites")
    }
    func removeFavorite(_ p: Place) {
        favorites.removeAll { $0 == p }
        save(favorites,"favorites")
    }
    func toggleHidden(_ p: Place) {
        if let at = hiddenFavorites.firstIndex(of: p.id) { hiddenFavorites.remove(at: at) } else { hiddenFavorites.append(p.id) }
        save(hiddenFavorites,"hiddenFavorites")
    }
    func saveSpace(_ name: String) {
        spaces.removeAll { $0.name == name }
        spaces.append(Workspace(name: name, left: left.snapshot, right: right.snapshot))
        save(spaces,"spaces")
    }
    func log(_ msg: String) {
        history.insert(Date().formatted(.dateTime.hour().minute().second().locale(Localization.shared.locale)) + "  " + msg, at: 0)
        history = Array(history.prefix(250))
    }
    func refresh(_ pane: Pane? = nil) {
        if let pane { pane.refresh() } else { left.refresh(); right.refresh() }
        if treeVisible { tree.refresh() }
    }
    private func canLeave(_ name: String, matches: (Place) -> Bool) -> Bool {
        guard unmounting == nil else { return false }
        guard tasks == 0, !transfers.involves(matches) else {
            fail(tr("error.volumeBusy",["name":name]))
            return false
        }
        return true
    }
    func disconnect(remote: String) {
        // Stop the persistent browser channel. The transfer guard also covers waiting items.
        func matches(_ place: Place) -> Bool { place.remote == remote }
        guard openRemotes.contains(remote), canLeave(remote,matches:matches) else { return }
        let terminals = sshTerminals.keys.filter(matches)
        guard !terminals.contains(where:{ sshTerminals[$0]?.exited == false }) else {
            fail(tr("ssh.closeFirst",["name":remote]))
            return
        }
        for folder in terminals { closeSSH(folder) }
        tree.collapse(Place("/",on:remote))
        SSHConnections.shared.disconnect(remote)
        if previewRemote == remote { preview = nil }
        for pane in [left,right] { pane.returnHome(where:matches) }
        log("✓ " + tr("sidebar.disconnect",["name":remote]))
    }
    func unmount(_ volume: MountedVolume,
                 perform: (MountedVolume) async throws -> Void = { try await $0.unmount() }) async {
        let root = Place(volume.url.path)
        guard volume.canUnmount, canLeave(volume.name,matches:volume.contains) else { return }
        unmounting = volume
        defer { unmounting = nil }
        let action = volume.actionTitle
        log(action + "…")
        let affected = Set((left.tabs + right.tabs).map(\.place).filter(volume.contains))
        if let preview, volume.contains(Place(preview.path)) { self.preview = nil }
        for pane in [left,right] where affected.contains(pane.current) { pane.stopLoading() }
        do {
            try await perform(volume)
            for pane in [left,right] {
                pane.returnHome { affected.contains($0) || root.containsPath($0) }
            }
            log("✓ " + action)
        } catch {
            for pane in [left,right] where affected.contains(pane.current) { pane.refresh() }
            fail(action + " — " + error.localizedDescription)
        }
    }
    func fail(_ message: String) { error = message; log(message) }
    func show(_ type: Dialog, _ value: String = "") { editing = selected.first; input = value; dialog = type }
    // Inline rename used by a second click on an already-selected item. Returns
    // false when the name is unchanged or invalid, leaving the error visible.
    @discardableResult func renameInline(_ entry: Entry, to newName: String) -> Bool {
        guard newName != entry.name else { return false }
        do { try Place.validate(newName) } catch { fail(error.localizedDescription); return false }
        let dest = entry.place.parent.child(newName)
        if dest.url != nil, (try? Storage.exists(dest)) == true {
            fail(tr("error.nameTaken",["name":dest.title])); return false
        }
        enqueue([(entry.place,dest)],move:true)
        return true
    }
    func work<T>(_ name: String, refreshAfter: Bool = true, onFailure: ((String) -> Void)? = nil,
                 _ operation: @escaping @Sendable () async throws -> T, done: @escaping (T) -> Void = { _ in }) {
        tasks += 1
        log(name + "…")
        Task {
            defer { tasks -= 1 }
            do {
                let result = try await Task.detached(priority:.userInitiated) { try await operation() }.value
                log("✓ " + name)
                done(result)
            } catch {
                let message = error.localizedDescription
                if let onFailure { log(message); onFailure(message) }
                else { fail(message) }
            }
            if refreshAfter { refresh() }
        }
    }
    func enqueue(_ items: [(Place,Place)], move: Bool = false, verify: Bool? = nil, resolveCopies: Bool = false) {
        let jobs = items.map { Transfer($0.0,$0.1,moving:move,verify:verify ?? transfers.verifyCopies) }
        if let unmounting, jobs.contains(where:{ $0.involves(unmounting.contains) }) {
            fail(tr("error.unmounting",["name":unmounting.name]))
            return
        }
        transfers.enqueue(jobs,resolveCopies:resolveCopies)
    }

    func retry(_ item: Transfer) {
        if let saved = item.partial {
            guard !transfers.involves({ $0 == item.destination }), unmounting == nil else { return }
            var resumed = Transfer(item.source,item.destination)
            resumed.partial = saved
            transfers.enqueue([resumed])
            return
        }
        enqueue([(item.source,item.destination)],move:item.moving,verify:item.verify)
    }

    private func report(_ entry: TransferRecord) {
        let route = entry.item.source.id + " → " + entry.item.destination.id
        switch entry.outcome {
        case .completed: log("✓ " + route)
        case .skipped: log(tr("conflict.skipped") + " · " + route)
        case .cancelled: log(tr("transfer.cancelled") + " · " + route)
        case .failed:
            log(route + " — " + (entry.diagnostic ?? tr("transfer.failed")))
            inspectorPage = 1
            inspector = true
        }
        // Coalesce refreshes across a selection. Pausing the queue must still show
        // changes that have already landed, including changes to remote folders.
        transferRefresh?.cancel()
        transferRefresh = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(350)) } catch { return }
            self?.refresh()
        }
    }

    // A drag from an SSH tab identifies a visible entry in this window. Never
    // interpret an arbitrary dropped network URL as permission to connect.
    private let dragSession = UUID().uuidString.lowercased()

    func dragURL(_ entry: Entry) -> URL? {
        if let file = entry.place.url { return file }
        guard entry.place.isSSH else { return nil }
        var parts = URLComponents()
        parts.scheme = "cairn-drag"
        parts.host = dragSession
        parts.queryItems = [URLQueryItem(name:"entry",value:entry.id)]
        return parts.url
    }

    func dragProvider(_ entry: Entry) -> NSItemProvider? {
        guard let url = dragURL(entry) else { return nil }
        let provider = NSItemProvider()
        let value = url.absoluteString
        let visibility: NSItemProviderRepresentationVisibility = entry.place.isSSH ? .ownProcess : .all
        provider.registerDataRepresentation(forTypeIdentifier:NSPasteboard.PasteboardType.cairnEntry.rawValue,visibility:visibility) { completion in
            completion(Data(value.utf8),nil)
            return nil
        }
        provider.registerObject(url as NSURL,visibility:visibility)
        return provider
    }

    func dragSources(_ urls: [URL]) -> [Place] {
        // Index visible SSH entries once per drop. Both panes can show the same folder.
        lazy var visibleSSH: [String:Place] = {
            var places = [String:Place]()
            for pane in [left,right] {
                for entry in pane.visible where entry.place.isSSH { places[entry.id] = entry.place }
            }
            return places
        }()
        return urls.compactMap { url in
            if url.isFileURL { return Place(url.path) }
            guard url.scheme == "cairn-drag", url.host == dragSession,
                  let id = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{ $0.name == "entry" })?.value else { return nil }
            return visibleSSH[id]
        }
    }

    func acceptDrop(_ urls: [URL], into pane: Pane) -> Bool {
        let root = pane.current
        let items = dragSources(urls).map { ($0, root.child($0.title)) }
            .filter { $0.0 != $0.1 }
        guard !items.isEmpty else { return false }
        enqueue(items,resolveCopies:true)
        return true
    }

    func send(_ move: Bool) {
        let target = other.current
        enqueue(selected.map { ($0.place,target.child($0.name)) },move:move,resolveCopies:!move)
    }
    func openItem(_ e: Entry, in pane: Pane) {
        isLeft = pane === left
        if e.place.isSSH && !e.folder {
            previewFile(e)
            return
        }
        if e.ext == "zip" && !e.folder { editing = e; dialog = .archive; return }
        if e.folder {
            if linked && dual { other.go(other.current.child(e.name)) }
            pane.go(e.place)
        } else {
            work(tr("log.open",["name":e.name]), refreshAfter:false, { try Storage.localCopy(e.place) }) { url in
                if !NSWorkspace.shared.open(url) { self.fail(tr("error.noApp")) }
                if e.place.remote != nil { self.log(tr("log.temporary")) }
            }
        }
    }
    func previewItem(_ item: Entry? = nil) {
        guard let e = item ?? selected.first, !e.folder || e.place.remote == nil else { return }
        previewFile(e)
    }

    private func previewFile(_ e: Entry) {
        if e.place.isSSH && e.sshAttributes?.regular != true {
            fail(tr("ssh.special",["name":e.name]))
            return
        }
        work(tr("menu.quickLook"), refreshAfter:false, { try Storage.localCopy(e.place) }) {
            self.previewRemote = e.place.remote
            self.preview = $0
        }
    }
    func parent() {
        if linked && dual { other.go(other.current.parent) }
        active.go(active.current.parent)
    }
    func clipboard(paths: Bool = false) {
        let p = NSPasteboard.general
        p.clearContents()
        if paths { p.setString(selected.map { $0.place.isSSH ? $0.place.path : $0.id }.joined(separator:"\n"), forType:.string) }
        else { p.writeObjects(selected.compactMap { $0.place.url as NSURL? }) }
    }
    func paste() {
        let target = active.current
        let files = NSPasteboard.general.readObjects(forClasses:[NSURL.self], options:[.urlReadingFileURLsOnly:true]) as? [URL] ?? []
        enqueue(files.map { (Place($0.path),target.child($0.lastPathComponent)) },resolveCopies:true)
    }
    func duplicate() {
        let entries = selected
        guard !entries.isEmpty else { return }
        let suffix = tr("duplicate.copy")
        let previous = duplicateTask
        tasks += 1
        duplicateTask = Task {
            defer { tasks -= 1 }
            // Capture the selection immediately, but reserve names after earlier requests enqueue.
            await previous?.value
            let reserved = Set(transfers.pending.map(\.destination) + (transfers.running.map { [$0.destination] } ?? []))
            do {
                let pairs = try await Task.detached(priority:.userInitiated) {
                    var planned = Set<Place>()
                    var pairs = [(Place,Place)]()
                    for entry in entries {
                        let parent = entry.place.parent
                        let name = try Storage.duplicateName(entry.name, folder: entry.folder, suffix: suffix) { name in
                            let dest = parent.child(name)
                            if reserved.contains(dest) || planned.contains(dest) { return true }
                            return try Storage.exists(dest)
                        }
                        let dest = parent.child(name)
                        planned.insert(dest)
                        pairs.append((entry.place,dest))
                    }
                    return pairs
                }.value
                enqueue(pairs)
            } catch {
                fail(error.localizedDescription)
            }
        }
    }
    func remove() {
        let files = trash
        trash = []
        moveBatch(tr("log.trash")) { steps in
            for file in files {
                guard let url = file.url, file.path != "/", file.path != home.path else { throw Problem(tr("error.trash")) }
                steps.append(try UndoMove.trash(url))
            }
        }
    }
    func archive(extract: Bool, item: Entry? = nil) {
        let files = item.map { [$0] } ?? selected
        guard let root = active.current.url, let first = files.first else { return }
        work(extract ? tr("menu.extract") : tr("menu.compress")) {
            if extract {
                guard let url = first.place.url else { return }
                let dest = url.deletingPathExtension()
                guard !fm.fileExists(atPath:dest.path) else { throw Problem(tr("error.existsFolder")) }
                try fm.createDirectory(at: dest, withIntermediateDirectories:false)
                try Tool.run("/usr/bin/ditto", ["-x","-k",url.path,dest.path])
            } else {
                guard files.allSatisfy({ $0.place.parent.path == root.path }) else { throw Problem(tr("error.sameFolder")) }
                let name = files.count == 1 ? first.name + ".zip" : "Archive.zip"
                let temp = try Storage.temporary(name)
                try Tool.run("/usr/bin/zip", ["-qry",temp.path,"--"] + files.map(\.name), at: root)
                try fm.moveItem(at: temp, to: root.appendingPathComponent(name))
            }
        }
    }
    private(set) var gitOperation: String?
    func git(_ action: GitRepository.Action, at folder: URL, completion: ((String?) -> Void)? = nil) {
        guard gitOperation == nil else { return }
        gitOperation = action.title
        work("Git " + action.title, onFailure: { message in
            self.gitOperation = nil
            if let completion { completion(message) } else { self.error = message }
        }, {
            try GitRepository(at:folder).perform(action)
        }) {
            self.gitOperation = nil
            completion?(nil)
        }
    }
}

import SwiftUI

struct QuickOpen: View {
    @Environment(Browser.self) var app
    @State private var query = ""
    @FocusState private var focused: Bool
    var candidates: [Entry] {
        let places = app.favorites + app.left.snapshot.places + app.right.snapshot.places
        let folders = places.map { Entry(place:$0,folder:true) }
        return Self.matches(folders:folders, items:app.active.visible, query:query)
    }
    static func matches(folders: [Entry], items: [Entry], query: String) -> [Entry] {
        var seen = Set<String>(), result = [Entry]()
        for entry in [folders,items].joined() {
            guard query.isEmpty || entry.name.localizedStandardContains(query),
                  seen.insert(entry.id).inserted else { continue }
            result.append(entry)
            if result.count == 60 { break }
        }
        return result
    }
    func open(_ item: Entry) {
        app.dialog = nil
        let pane = app.active
        Task { @MainActor in
            try? await Task.sleep(for:.milliseconds(220))
            if item.folder { pane.go(item.place) } else { app.openItem(item,in:pane) }
        }
    }
    var body: some View {
        TextField(tr("hint.quick"),text:$query).focused($focused)
            .help(tr("help.quickOpen"))
            .onAppear { focused = true }.onSubmit { if let e = candidates.first { open(e) } }
        List(candidates) { e in
            Button { open(e) } label: {
                HStack { FileIcon(entry:e); Text(e.name); Spacer(); Text(e.place.parent.id).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).help(e.id)
        }.frame(height:280)
        HStack { Spacer(); Button(tr("action.close")) { app.dialog = nil }.keyboardShortcut(.cancelAction) }
    }
}

enum InspectionTools {
    static func diff(_ a: Entry?, _ b: Entry?) throws -> String {
        guard let a, let b, !a.folder, !b.folder, a.size <= 2_097_152, b.size <= 2_097_152 else {
            throw Problem(tr("error.compareSize"))
        }
        let x = try Storage.localCopy(a.place), y = try Storage.localCopy(b.place)
        let data = try Tool.run("/usr/bin/diff",["-u",x.path,y.path],allowed:[0,1])
        return data.isEmpty ? tr("inspection.identical") : String(decoding:data,as:UTF8.self)
    }
    static func zip(_ place: Place) throws -> [String] {
        let local = try Storage.localCopy(place)
        let data = try Tool.run("/usr/bin/unzip",["-Z1",local.path])
        return String(decoding:data,as:UTF8.self).components(separatedBy:"\n").filter { !$0.isEmpty }
    }
}

struct Inspection: View {
    @Environment(Browser.self) var app
    let archive: Bool
    @State private var busy = true
    @State private var lines = [String]()
    @State private var filter = ""
    @State private var message = ""
    var body: some View {
        if archive { TextField(tr("inspection.filter"),text:$filter).help(tr("inspection.filter")) }
        Group {
            if busy { ProgressView() }
            else if !message.isEmpty { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
            else {
                let shown = filter.isEmpty ? lines : lines.filter { $0.localizedStandardContains(filter) }
                List(Array(shown.enumerated()),id:\.offset) { _,line in
                    HStack {
                        if archive { Image(systemName:line.hasSuffix("/") ? "folder" : "doc").foregroundStyle(Color.accentColor) }
                        Text(line).font(.system(.callout,design:.monospaced)).textSelection(.enabled)
                            .foregroundStyle(archive ? Color.primary : (line.hasPrefix("+") ? .green : line.hasPrefix("-") ? .red : .primary))
                    }
                }
            }
        }.frame(maxWidth:.infinity,minHeight:360,maxHeight:360)
        HStack {
            if archive, let file = app.editing, file.place.url != nil {
                Button(tr("inspection.extract")) {
                    app.dialog = nil
                    app.archive(extract:true,item:file)
                }.disabled(busy || !message.isEmpty).help(tr("help.extract"))
            }
            Spacer()
            Button(tr("action.close")) { app.dialog = nil }.keyboardShortcut(.cancelAction)
        }.task {
            let item = app.editing, left = app.left.chosen.first, right = app.right.chosen.first
            let zip = archive
            do {
                lines = try await Task.detached {
                    if zip, let item { return try InspectionTools.zip(item.place) }
                    return try InspectionTools.diff(left,right).components(separatedBy:"\n")
                }.value
            } catch { message = error.localizedDescription }
            busy = false
        }
    }
}

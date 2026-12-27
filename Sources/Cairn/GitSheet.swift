import SwiftUI

struct GitSheet: View {
    @Environment(Browser.self) private var app
    let folder: Place
    var file: Place?
    var focusCommit = false

    @State private var repo: GitRepository?
    @State private var status: GitStatus?
    @State private var selection = Set<GitChange.ID>()
    @State private var filter = ""
    @State private var message = ""
    @State private var error: String?
    @State private var loading = true
    @State private var revision = 0
    @State private var requestedFile: String?
    @FocusState private var editing: Bool

    private var changes: [GitChange] { status?.changes ?? [] }
    private var visible: [GitChange] {
        filter.isEmpty ? changes : changes.filter { $0.label.localizedStandardContains(filter) }
    }
    private var staged: [GitChange] { changes.filter { $0.group == .staged } }
    private var conflicts: Bool { changes.contains { $0.group == .conflicts } }
    private var busy: Bool { loading || app.gitOperation != nil }

    var body: some View {
        VStack(spacing:0) {
            header.padding(.horizontal,18).padding(.vertical,13)
            Divider()
            if let error {
                Label(error,systemImage:"exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).textSelection(.enabled).lineLimit(4)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(12)
                Divider()
            }
            if let repo, status != nil {
                if changes.isEmpty {
                    ContentUnavailableView(tr("git.clean"),systemImage:"checkmark.circle")
                } else {
                    let rows = visible
                    let selected = rows.filter { selection.contains($0.id) }
                    HSplitView {
                        changeList(rows,selected).frame(minWidth:235,idealWidth:290,maxWidth:335)
                        Group {
                            if let change = selected.first {
                                GitPreview(repo:repo,change:change).id(change.id).id(revision)
                            } else if let requestedFile {
                                ContentUnavailableView(tr("git.unchanged",["file":requestedFile]),systemImage:"doc")
                            } else {
                                ContentUnavailableView(tr("git.select"),systemImage:"doc.text")
                            }
                        }.frame(minWidth:400,maxWidth:.infinity,maxHeight:.infinity)
                    }
                }
                Divider()
                footer.padding(16)
            } else {
                Spacer()
                if loading { ProgressView() }
                Spacer()
                HStack { Spacer(); close }.padding(16)
            }
        }
        .frame(minWidth:760,idealWidth:960,maxWidth:.infinity,minHeight:460,idealHeight:640,maxHeight:.infinity)
        .background(Color(nsColor:.windowBackgroundColor))
        .background(GitSheetWindow())
        .interactiveDismissDisabled(app.gitOperation != nil)
        .task(id:revision) { await reload() }
    }

    private var header: some View {
        HStack(spacing:12) {
            VStack(alignment:.leading,spacing:4) {
                Label(repo?.root.lastPathComponent ?? tr("git.status"),systemImage:"point.3.connected.trianglepath.dotted")
                    .font(.headline).help(repo?.root.path ?? folder.path)
                if let status {
                    HStack(spacing:6) {
                        let branch = status.branch == "(detached)" ? "HEAD · " + status.head.prefix(8) : status.branch
                        Text(verbatim:String(branch)).fontWeight(.medium)
                        if let upstream = status.upstream {
                            Text(verbatim:"→ " + upstream).foregroundStyle(.secondary)
                        }
                        if let ahead = status.ahead, let behind = status.behind {
                            Text(verbatim:"↑\(ahead) ↓\(behind)").monospacedDigit()
                                .help(tr("git.tracking",["ahead":String(ahead),"behind":String(behind)]))
                        }
                    }.font(.callout)
                }
            }.lineLimit(1).truncationMode(.middle)
            Spacer()
            if let operation = app.gitOperation { Text(operation).foregroundStyle(.secondary) }
            if busy { ProgressView().controlSize(.small) }
            HStack(spacing:8) {
                Button { run(.fetch) } label: { Label(tr("git.fetch"),systemImage:"arrow.down.circle") }
                Button { run(.pull) } label: { Label(tr("git.pullShort"),systemImage:"arrow.down") }
                    .help(tr("git.pull")).disabled(conflicts)
                Button { run(.push) } label: { Label(tr("git.push"),systemImage:"arrow.up") }
            }.labelStyle(.titleAndIcon).disabled(status == nil || busy)
            Button { error = nil; revision += 1 } label: {
                Label(tr("git.refresh"),systemImage:"arrow.clockwise").labelStyle(.iconOnly)
            }.disabled(busy).help(tr("git.refresh")).keyboardShortcut("r")
        }
    }

    private func changeList(_ rows: [GitChange], _ selected: [GitChange]) -> some View {
        let toStage = selected.filter(\.canStage)
        let toUnstage = selected.filter { $0.group == .staged }
        return VStack(spacing:0) {
            TextField(tr("pane.filter"),text:$filter).textFieldStyle(.roundedBorder).padding(10)
                .onChange(of:filter) {
                    requestedFile = nil
                    selection.formIntersection(Set(visible.map(\.id)))
                }
            Divider()
            List(selection:$selection) {
                ForEach(GitChange.Group.allCases,id:\.self) { group in
                    let items = rows.filter { $0.group == group }
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { change in
                                HStack(spacing:7) {
                                    Text(verbatim:change.code).font(.system(.caption,design:.monospaced).bold())
                                        .frame(width:22,height:18)
                                        .background(tint(change).opacity(0.20),in:RoundedRectangle(cornerRadius:4))
                                    Text(verbatim:change.label).lineLimit(1).truncationMode(.middle)
                                }.tag(change.id).help(change.label)
                            }
                        } header: {
                            Text(group.title + "  " + String(items.count))
                        }
                    }
                }
            }.listStyle(.inset)
            .overlay { if rows.isEmpty { Text(tr("git.noMatches")).foregroundStyle(.secondary) } }
            .onChange(of:selection) { if !selection.isEmpty { requestedFile = nil } }
            Divider()
            HStack {
                Button(tr("git.stageShort")) { run(.stage(toStage.flatMap(\.paths))) }
                    .disabled(toStage.isEmpty).help(tr("git.stage"))
                Button(tr("git.unstageShort")) { run(.unstage(toUnstage.flatMap(\.paths))) }
                    .disabled(toUnstage.isEmpty).help(tr("git.unstage"))
                Spacer()
                Menu {
                    Button(tr("git.stageAll")) { run(.stage(changes.filter(\.canStage).flatMap(\.paths))) }
                        .disabled(!changes.contains(where:\.canStage))
                    Button(tr("git.unstageAll")) { run(.unstage(staged.flatMap(\.paths))) }
                        .disabled(staged.isEmpty)
                } label: {
                    Label(tr("git.all"),systemImage:"ellipsis.circle").labelStyle(.iconOnly)
                }.menuStyle(.borderlessButton).fixedSize().help(tr("git.all"))
            }.padding(10).disabled(busy)
        }
    }

    private func tint(_ change: GitChange) -> Color {
        switch change.code {
        case "A","??": .green
        case "D": .red
        case "R": .purple
        default: change.group == .conflicts ? .red : .orange
        }
    }

    private var footer: some View {
        HStack(alignment:.bottom,spacing:14) {
            VStack(alignment:.leading,spacing:7) {
                HStack {
                    Text(tr("hint.commit")).fontWeight(.medium)
                    Text(tr("git.count",["count":String(staged.count)])).foregroundStyle(.secondary)
                    if conflicts { Text(tr("git.resolve")).foregroundStyle(.orange) }
                }.font(.callout)
                TextEditor(text:$message).font(.body).focused($editing)
                    .accessibilityLabel(tr("hint.commit")).frame(height:54).padding(5)
                    .background(Color(nsColor:.textBackgroundColor),in:RoundedRectangle(cornerRadius:6))
                    .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(.quaternary))
                    .disabled(app.gitOperation != nil)
            }
            VStack(spacing:10) {
                Button(tr("git.commitButton")) { run(.commit(message)) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return,modifiers:.command)
                    .disabled(busy || staged.isEmpty || conflicts || message.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    .help(tr("commit.hint"))
                close
            }
        }
    }

    private var close: some View {
        Button(tr("action.close")) { app.dialog = nil }.keyboardShortcut(.cancelAction)
            .disabled(app.gitOperation != nil)
    }

    private func run(_ action: GitRepository.Action) {
        guard let repo, !busy else { return }
        error = nil
        app.git(action,at:repo.root) { failure in
            error = failure
            if failure == nil, case .commit = action { message = "" }
            revision += 1
        }
    }

    private func reload() async {
        loading = true
        let target = file?.parent ?? folder
        let prior = repo, selectedFile = file
        do {
            let (repository,snapshot,path) = try await Tool.browse {
                guard let url = target.url else { throw Problem(tr("git.invalidStatus")) }
                let repository = try prior ?? GitRepository(at:url)
                let relative = selectedFile.map { item in
                    let parent = url.resolvingSymlinksInPath().pathComponents
                    let components = parent.dropFirst(repository.root.pathComponents.count)
                    return (Array(components) + [item.title]).joined(separator:"/")
                }
                return (repository,try repository.status(),relative)
            }
            guard !Task.isCancelled else { return }
            repo = repository
            status = snapshot
            let previous = selection
            selection.formIntersection(Set(visible.map(\.id)))
            if (revision == 0 || requestedFile != nil), let path, let file {
                let matches = visible.filter { $0.paths.contains(path) }
                if let match = matches.first(where:\.canStage) ?? matches.first { selection = [match.id] }
                else { requestedFile = file.title }
            } else if selection.isEmpty {
                let paths = Set(previous.map(\.path))
                if let item = visible.first(where:{ paths.contains($0.path) }) ?? visible.first {
                    selection = [item.id]
                }
            }
            if revision == 0 && focusCommit { editing = true }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            status = nil
        }
        loading = false
    }
}

// SwiftUI creates a fixed-size document-modal window even for a flexible frame.
private struct GitSheetWindow: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window, window.isSheet else { return }
                window.styleMask.insert(.resizable)
                window.contentMinSize = NSSize(width:760,height:460)
                window.setContentSize(NSSize(width:960,height:640))
            }
        }
    }
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

private struct GitPreview: View {
    let repo: GitRepository
    let change: GitChange
    @State private var diff: GitDiff?
    @State private var warning: String?

    var body: some View {
        VStack(spacing:0) {
            HStack {
                Text(verbatim:change.label).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    .help(change.label).textSelection(.enabled)
                Spacer()
                Text(change.group.title).foregroundStyle(.secondary)
            }.padding(.horizontal,14).frame(height:43)
            Divider()
            VStack(spacing:0) {
                if let warning {
                    Text(warning).foregroundStyle(.secondary).textSelection(.enabled).padding()
                } else if let diff {
                    if diff.truncated {
                        Label(tr("git.truncated"),systemImage:"exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange).padding(6)
                    }
                    GeometryReader { bounds in
                        ScrollView([.horizontal,.vertical]) {
                            LazyVStack(alignment:.leading,spacing:0) {
                                ForEach(diff.lines.indices,id:\.self) { i in
                                    row(diff.lines[i],width:bounds.size.width)
                                }
                            }.padding(.vertical,8).textSelection(.enabled)
                        }
                    }.background(Color(nsColor:.textBackgroundColor))
                } else { ProgressView() }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
        }.task {
            do {
                let patch = try await Tool.browse { try repo.diff(change) }
                guard !Task.isCancelled else { return }
                if patch.lines.isEmpty { warning = tr("git.noPreview") }
                else { diff = patch }
            } catch {
                if !Task.isCancelled { warning = error.localizedDescription }
            }
        }
    }

    private func row(_ line: GitDiff.Line, width: CGFloat) -> some View {
        let color: Color = switch line.kind {
        case .addition: .green
        case .deletion: .red
        case .hunk: .blue
        case .header: .secondary
        case .context: .primary
        }
        let highlight = line.kind == .addition || line.kind == .deletion || line.kind == .hunk
        return HStack(spacing:8) {
            Text(line.old.map(String.init) ?? "").frame(minWidth:42,alignment:.trailing)
            Text(line.new.map(String.init) ?? "").frame(minWidth:42,alignment:.trailing)
            Text(verbatim:line.text).foregroundStyle(color).fixedSize().padding(.horizontal,6)
        }.font(.system(size:12,design:.monospaced)).foregroundStyle(.secondary)
            .padding(.vertical,2).padding(.trailing,10)
            .frame(minWidth:width,maxWidth:.infinity,alignment:.leading)
            .background(highlight ? color.opacity(0.10) : .clear)
    }
}

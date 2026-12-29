import SwiftUI
import SwiftTerm

enum TerminalFollow: Hashable {
    case off, active, pinned(UUID)

    struct Source: Equatable {
        let mode: TerminalFollow
        let id: UUID
        let place: Place
    }

    @MainActor func source(in app: Browser) -> Source? {
        let tab: Tab
        switch self {
        case .off: return nil
        case .active: tab = app.active.tabs[app.active.index]
        case .pinned(let id):
            guard let match = (app.left.tabs + app.right.tabs).first(where:{ $0.id == id }) else { return nil }
            tab = match
        }
        return Source(mode:self,id:tab.id,place:tab.place)
    }
}

// SwiftTerm's local view handles OSC 52 by accessing the system clipboard.
// Forward PTY input and resizing, but reserve copy and paste for user actions.
@MainActor private final class ShellDelegate: TerminalViewDelegate {
    func send(source:TerminalView,data:ArraySlice<UInt8>) {
        (source as? LocalProcessTerminalView)?.send(source:source,data:data)
    }
    func sizeChanged(source:TerminalView,newCols:Int,newRows:Int) {
        (source as? LocalProcessTerminalView)?.sizeChanged(source:source,newCols:newCols,newRows:newRows)
    }
    func clipboardCopy(source:TerminalView,content:Data) {}
    func clipboardRead(source:TerminalView) -> Data? { nil }
    func setTerminalTitle(source:TerminalView,title:String) {}
    func hostCurrentDirectoryUpdate(source:TerminalView,directory:String?) {}
    func scrolled(source:TerminalView,position:Double) {}
    func rangeChanged(source:TerminalView,startY:Int,endY:Int) {}
}

@MainActor @Observable final class TerminalSession: LocalProcessTerminalViewDelegate {
    private let defaults: UserDefaults
    private let shellDelegate = ShellDelegate()
    var expanded = false
    var follow: TerminalFollow {
        didSet { defaults.set(follow == .active,forKey:"terminalFollowActive") }
    }
    private(set) var view: LocalProcessTerminalView?
    private(set) var exited = false
    private(set) var status = ShellIntegration.Status.starting
    private var integration: ShellIntegration?
    private var askpass: SSHAskPass?
    private var timeout: Task<Void,Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        follow = defaults.bool(forKey:"terminalFollowActive") ? .active : .off
    }

    func synchronize(in app: Browser) {
        let source = follow.source(in:app)
        if case .pinned = follow, source == nil { follow = .off }
        integration?.follow(source?.place.url?.path)
    }

    private func makeTerminal() -> LocalProcessTerminalView {
        view?.processDelegate = nil
        let terminal = LocalProcessTerminalView(frame:NSRect(x:0,y:0,width:860,height:210))
        terminal.processDelegate = self
        terminal.terminalDelegate = shellDelegate
        view = terminal
        exited = false
        status = .starting
        return terminal
    }

    // One PTY and one ssh child per explicitly opened remote folder. Never
    // attach the local zsh integration or send keystrokes on tab changes.
    func startSSH(at folder: Place) throws {
        guard view == nil || exited else { return }
        guard folder.isSSH, let endpoint = folder.remote else { throw Problem(tr("ssh.invalid")) }
        let address = try SSHAddress(endpoint)
        guard address.authority == endpoint else { throw Problem(tr("ssh.invalid")) }
        let args = try address.terminalArguments(in:folder.path)
        let channel = try SSHAskPass.prepare(address,password:SSHConnections.shared.password(for:endpoint))
        launchSSH(args,channel:channel)
    }

    func launchSSH(_ args: [String], channel: SSHAskPass?) {
        var env = SSHAskPass.environment(channel)
        env["TERM"] = "xterm-256color"
        env["TERM_PROGRAM"] = "Cairn"
        env["COLORTERM"] = "truecolor"
        let terminal = makeTerminal()
        askpass = channel
        terminal.startProcess(executable:"/usr/bin/ssh",args:args,
                              environment:env.map { "\($0.key)=\($0.value)" },currentDirectory:home.path)
        channel?.start(sshPID:terminal.process.shellPid)
    }

    func start(in app: Browser, environment: [String:String] = ProcessInfo.processInfo.environment) {
        guard view == nil || exited else { return }
        let terminal = makeTerminal()
        var env = environment
        env["TERM"] = "xterm-256color"
        env["TERM_PROGRAM"] = "Cairn"
        env["COLORTERM"] = "truecolor"
        env["SHELL"] = "/bin/zsh"
        env["OLDPWD"] = nil
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        do {
            let bridge = try ShellIntegration()
            integration = bridge
            bridge.configure(&env)
            bridge.changed = { [weak self] value in
                self?.timeout?.cancel()
                self?.status = value
            }
            timeout = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(10)) } catch { return }
                self?.status = .unavailable
            }
            synchronize(in:app)
        } catch { status = .unavailable }
        let location = follow.source(in:app)?.place ?? app.active.current
        let path = location.url?.path ?? home.path
        var isDirectory: ObjCBool = false
        let accessible = fm.fileExists(atPath:path,isDirectory:&isDirectory) && isDirectory.boolValue && fm.isExecutableFile(atPath:path)
        let directory = accessible ? path : home.path
        env["PWD"] = directory
        terminal.startProcess(executable:"/bin/zsh",args:["-il"],environment:env.map { "\($0.key)=\($0.value)" },
                              currentDirectory:directory)
    }

    func stop() {
        timeout?.cancel()
        askpass = nil
        integration = nil
        view?.processDelegate = nil
        if let process = view?.process, process.running {
            let pid = process.shellPid
            if pid > 0 { kill(pid,SIGHUP) }
            process.terminate()
        }
        view = nil
        expanded = false
        exited = false
    }

    func processFailedToStart(source:TerminalView,error:LocalProcessError) {
        processTerminated(source:source,exitCode:nil)
    }
    func processTerminated(source:TerminalView,exitCode:Int32?) {
        guard source === view else { return }
        exited = true
        askpass = nil
        timeout?.cancel()
        integration = nil
    }
    func sizeChanged(source:LocalProcessTerminalView,newCols:Int,newRows:Int) {}
    func setTerminalTitle(source:LocalProcessTerminalView,title:String) {}
    func hostCurrentDirectoryUpdate(source:TerminalView,directory:String?) {}

    func switchPane(in app: Browser) {
        // The global Control-P command otherwise consumes zsh history navigation.
        if let view, view.window?.firstResponder === view { view.send([0x10]) }
        else if app.dual { app.isLeft.toggle() }
    }
}

extension Browser {
    var displayedTerminal: TerminalSession { sshSelection.flatMap { sshTerminals[$0] } ?? shell }

    func openTerminal(_ folder: Place) {
        guard folder.isSSH else { terminal(folder); return }
        let session = sshTerminals[folder] ?? TerminalSession()
        do { try session.startSSH(at:folder) }
        catch { fail(error.localizedDescription); return }
        sshTerminals[folder] = session
        sshSelection = folder
        shell.expanded = true
        if let view = session.view { view.window?.makeFirstResponder(view) }
    }

    func closeSSH(_ folder: Place) {
        sshTerminals.removeValue(forKey:folder)?.stop()
        if sshSelection == folder {
            sshSelection = nil
            // Do not feed subsequent typing to another machine.
            shell.expanded = false
        }
    }

    func stopTerminals() {
        for session in sshTerminals.values { session.stop() }
        sshTerminals.removeAll()
        sshSelection = nil
        shell.stop()
    }
}

private struct ShellView: NSViewRepresentable {
    let terminal: LocalProcessTerminalView
    @Environment(\.colorScheme) var colors
    func makeNSView(context: Context) -> LocalProcessTerminalView {
        DispatchQueue.main.async { terminal.window?.makeFirstResponder(terminal) }
        return terminal
    }
    func updateNSView(_ view: LocalProcessTerminalView,context: Context) {
        let appearance = NSAppearance(named:colors == .dark ? .darkAqua : .aqua)
        if view.appearance != appearance {
            view.appearance = appearance
            view.effectiveAppearance.performAsCurrentDrawingAppearance { view.configureNativeColors() }
        }
    }
}

struct TerminalPanel: View {
    @Environment(Browser.self) private var app
    @AppStorage("terminalHeight") private var height = 240.0
    @State private var dragStart: CGFloat?
    @State private var closing: Place?
    let maximum: CGFloat
    private var session: TerminalSession { app.shell }
    private var panelHeight: CGFloat { min(maximum,max(126,height)) }

    var body: some View {
        @Bindable var shell = session
        VStack(spacing:0) {
            Divider()
            HStack(spacing:10) {
                Button { shell.expanded.toggle() } label: {
                    HStack(spacing:6) {
                        Image(systemName:shell.expanded ? "chevron.down" : "chevron.right").frame(width:12)
                        Label(tr("terminal.title"),systemImage:"terminal").fontWeight(.medium)
                    }
                }.buttonStyle(.plain).help(tr("terminal.toggle"))
                if !app.sshTerminals.isEmpty { sessions }
                if displayed.exited {
                    Text(tr("terminal.exited")).foregroundStyle(.secondary)
                    Button(tr("terminal.restart")) {
                        if let folder = app.sshSelection { app.openTerminal(folder) }
                        else { shell.expanded = true; shell.start(in:app) }
                    }
                } else if app.sshSelection == nil, let message {
                    Text(message).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let folder = app.sshSelection {
                    Label(folder.serverName,systemImage:"lock.fill")
                        .foregroundStyle(.tint).lineLimit(1).truncationMode(.middle).help(folder.id)
                    Button {
                        if displayed.exited { app.closeSSH(folder) }
                        else { closing = folder }
                    } label: { Image(systemName:"xmark.circle") }
                        .buttonStyle(.plain).help(tr("ssh.closeTerminal")).accessibilityLabel(tr("ssh.closeTerminal"))
                } else {
                    Picker(tr("terminal.follow"),selection:$shell.follow) {
                        Text(tr("terminal.off")).tag(TerminalFollow.off)
                        Text(tr("terminal.active")).tag(TerminalFollow.active)
                        pins(app.left,app.stacked ? tr("terminal.top") : tr("terminal.left"))
                        pins(app.right,app.stacked ? tr("terminal.bottom") : tr("terminal.right"))
                    }.fixedSize(horizontal:false,vertical:true).frame(maxWidth:310)
                }
            }
            .font(.system(size:12)).controlSize(.small).padding(.horizontal,10).frame(height:30)
            .background(.bar)
            if shell.expanded, let view = displayed.view {
                ShellView(terminal:view).id(ObjectIdentifier(view))
                    .padding(.horizontal,6).background(Color(nsColor:.textBackgroundColor))
            }
        }
        .frame(height:shell.expanded ? panelHeight : 31,alignment:.top)
        .overlay(alignment:.top) { if shell.expanded { handle } }
        .onChange(of:shell.expanded && app.sshSelection == nil,initial:true) { _,local in
            if local && shell.view == nil { shell.start(in:app) }
        }
        .confirmationDialog(tr("ssh.closeTerminal"),isPresented:Binding(
            get:{ closing != nil },set:{ if !$0 { closing = nil } }
        ),titleVisibility:.visible,presenting:closing) { folder in
            Button(tr("ssh.closeTerminal"),role:.destructive) { app.closeSSH(folder) }
            Button(tr("action.cancel"),role:.cancel) {}
        } message: { folder in Text(tr("ssh.closeWarning",["name":folder.id])) }
        .onChange(of:shell.follow.source(in:app)) { _,_ in shell.synchronize(in:app) }
    }

    private var displayed: TerminalSession { app.displayedTerminal }

    private var sessions: some View {
        @Bindable var app = app
        return Picker(tr("ssh.sessions"),selection:$app.sshSelection) {
            Text(tr("ssh.localShell")).tag(nil as Place?)
            ForEach(app.sshTerminals.keys.sorted { $0.id < $1.id }) { folder in
                Text(folder.serverName + " · " + folder.path).tag(Optional(folder))
            }
        }
        .labelsHidden().frame(maxWidth:285).help(app.sshSelection?.id ?? tr("ssh.localShell"))
    }

    private func pins(_ pane: Pane,_ title: String) -> some View {
        Section(title) {
            ForEach(Array(pane.tabs.enumerated()),id:\.element.id) { index,tab in
                Text("\(title) \(index+1) · \(tab.place.title)").help(tab.place.id).tag(TerminalFollow.pinned(tab.id))
            }
        }
    }

    private var message: String? {
        guard let place = session.follow.source(in:app)?.place else { return nil }
        if place.remote != nil { return tr("terminal.remote") }
        guard session.view != nil else { return nil }
        switch session.status {
        case .starting: return tr("terminal.starting")
        case .pending: return tr("terminal.pending")
        case .inaccessible: return tr("terminal.inaccessible",["path":place.path])
        case .unavailable: return tr("terminal.unavailable")
        case .ready: return nil
        }
    }

    private var handle: some View {
        Color.clear.frame(height:7).contentShape(Rectangle()).offset(y:-3)
            .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance:1,coordinateSpace:.global).onChanged { value in
                if dragStart == nil { dragStart = panelHeight }
                height = min(maximum,max(126,(dragStart ?? panelHeight) - value.translation.height))
            }.onEnded { _ in dragStart = nil })
    }
}

import SwiftUI

struct Connections: View {
    @Environment(Browser.self) private var app
    @State private var address = ""
    @State private var aliases = [String]()
    @State private var profiles = [String]()
    @State private var probing: Task<Void,Never>?
    @State private var error = ""
    @State private var tested = ""
    @State private var favorite = false
    @State private var details = false
    @State private var host = ""
    @State private var user = ""
    @State private var port = ""
    @State private var directory = ""
    @State private var authentication = SSHAddress.Authentication.key
    @State private var password = ""
    @State private var remember = false
    @State private var useSaved = false
    @State private var forgetting: String?
    @State private var saveWarning: String?
    @FocusState private var focused: Bool

    private var ssh: Bool {
        let lower = address.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("sftp://") || lower.hasPrefix("ssh://") || lower.hasPrefix(SSHAddress.directPrefix)
    }

    private var account: String? {
        guard authentication == .password else { return nil }
        return try? SSHAddress(address,authentication:.password).account
    }

    private var missingPassword: Bool {
        ssh && authentication == .password && !useSaved && password.isEmpty
    }

    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Label(tr("toolbar.connectHelp"),systemImage:"network").font(.title3.bold())
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    TextField(tr("hint.server"),text:$address).focused($focused)
                        .accessibilityLabel(tr("ssh.address"))
                        .onChange(of:address) {
                            error = ""; tested = ""
                            if focused { details = false }
                            if address.hasPrefix(SSHAddress.directPrefix) { choose(address) }
                            else if !ssh && !details { authentication = .key }
                        }
                    Menu {
                        if !app.recentSSH.isEmpty {
                            Section(tr("ssh.recent")) {
                                ForEach(app.recentSSH,id:\.self) { value in
                                    Button(label(value)) { choose(value) }
                                }
                                Button(tr("ssh.clear")) { app.recentSSH = [] }
                            }
                        }
                        if !aliases.isEmpty {
                            Section(tr("ssh.aliases")) {
                                ForEach(aliases,id:\.self) { alias in Button(alias) { choose("sftp://" + alias) } }
                            }
                        }
                        if !profiles.isEmpty {
                            Section(tr("connect.profiles")) {
                                ForEach(profiles,id:\.self) { name in Button(name) { choose(name + ":/") } }
                            }
                        }
                    } label: { Image(systemName:"clock.arrow.circlepath") }
                        .fixedSize().accessibilityLabel(tr("connect.choose")).help(tr("connect.choose"))
                        .disabled(aliases.isEmpty && profiles.isEmpty && app.recentSSH.isEmpty)
                }
                DisclosureGroup(tr("ssh.details"),isExpanded:$details) {
                    Grid(alignment:.leading,horizontalSpacing:12,verticalSpacing:9) {
                        GridRow {
                            Text(authentication == .key ? tr("ssh.host") : tr("ssh.directHost"))
                            TextField("server.example.org",text:$host)
                            Text(tr("ssh.port"))
                            TextField("22",text:$port).frame(width:68)
                        }
                        GridRow {
                            Text(tr("ssh.user"))
                            TextField(authentication == .key ? tr("ssh.default") : tr("ssh.user"),text:$user).gridCellColumns(3)
                        }
                        GridRow {
                            Text(tr("ssh.directory"))
                            TextField(tr("ssh.home"),text:$directory).gridCellColumns(3)
                        }
                    }.padding(.top,8)
                }
                .onChange(of:details) { _,open in if open { focused = false; fillFields() } }
                .onChange(of:[host,user,port,directory]) { _,_ in if details { rebuild() } }
                if ssh || details {
                    Picker(tr("ssh.authentication"),selection:$authentication) {
                        Text(tr("ssh.key")).tag(SSHAddress.Authentication.key)
                        Text(tr("ssh.password")).tag(SSHAddress.Authentication.password)
                    }.pickerStyle(.segmented)
                    .onChange(of:authentication) { clearCredentials() }
                    if authentication == .password { passwordControls }
                    else { Text(tr("ssh.auth")).fixedSize(horizontal:false,vertical:true).foregroundStyle(.secondary) }
                    Toggle(tr("ssh.favorite"),isOn:$favorite)
                } else {
                    Text(tr("connect.mount")).fixedSize(horizontal:false,vertical:true).foregroundStyle(.secondary)
                    if profiles.isEmpty {
                        Text(tr("connect.setup")).foregroundStyle(.secondary)
                        Text("brew install rclone\nrclone config").font(.body.monospaced()).textSelection(.enabled)
                    }
                }
            }.disabled(probing != nil)
            if !error.isEmpty { Text(error).foregroundStyle(.orange).textSelection(.enabled).lineLimit(5).help(error) }
            if !tested.isEmpty {
                Label(tested,systemImage:"checkmark.circle.fill").foregroundStyle(.green).lineLimit(2).help(tested)
            }
            Divider()
            HStack {
                if ssh || details {
                    Button(tr("ssh.test")) { submit(test:true) }.disabled(!ssh || probing != nil || missingPassword)
                }
                if probing != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button(tr("action.cancel")) { probing?.cancel(); app.dialog = nil }.keyboardShortcut(.cancelAction)
                Button(tr("toolbar.connect")) { submit(test:false) }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(address.isEmpty || probing != nil || missingPassword)
            }
        }
        .padding(22).frame(width:535).textFieldStyle(.roundedBorder)
        .onAppear {
            let current = app.active.current
            if let remote = current.remote, remote.hasPrefix(SSHAddress.directPrefix),
               SSHConnections.shared.password(for:remote) == nil {
                var parts = URLComponents()
                parts.path = current.path
                choose(remote + parts.percentEncodedPath)
            }
            focused = true
        }
        .onChange(of:account) { clearCredentials() }
        .onDisappear { probing?.cancel(); password = "" }
        .alert(tr("ssh.notSaved"),isPresented:Binding(get:{ saveWarning != nil },set:{ if !$0 { saveWarning = nil } })) {
            Button(tr("action.ok")) { app.dialog = nil }
        } message: { Text(saveWarning ?? "") }
        .confirmationDialog(tr("ssh.forget"),isPresented:Binding(get:{ forgetting != nil },set:{ if !$0 { forgetting = nil } }),
                            titleVisibility:.visible,presenting:forgetting) { account in
            Button(tr("ssh.forget"),role:.destructive) { forget(account) }
            Button(tr("action.cancel"),role:.cancel) {}
        } message: { account in Text(tr("ssh.forgetMessage",["name":account])) }
        .task {
            aliases = await Task.detached {
                let url = home.appendingPathComponent(".ssh/config")
                return SSHAddress.aliases((try? String(contentsOf:url,encoding:.utf8)) ?? "")
            }.value
        }
        .task { profiles = await Task.detached { (try? Tool.remotes()) ?? [] }.value }
    }

    @ViewBuilder private var passwordControls: some View {
        Text(tr("ssh.passwordHelp")).fixedSize(horizontal:false,vertical:true).foregroundStyle(.secondary)
        if !useSaved {
            SecureField(tr("ssh.password"),text:$password)
                .onChange(of:password) { error = ""; tested = "" }
            Toggle(tr("ssh.remember"),isOn:$remember)
        }
        HStack {
            Toggle(tr("ssh.useSaved"),isOn:Binding(get:{ useSaved },set:{ value in
                clearCredentials()
                useSaved = value
            }))
            Spacer()
            Button(tr("ssh.forget")) { forgetting = account }.controlSize(.small)
        }.disabled(account == nil)
    }

    private func clearCredentials() {
        password = ""; remember = false; useSaved = false
        error = ""; tested = ""
    }

    private func forget(_ account: String) {
        clearCredentials()
        probing = Task {
            defer { probing = nil }
            do {
                try await Tool.browse { try SSHKeychain().forget(account) }
                guard !Task.isCancelled else { return }
                tested = tr("ssh.forgotten")
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func label(_ value: String) -> String {
        guard value.hasPrefix(SSHAddress.directPrefix) else { return value }
        return "sftp://" + value.dropFirst(SSHAddress.directPrefix.count) + " · " + tr("ssh.password")
    }

    private func choose(_ value: String) {
        details = false
        let direct = value.hasPrefix(SSHAddress.directPrefix)
        authentication = direct ? .password : .key
        address = direct ? "sftp://" + value.dropFirst(SSHAddress.directPrefix.count) : value
        focused = true
    }

    private func fillFields() {
        let parsed = try? SSHAddress(address)
        host = parsed?.host ?? ""
        port = parsed?.port.map { String($0) } ?? ""
        user = parsed?.user ?? ""
        directory = parsed?.path ?? ""
    }

    private func rebuild() {
        var path = directory
        if !path.isEmpty && !path.hasPrefix("/") { path = "/" + path }
        let name = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let prefix = user.isEmpty ? "" : user + "@"
        let suffix = port.isEmpty ? "" : ":" + port
        var parts = URLComponents()
        parts.path = path
        address = "sftp://" + prefix + name + suffix + parts.percentEncodedPath
    }

    private func submit(test: Bool) {
        let value = address.trimmingCharacters(in:.whitespacesAndNewlines)
        let pane = app.active
        error = ""
        tested = ""
        if ssh {
            do {
                let target = try SSHAddress(value,authentication:authentication)
                let login: SSHLogin?
                if target.authentication == .password {
                    login = useSaved ? .saved : .entered(try SSHPassword(Data(password.utf8)),remember:remember)
                } else { login = nil }
                probing = Task {
                    defer { probing = nil }
                    do {
                        let place: Place
                        var warning: String?
                        if let login {
                            let result = try await Tool.browse {
                                try SSHConnections.authenticate(target,login:login,test:test)
                            }
                            try Task.checkCancellation()
                            place = result.place
                            if !test { SSHConnections.shared.install(result) }
                            warning = result.warning
                        } else {
                            place = try await Tool.browse {
                                let pool = test ? SSHConnections() : SSHConnections.shared
                                return try pool.resolve(target)
                            }
                        }
                        guard !Task.isCancelled else { return }
                        if test { tested = tr("ssh.ready",["path":label(place.id)]); return }
                        app.rememberSSH(target)
                        if favorite && !app.favorites.contains(place) { app.bookmark(place) }
                        pane.go(place)
                        if login != nil, app.other.current.remote == target.authority { app.other.refresh() }
                        if let warning {
                            password = ""
                            saveWarning = warning
                        } else { app.dialog = nil }
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.error = error.localizedDescription
                    }
                }
            } catch { self.error = error.localizedDescription }
            return
        }
        if let url = URL(string:value), ["smb","afp","https","http"].contains(url.scheme?.lowercased() ?? ""),
           url.host != nil, url.password == nil {
            app.work(tr("log.mount"),refreshAfter:false,{
                let script = "on run argv\nset v to mount volume (item 1 of argv)\nreturn POSIX path of v\nend run"
                return String(decoding:try Tool.run("/usr/bin/osascript",["-e",script,value]),as:UTF8.self).trimmingCharacters(in:.newlines)
            }) { path in if path.hasPrefix("/") { pane.go(Place(path)) } }
        } else if let colon = value.firstIndex(of:":"), profiles.contains(String(value[..<colon])) {
            pane.go(Place(String(value[value.index(after:colon)...]),on:String(value[..<colon])))
        } else { error = tr("error.address"); return }
        app.dialog = nil
    }
}

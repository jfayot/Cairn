import AppKit
import Testing
@testable import Cairn

@Test @MainActor func terminalSelection() throws {
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:name))
    defer { defaults.removePersistentDomain(forName:name) }
    let session = TerminalSession(defaults:defaults)
    let app = Browser()
    let active = app.active, other = app.other
    let pinned = Tab(place:Place("/same"))
    active.tabs = [Tab(place:Place("/active"))]
    active.index = 0
    other.tabs = [Tab(place:Place("/same")),pinned,Tab(place:Place("/another"))]
    other.index = 2
    #expect(!session.expanded)
    #expect(session.follow == .off)
    session.follow = .active
    #expect(session.follow.source(in:app)?.place == active.current)
    #expect(TerminalSession(defaults:defaults).follow == .active)
    session.follow = .pinned(pinned.id)
    #expect(TerminalSession(defaults:defaults).follow == .off)
    other.close(0)
    other.tabs[0].place = Place("/new")
    #expect(session.follow.source(in:app)?.place == Place("/new"))
    other.tabs[0].place = Place("/new",on:"remote")
    #expect(session.follow.source(in:app)?.place.url == nil)
    other.close(0)
    session.synchronize(in:app)
    #expect(session.follow == .off)
    session.follow = .pinned(active.tabs[0].id)
    active.restore(active.snapshot)
    session.synchronize(in:app)
    #expect(session.follow == .off)
    active.stopLoading()
}

@MainActor func waitForShell(line: Int = #line,_ condition: () -> Bool) async throws {
    for _ in 0..<250 {
        if condition() { return }
        try await Task.sleep(for:.milliseconds(20))
    }
    try #require(condition(), "Timed out on line \(line)")
}

@Test @MainActor func terminalDirectorySync() async throws {
    _ = NSApplication.shared
    let sandbox = try Sandbox()
    defer { sandbox.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let session = TerminalSession(defaults:defaults)
    defer { session.stop() }
    let app = Browser()
    let pane = app.active
    pane.tabs = [Tab(place:sandbox.a)]
    pane.index = 0
    let special = sandbox.a.child("Été ' \" $(touch UNEXPECTED) ; $HOME\ntrailing\n")
    try Storage.mkdir(special)
    let env = ["HOME":sandbox.dir.path,"PATH":"/usr/bin:/bin","ZDOTDIR":sandbox.dir.path]
    try Data("export CAIRN_TEST_VAR=loaded\n".utf8).write(to:sandbox.dir.appendingPathComponent(".zshrc"))
    session.start(in:app,environment:env)
    let terminal = try #require(session.view)
    try await waitForShell { session.status == .ready }
    let log = sandbox.dir.appendingPathComponent("log")
    func output() -> String { (try? String(contentsOf:log,encoding:.utf8)) ?? "" }
    func follow(_ place: Place) {
        pane.tabs[0].place = place
        session.synchronize(in:app)
    }
    terminal.send(txt:"print -r -- \"$CAIRN_TEST_VAR:$PWD\" > ~/log\r")
    try await waitForShell { output() == "loaded:\(sandbox.a.path)\n" }
    session.follow = .active
    follow(special)
    try await waitForShell { session.status == .ready }
    terminal.send(txt:"print -r -- \"$PWD\" > ~/log\r")
    try await waitForShell { output() == special.path + "\n" }
    #expect(!fm.fileExists(atPath:sandbox.a.child("UNEXPECTED").path))

    // No directory change until the unfinished command has executed.
    terminal.send(txt:"print -r -- \"$PWD\" > ~/typed")
    try await waitForShell {
        String(decoding:terminal.getBufferAsData(),as:UTF8.self).contains("~/typed")
    }
    follow(sandbox.b)
    try await Task.sleep(for:.milliseconds(100))
    #expect(session.status == .pending)
    terminal.send(txt:"\r")
    try await waitForShell { session.status == .ready }
    #expect(try String(contentsOf:sandbox.dir.appendingPathComponent("typed"),encoding:.utf8) == special.path + "\n")
    terminal.send(txt:"print -r -- \"$PWD\" > ~/log\r")
    try await waitForShell { output() == sandbox.b.path + "\n" }

    // A program reading stdin must receive only the user's input.
    terminal.send(txt:"echo busy > ~/log; read -r answer; print -r -- \"$answer:$PWD\" > ~/log\r")
    try await waitForShell { output() == "busy\n" }
    follow(special)
    follow(sandbox.a)
    terminal.send(txt:"ok\r")
    try await waitForShell { session.status == .ready }
    #expect(output() == "ok:\(sandbox.b.path)\n")
    terminal.send(txt:"pwd > ~/log\r")
    try await waitForShell { output() == sandbox.a.path + "\n" }

    follow(sandbox.a.child("missing"))
    try await waitForShell { session.status == .inaccessible }
    terminal.send(txt:"cd ~/B; echo busy > ~/log; read -r answer\r")
    try await waitForShell { output() == "busy\n" }
    follow(special)
    follow(Place("/remote",on:"rclone"))
    terminal.send(txt:"ok\rpwd > ~/log\r")
    try await waitForShell { output() == sandbox.b.path + "\n" }
    #expect(pane.current.remote == "rclone")
    follow(sandbox.a)
    try await waitForShell { session.status == .ready }
    terminal.send(txt:"cd ~/B; pwd > ~/manual\r")
    let manual = sandbox.dir.appendingPathComponent("manual")
    try await waitForShell { (try? String(contentsOf:manual,encoding:.utf8)) == sandbox.b.path + "\n" }
    #expect(pane.current == sandbox.a)
    terminal.send(txt:"echo waiting > ~/log; read -r answer\r")
    try await waitForShell { output() == "waiting\n" }
    follow(special)
    session.follow = .off
    session.synchronize(in:app)
    terminal.send(txt:"ok\rpwd > ~/log\r")
    try await waitForShell { output() == sandbox.b.path + "\n" }
    terminal.send(txt:"exit\r")
    try await waitForShell { session.exited }
    session.start(in:app,environment:env)
    try await waitForShell { session.status == .ready }
    #expect(session.view !== terminal)
    #expect(!session.exited)
    let pid = try #require(session.view?.process.shellPid)
    session.stop()
    try await waitForShell { kill(pid,0) == -1 && errno == ESRCH }
}

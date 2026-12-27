import SwiftUI
import Foundation
import Testing
@testable import Cairn

private func repository(_ place: Place) throws -> GitRepository {
    let url = try #require(place.url)
    try Tool.run("/usr/bin/git",["init","-q","-b","main"],at:url)
    for (key,value) in [("user.name","Cairn"),("user.email","cairn@example.invalid"),
                        ("core.hooksPath","/dev/null"),("commit.gpgSign","false"),("core.autocrlf","false")] {
        try Tool.run("/usr/bin/git",["config",key,value],at:url)
    }
    return try GitRepository(at:url)
}

@Test func gitChanges() throws {
    let s = try Sandbox(); defer { s.clean() }
    #expect(throws:Problem.self) { try GitRepository(at:s.a.url!) }
    let repo = try repository(s.a)
    let nested = s.a.child("sub")
    try Storage.mkdir(nested)
    let path = "sub/ -[a]*\nété"
    let file = s.a.child(path)
    try s.write(file,"one\ntwo\n")
    try s.write(s.a.child("outside"),"outside\n")
    let fromSubfolder = try GitRepository(at:nested.url!)
    let initial = try fromSubfolder.status()
    #expect(initial.branch == "main")
    #expect(initial.head == "(initial)")
    #expect(initial.changes.count == 2)
    let untracked = try #require(initial.changes.first { $0.path == path })
    #expect(try repo.diff(untracked).lines.last?.text == "+two")
    try repo.perform(.stage([path,"outside"]))
    let addition = try #require(repo.status().changes.first { $0.path == path })
    #expect(try repo.diff(addition).lines.last?.new == 2)
    try repo.perform(.unstage([path]))
    #expect(try repo.status().changes.contains(untracked))
    try repo.perform(.stage([path]))
    try repo.perform(.commit("Initial\n\nDetails"))
    #expect(try repo.status().changes.isEmpty)
    try Data("one\nthree\n".utf8).write(to:file.url!)
    try repo.perform(.stage([path]))
    try Data("one\nfour\n".utf8).write(to:file.url!)
    try fm.removeItem(at:s.a.child("outside").url!)
    let mixed = try fromSubfolder.status().changes
    #expect(mixed.count == 3)
    let staged = try #require(mixed.first { $0.group == .staged })
    let unstaged = try #require(mixed.first { $0.group == .unstaged && $0.path == path })
    let deletion = try #require(mixed.first { $0.code == "D" })
    let index = try repo.diff(staged).lines
    #expect(index.last?.text == "+three")
    #expect(index.last?.new == 2)
    #expect(index.first { $0.kind == .deletion }?.old == 2)
    let worktree = try repo.diff(unstaged).lines
    #expect(worktree.last?.text == "+four")
    #expect(worktree.first { $0.kind == .deletion }?.text == "-three")
    #expect(try repo.diff(deletion).lines.last?.text == "-outside")
    try repo.perform(.stage([deletion.path]))
    try repo.perform(.unstage([path,"outside"]))
    #expect(try repo.status().changes.allSatisfy { $0.group == .unstaged })
    #expect(try String(contentsOf:file.url!,encoding:.utf8) == "one\nfour\n")
}

@Test func gitRenamesAndConflicts() throws {
    let s = try Sandbox(); defer { s.clean() }
    let repo = try repository(s.a)
    func git(_ args: [String]) throws { try Tool.run("/usr/bin/git",args,at:repo.root) }
    try s.write(s.a.child("before"),"hello\n")
    try repo.perform(.stage(["before"]))
    try repo.perform(.commit("Initial"))
    try git(["mv","before","after"])
    let rename = try #require(repo.status().changes.first)
    #expect(rename.paths == ["before","after"])
    #expect(try repo.diff(rename).lines.contains { $0.text.hasPrefix("rename to") })
    try repo.perform(.unstage(rename.paths))
    #expect(try repo.status().changes.allSatisfy { $0.group != .staged })
    try fm.moveItem(at:s.a.child("after").url!,to:s.a.child("before").url!)
    try git(["switch","--detach"])
    #expect(try repo.status().branch == "(detached)")
    try git(["switch","-c","other"])
    for branch in ["other","main"] {
        try git(["switch",branch])
        try Data("\(branch)\n".utf8).write(to:s.a.child("before").url!)
        try repo.perform(.stage(["before"]))
        try repo.perform(.commit(branch))
    }
    #expect(throws:Problem.self) { try git(["merge","other"]) }
    let conflict = try #require(repo.status().changes.first)
    #expect(conflict.group == .conflicts)
    #expect(conflict.code == "UU")
    #expect(try !repo.diff(conflict).lines.isEmpty)
}

@Test func gitPreviewLimits() throws {
    let s = try Sandbox(); defer { s.clean() }
    let repo = try repository(s.a)
    try Data([0,1,2]).write(to:s.a.child("binary").url!)
    try s.write(s.a.child("empty"),"")
    try s.write(s.a.child("big"),String(repeating:"0123456789\n",count:210_000))
    for change in try repo.status().changes {
        let diff = try repo.diff(change)
        #expect(diff.truncated == (change.path == "big"))
        if change.path != "big" { #expect(diff.lines.allSatisfy { $0.kind == .header }) }
    }
    let lines = GitDiff(Data("@@ -12 +17 @@\n---x\n+++y\n@@ -21,1 +24,1 @@\n z\n".utf8)).lines
    #expect(lines[1].old == 12)
    #expect(lines[2].new == 17)
    #expect(lines.last?.old == 21 && lines.last?.new == 24)
}

@Test func gitSynchronization() throws {
    let s = try Sandbox(); defer { s.clean() }
    let remote = s.dir.appendingPathComponent("remote.git")
    try Tool.run("/usr/bin/git",["init","--bare","-q","-b","main",remote.path])
    let first = try repository(s.a), second = try repository(s.b)
    for repo in [first,second] {
        try Tool.run("/usr/bin/git",["remote","add","origin",remote.path],at:repo.root)
        try Tool.run("/usr/bin/git",["config","branch.main.remote","origin"],at:repo.root)
        try Tool.run("/usr/bin/git",["config","branch.main.merge","refs/heads/main"],at:repo.root)
    }
    func commit(_ repo: GitRepository, _ name: String) throws {
        try Data(name.utf8).write(to:repo.root.appendingPathComponent(name))
        try repo.perform(.stage([name]))
        try repo.perform(.commit(name))
    }
    try commit(first,"initial")
    try first.perform(.push)
    try second.perform(.pull)
    try commit(first,"next")
    #expect(try first.status().ahead == 1)
    try first.perform(.push)
    try second.perform(.fetch)
    let status = try second.status()
    #expect(status.upstream == "origin/main")
    #expect(status.behind == 1)
    try second.perform(.pull)
    #expect(try second.status().head == first.status().head)
    try commit(first,"local")
    try commit(second,"remote")
    try second.perform(.push)
    let before = try first.status().head
    #expect(throws:Problem.self) { try first.perform(.pull) }
    #expect(try first.status().head == before)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_GIT_SNAPSHOT"] != nil))
@MainActor func gitSheetSnapshot() async throws {
    let output = try #require(ProcessInfo.processInfo.environment["CAIRN_GIT_SNAPSHOT"])
    _ = NSApplication.shared
    let s = try Sandbox(); defer { s.clean() }
    let project = s.a.child("Trail Notes")
    try Storage.mkdir(project)
    let repo = try repository(project)
    let file = project.child("Route.swift")
    try s.write(file,"struct Route {\n    let name: String\n    var length: Int\n}\n")
    try s.write(project.child("README.md"),"# Trail Notes\n")
    try repo.perform(.stage(["."]))
    try repo.perform(.commit("Initial"))
    try Data("# Trail Notes\n\nWalking routes\n".utf8).write(to:project.child("README.md").url!)
    try repo.perform(.stage(["README.md"]))
    try Data("struct Route {\n    let name: String\n    var distance: Double\n    var elevation: Double\n}\n".utf8).write(to:file.url!)
    try s.write(project.child("Notes.txt"))
    let model = Browser()
    model.active.tabs = [Tab(place:project)]
    model.active.index = 0
    model.active.rows = [Entry(place:file,folder:false)]
    model.active.selection = [file.id]
    let localization = Localization.shared
    let previous = localization.language
    defer { localization.language = previous }
    localization.language = "en"
    let host = NSHostingView(rootView:MainView().environment(model))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1160,height:760),
                          styleMask:[.titled,.resizable],backing:.buffered,defer:false)
    window.contentView = host
    window.alphaValue = 0
    window.orderFront(nil)
    defer { model.dialog = nil; window.orderOut(nil) }
    host.layoutSubtreeIfNeeded()
    model.show(.gitDiff)
    try await Task.sleep(for:.milliseconds(800))
    let sheet = try #require(window.attachedSheet)
    #expect(sheet.styleMask.contains(.resizable))
    #expect(sheet.frame.width >= 950)
    let view = try #require(sheet.contentView)
    func snapshot(_ path: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in:view.bounds))
        view.cacheDisplay(in:view.bounds,to:bitmap)
        let bytes = try #require(bitmap.representation(using:.png,properties:[:]))
        try bytes.write(to:URL(fileURLWithPath:path))
    }
    let list = try #require(tables(in:view).first)
    #expect(list.allowsMultipleSelection)
    #expect(list.selectedRow > 0 && list.selectedRow < list.numberOfRows - 1)
    try snapshot(output)
    localization.language = "fr"
    sheet.setContentSize(NSSize(width:780,height:490))
    try await Task.sleep(for:.milliseconds(300))
    #expect(view.bounds.width < 820)
    try snapshot(output + ".fr.png")
}

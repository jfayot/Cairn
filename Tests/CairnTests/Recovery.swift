import Foundation
import Testing
@testable import Cairn

@MainActor private func waitForOperation(_ done: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by:.seconds(6))
    while !done(), ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(10)) }
    try #require(done())
}

private func readFile(_ file: Place) throws -> String {
    try String(contentsOf:#require(file.url),encoding:.utf8)
}

@Test @MainActor func keepBothAndSkipAreScopedToOneRequest() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    let app = Browser(manager:manager)
    app.left.tabs = [Tab(place:s.a)]
    app.right.tabs = [Tab(place:s.b)]
    let suffix = tr("duplicate.copy")
    let names = ["text.txt","text \(suffix).txt","other"]
    for name in names { try s.write(s.a.child(name), "new") }
    for name in ["text.txt","other"] { try s.write(s.b.child(name), "original") }
    let urls = try names.map { try #require(s.a.child($0).url) }
    #expect(app.acceptDrop(urls,into:app.right))
    #expect(app.acceptDrop([urls[0]],into:app.right))
    try await waitForOperation { manager.conflict != nil }
    let first = try #require(manager.conflict)
    #expect(first.multiple && first.replacement != nil)
    #expect(app.quitState == .transfers)
    manager.resolve(first.id,.keepBoth,all:true)
    try await waitForOperation { manager.conflict != nil }
    let second = try #require(manager.conflict)
    #expect(!second.multiple && second.id != first.id)
    manager.resolve(first.id,.replace,all:true)
    #expect(manager.conflict?.id == second.id)
    manager.resolve(second.id,.skip,all:false)
    try await waitForOperation { !manager.hasWork }
    #expect(manager.history.map(\.outcome) == [.skipped,.completed,.completed,.completed])
    #expect(manager.history.last?.item.destination == s.b.child("text \(suffix) 2.txt"))
    for name in ["text.txt","other"] { #expect(try readFile(s.b.child(name)) == "original") }
    for name in ["text \(suffix).txt","text \(suffix) 2.txt","other \(suffix)"] {
        #expect(try readFile(s.b.child(name)) == "new")
    }
    #expect(manager.backups.isEmpty)
    #expect(app.quitState == .ready)
}

@Test @MainActor func replaceCopiesAndRestoreBackups() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    let jobs = ["a.txt","b.txt"].map { Transfer(s.a.child($0),s.b.child($0),verify:true) }
    for job in jobs {
        try s.write(job.source,"current")
        try s.write(job.destination,"previous")
    }
    manager.enqueue(jobs,resolveCopies:true)
    try await waitForOperation { manager.conflict != nil }
    manager.resolve(jobs[0].id,.replace,all:true)
    try await waitForOperation { !manager.hasWork }
    #expect(manager.history.allSatisfy { $0.outcome == .completed && $0.item.verify })
    #expect(manager.backups.count == 2)
    for job in jobs { #expect(try readFile(job.destination) == "current") }
    manager.clearHistory()
    let reloaded = TransferManager(defaults:defaults)
    #expect(reloaded.backups == manager.backups)
    let backup = try #require(reloaded.backups.first)
    let restored = try backup.restore()
    #expect(restored != backup.original)
    #expect(try String(contentsOf:restored,encoding:.utf8) == "previous")
    #expect(try String(contentsOf:backup.original,encoding:.utf8) == "current")
    try fm.removeItem(at:backup.original)
    #expect(try backup.restore() == backup.original)
    #expect(try String(contentsOf:backup.original,encoding:.utf8) == "previous")
    #expect(try String(contentsOf:backup.file,encoding:.utf8) == "previous")
    try Data("modified".utf8).write(to:backup.file)
    #expect(throws:Problem.self) { try backup.restore() }
    reloaded.forget(backup)
    #expect(TransferManager(defaults:defaults).backups.count == 1)
    #expect(fm.fileExists(atPath:backup.file.path))
}

@Test @MainActor func staleReplaceAndCancelConflict() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    let file = Transfer(s.a.child("file"),s.b.child("file"))
    let folder = Transfer(s.a.child("dir"),s.b.child("dir"))
    try s.write(file.source,"new")
    try s.write(file.destination,"old")
    try Storage.mkdir(folder.source)
    try Storage.mkdir(folder.destination)
    manager.enqueue([file,folder],resolveCopies:true)
    try await waitForOperation { manager.conflict != nil }
    try Data("changed".utf8).write(to:file.destination.url!,options:.atomic)
    manager.resolve(file.id,.replace,all:true)
    try await waitForOperation { manager.conflict?.id == folder.id }
    #expect(manager.conflict?.replacement == nil)
    manager.resolve(folder.id,.replace,all:false)
    #expect(manager.conflict?.id == folder.id)
    var stopped = false
    manager.stopAll { stopped = true }
    try await waitForOperation { stopped }
    #expect(!manager.hasWork && manager.conflict == nil)
    #expect(manager.history.map(\.outcome) == [.cancelled,.failed])
    #expect(manager.backups.isEmpty)
    #expect(try readFile(file.destination) == "changed")
    #expect(try Set(fm.contentsOfDirectory(atPath:s.b.path)) == ["dir","file"])
}

@Test func replacementRefusesLinksAndLateChanges() throws {
    let s = try Sandbox(); defer { s.clean() }
    let src = s.a.child("one"), dest = s.b.child("one")
    try s.write(src,"new")
    try fm.createSymbolicLink(atPath:dest.path,withDestinationPath:src.path)
    #expect(CopyConflict.Replacement(Transfer(src,dest)) == nil)
    try fm.removeItem(atPath:dest.path)
    try s.write(dest,"old")
    let grant = try #require(CopyConflict.Replacement(Transfer(src,dest)))
    let token = TransferControl()
    #expect(throws:Problem.self) {
        try TransferEngine.stage(dest.url!,token,replacement:grant) { stage in
            try fm.copyItem(at:src.url!,to:stage)
            try Data("another".utf8).write(to:dest.url!,options:.atomic)
        }
    }
    #expect(try readFile(dest) == "another")
    #expect(token.backup == nil)
}

@Test @MainActor func undoGroupedMovesAndPartialRenames() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    let app = Browser(manager:manager)
    app.left.tabs = [Tab(place:s.a)]
    app.right.tabs = [Tab(place:s.b)]
    let undo = UndoManager()
    app.undoManager = undo
    let a = s.a.child("a"), b = s.a.child("b")
    try s.write(a,"one")
    try s.write(b,"two")
    app.enqueue([(a,s.b.child("a")),(b,s.b.child("b"))],move:true)
    try await waitForOperation { !manager.hasWork }
    try #require(undo.canUndo)
    undo.undo()
    #expect(app.quitState == .busy)
    try await waitForOperation { !app.busy }
    #expect(try readFile(a) == "one")
    #expect(try readFile(b) == "two")
    #expect(!undo.canUndo)
    app.renameBatch([(a,s.a.child("x")),(s.a.child("missing"),s.a.child("y"))])
    #expect(app.quitState == .busy)
    try await waitForOperation { !app.busy }
    try #require(undo.canUndo && app.error != nil)
    app.error = nil
    undo.undo()
    try await waitForOperation { !app.busy }
    #expect(try readFile(a) == "one")
    #expect(app.error == nil)
    #expect(app.renameInline(Entry(place:a,folder:false),to:"z"))
    try await waitForOperation { !app.busy }
    try #require(undo.canUndo)
    try s.write(a,"later")
    undo.undo()
    try await waitForOperation { !app.busy }
    #expect(try readFile(a) == "later")
    #expect(try readFile(s.a.child("z")) == "one")
    #expect(app.error != nil)
    app.unsavedDraft = true
    #expect(app.quitState == .editing)
}

@Test func undoRefusesUnrelatedItem() throws {
    let s = try Sandbox(); defer { s.clean() }
    let a = s.a.child("a"), b = s.b.child("b")
    try s.write(a)
    let step = try UndoMove.move(a.url!,to:b.url!)
    try Data("different".utf8).write(to:b.url!,options:.atomic)
    #expect(throws:Problem.self) { try step.restore() }
    #expect(try !Storage.exists(a))
    #expect(try readFile(b) == "different")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_TRASH"] == "1"))
@MainActor func undoTemporaryTrash() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.a.child("Cairn-test-" + UUID().uuidString)
    try s.write(file,"trash fixture")
    let undo = UndoManager()
    let app = Browser()
    app.left.tabs = [Tab(place:s.a)]
    app.right.tabs = [Tab(place:s.b)]
    app.undoManager = undo
    app.trash = [file]
    app.remove()
    try await waitForOperation { !app.busy }
    try #require(undo.canUndo, "\(app.error ?? "")")
    #expect(try !Storage.exists(file))
    undo.undo()
    try await waitForOperation { !app.busy }
    #expect(app.error == nil)
    #expect(try readFile(file) == "trash fixture")
}

@Test func samePathCopyCanOnlyKeepBothOrSkip() throws {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.a.child("draft")
    try s.write(file,"original")
    let item = Transfer(file,file)
    let token = TransferControl(batch:CopyConflict.Batch([item]))
    token.present = { [weak token] conflict in
        #expect(conflict.replacement == nil)
        token?.answer(.keepBoth,all:false)
    }
    try TransferEngine.run(item,token)
    let second = try #require(token.redirected)
    #expect(second != file)
    #expect(try readFile(second) == "original")
    #expect(try readFile(file) == "original")
    #expect(throws:Problem.self) { try TransferEngine.run(item,TransferControl()) }
    let nested = Transfer(s.a,s.a.child("nested"))
    #expect(throws:Problem.self) { try TransferEngine.run(nested,TransferControl(batch:CopyConflict.Batch([nested]))) }
}

@Test @MainActor func syncBackupsInActivity() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    let app = Browser(manager:manager)
    app.active.tabs = [Tab(place:s.a)]
    app.active.index = 0
    app.other.tabs = [Tab(place:s.b)]
    app.other.index = 0
    let file = s.b.child("report.txt")
    try s.write(file,"old")
    try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:100000)],ofItemAtPath:file.path)
    try s.write(s.a.child(file.title),"new")
    let changes = try Sync.compare(s.a,s.b,hidden:false)
    let pair = try #require(Sync.updatePair(changes[0],direction:0))
    try await Sync.applyUpdates([pair]) { manager.remember($0) }
    let backup = try #require(manager.backups.first)
    #expect(app.history.first?.contains(backup.route) == true)
    manager.saveHistory()
    #expect(TransferManager(defaults:defaults).backups == [backup])
    app.restore(backup)
    #expect(app.quitState == .busy)
    try await waitForOperation { !app.busy }
    #expect(app.error == nil)
    #expect(try readFile(file) == "new")
    #expect(try readFile(s.b.child("report \(tr("backup.suffix")).txt")) == "old")
}

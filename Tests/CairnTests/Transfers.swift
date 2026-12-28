import Foundation
import AppKit
import Testing
@testable import Cairn

@Test func verifiedTransferTree() throws {
    let s = try Sandbox(); defer { s.clean() }
    let root = s.a.child("Résumé.app"), target = s.b.child("Copy.app")
    try Storage.mkdir(root)
    try Storage.mkdir(root.child("empty"))
    try s.write(root.child(".hidden"),"abc")
    try s.write(root.child("data"),String(repeating:"y",count:1_100_000))
    try fm.createSymbolicLink(atPath:root.child("link").path,withDestinationPath:"../missing")
    let control = TransferControl()
    try TransferEngine.run(Transfer(root,target,verify:true),control)
    #expect(control.snapshot.bytes == 1_100_003)
    #expect(control.snapshot.verified == 2_200_006)
    #expect(control.snapshot.fraction == 1)
    #expect(try fm.destinationOfSymbolicLink(atPath:target.child("link").path) == "../missing")
    #expect(try Storage.exists(target.child("empty")))
    #expect(try String(contentsOf:target.child(".hidden").url!,encoding:.utf8) == "abc")
    try Data("xyz".utf8).write(to:target.child(".hidden").url!,options:.atomic)
    #expect(throws:Problem.self) { try TransferEngine.verify(root.url!,target.url!,control) }
    #expect(throws:Problem.self) { try TransferEngine.run(Transfer(root,target),control) }
    #expect(throws:Problem.self) { try TransferEngine.run(Transfer(root,root.child("child")),control) }
    #expect(try fm.contentsOfDirectory(atPath:s.b.path) == ["Copy.app"])
}

@Test func transferPreflightAndMove() throws {
    let s = try Sandbox(); defer { s.clean() }
    let from = s.a.child("large"), to = s.b.child("new")
    try s.write(from)
    #expect(throws:Problem.self) { try TransferEngine.checkSpace(101,available:100) }
    try TransferEngine.checkSpace(100,available:100)
    try TransferEngine.checkSpace(100,available:nil)
    let control = TransferControl()
    control.cancel()
    #expect(throws:CancellationError.self) { try TransferEngine.run(Transfer(from,to),control) }
    #expect(try !Storage.exists(to))
    try TransferEngine.run(Transfer(from,to,moving:true),TransferControl())
    #expect(try !Storage.exists(from))
    #expect(try String(contentsOf:to.url!,encoding:.utf8) == "Hello")
    try s.write(from,"another")
    #expect(throws:Problem.self) { try TransferEngine.run(Transfer(from,to,moving:true),TransferControl()) }
    #expect(try Storage.exists(from))
    #expect(try String(contentsOf:to.url!,encoding:.utf8) == "Hello")
}

@Test func remoteStatisticsAcrossReads() {
    var parser = RemoteStatistics()
    let control = TransferControl()
    control.update(.init(phase:.copying))
    parser.consume(Data("{\"sta".utf8),control:control)
    parser.consume(Data("ts\":{\"bytes\":32,\"totalBytes\":128}}\n{\"level\":\"error\",\"msg\":\"offline\"}\n".utf8),control:control)
    #expect(control.snapshot.fraction == 0.25)
    #expect(parser.error == "offline")
}

@Test func stagedCopyCleanupAndLateCollision() throws {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.b.child("file")
    let to = try #require(file.url)
    let control = TransferControl()
    #expect(throws:CancellationError.self) {
        try TransferEngine.stage(to,control) { payload in
            try Data("partial".utf8).write(to:payload)
            control.cancel()
        }
    }
    #expect(try fm.contentsOfDirectory(atPath:s.b.path).isEmpty)
    #expect(throws:Problem.self) {
        try TransferEngine.stage(to,TransferControl()) { payload in
            try Data("finished".utf8).write(to:payload)
            try s.write(file,"someone else")
        }
    }
    #expect(try fm.contentsOfDirectory(atPath:s.b.path) == ["file"])
    #expect(try String(contentsOf:to,encoding:.utf8) == "someone else")
}

@Test func transferRateAndETA() {
    var rate = TransferRate()
    rate.sample(0,at:1)
    let progress = TransferProgress(phase:.copying,bytes:100,total:400)
    #expect(rate.remaining(progress) == nil)
    rate.sample(100,at:2)
    #expect(rate.bytesPerSecond == 100)
    #expect(rate.remaining(progress) == 3)
    #expect(rate.remaining(TransferProgress()) == nil)
    rate.sample(0,at:3)
    #expect(rate.bytesPerSecond == 0)
}

@MainActor private func loadObject(_ provider: NSItemProvider) async throws -> NSItemProviderReading? {
    try await withCheckedThrowingContinuation { continuation in
        provider.loadObject(ofClass:NSURL.self) { object, error in
            if let error { continuation.resume(throwing:error) }
            else { continuation.resume(returning:object) }
        }
    }
}

@MainActor private func loadData(_ provider: NSItemProvider, _ type: NSPasteboard.PasteboardType) async throws -> Data? {
    try await withCheckedThrowingContinuation { continuation in
        provider.loadDataRepresentation(forTypeIdentifier:type.rawValue) { data, error in
            if let error { continuation.resume(throwing:error) }
            else { continuation.resume(returning:data) }
        }
    }
}

@MainActor private func waitForTransfer(_ done: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by:.seconds(8))
    while !done() && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(10)) }
    try #require(done())
}

@Test @MainActor func inlineRename() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    let app = Browser(manager:manager)
    app.left.tabs = [Tab(place:s.a)]
    app.right.tabs = [Tab(place:s.b)]
    let file = Entry(place:s.a.child("before.txt"),folder:false)
    let folder = Entry(place:s.b.child("Folder"),folder:true)
    try s.write(file.place)
    try s.write(s.a.child("taken.txt"),"original")
    try Storage.mkdir(folder.place)
    try s.write(folder.place.child("inside"))
    #expect(!app.renameInline(file,to:file.name))
    #expect(app.error == nil)
    #expect(!app.renameInline(file,to:"../invalid"))
    #expect(app.error != nil)
    app.error = nil
    #expect(!app.renameInline(file,to:"taken.txt"))
    #expect(app.error != nil)
    #expect(!manager.hasWork && manager.history.isEmpty)
    #expect(try String(contentsOf:s.a.child("taken.txt").url!,encoding:.utf8) == "original")

    #expect(app.renameInline(file,to:"after.txt"))
    #expect(app.renameInline(folder,to:"New folder"))
    try await waitForTransfer { !manager.hasWork }
    #expect(manager.history.map(\.outcome) == [.completed,.completed])
    #expect(try !Storage.exists(file.place))
    #expect(try !Storage.exists(folder.place))
    #expect(try Storage.exists(s.a.child("after.txt")))
    #expect(try Storage.exists(s.b.child("New folder/inside")))

    // A search result can belong to a nested folder on a remote.
    manager.pauseQueue(true)
    let remote = Entry(place:Place("/nested/file",on:"docs"),folder:false)
    #expect(app.renameInline(remote,to:"edited"))
    #expect(manager.pending.first?.source == remote.place)
    #expect(manager.pending.first?.destination == Place("/nested/edited",on:"docs"))
    #expect(manager.pending.first?.moving == true)
}

@Test @MainActor func gridActionSelection() {
    let pane = Pane(home)
    let entries = ["first","second","other"].map { Entry(place:pane.current.child($0),folder:false) }
    pane.rows = entries
    pane.selection = [entries[0].id,entries[1].id]
    #expect(pane.actionIDs(for:entries[1]) == [entries[0].id,entries[1].id])
    #expect(pane.actionIDs(for:entries[2]) == [entries[2].id])
    #expect(pane.selection == [entries[0].id,entries[1].id])
}

@Test @MainActor func duplicateSelection() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    let app = Browser(manager:manager)
    let pane = app.active
    pane.index = 0
    pane.tabs = [Tab(place:s.a)]
    let report = s.a.child("report.txt"), folder = s.a.child("Folder")
    try s.write(report,"report")
    try Storage.mkdir(folder)
    try s.write(folder.child("inside"),"inside")
    pane.rows = [Entry(place:report,folder:false),Entry(place:folder,folder:true)]
    pane.selection = [report.id,folder.id]
    manager.pauseQueue(true)
    // Issue all three commands before the first one can finish planning.
    app.duplicate()
    pane.selection = [report.id]
    app.duplicate()
    pane.selection = [folder.id]
    app.duplicate()
    pane.selection = []
    try await waitForTransfer { app.tasks == 0 }
    let suffix = tr("duplicate.copy")
    let first = s.a.child("report \(suffix).txt"), second = s.a.child("report \(suffix) 2.txt")
    let dirs = [s.a.child("Folder \(suffix)"),s.a.child("Folder \(suffix) 2")]
    try #require(manager.pending.count == 4)
    #expect(Set(manager.pending.prefix(2).map(\.destination)) == [first,dirs[0]])
    #expect(manager.pending.suffix(2).map(\.destination) == [second,dirs[1]])
    manager.pauseQueue(false)
    try await waitForTransfer { manager.history.count == 4 && !manager.hasWork }
    #expect(manager.history.allSatisfy { $0.outcome == .completed })
    for file in [first,second] {
        #expect(try String(contentsOf:file.url!,encoding:.utf8) == "report")
    }
    for dir in dirs {
        #expect(try String(contentsOf:dir.child("inside").url!,encoding:.utf8) == "inside")
    }
    #expect(try String(contentsOf:report.url!,encoding:.utf8) == "report")
    #expect(app.error == nil)
}

@Test @MainActor func paneDropCopiesFiles() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    let app = Browser(manager:manager)
    app.left.tabs = [Tab(place:s.a)]
    app.right.tabs = [Tab(place:s.b)]
    let first = s.a.child("one.txt"), second = s.a.child("two.txt")
    try s.write(first,"one")
    try s.write(second,"two")
    let provider = try #require(app.dragProvider(Entry(place:first,folder:false)))
    let payload = try #require(try await loadData(provider,.cairnEntry))
    #expect(String(data:payload,encoding:.utf8) == first.url?.absoluteString)
    let urls = try [first,second].map { try #require($0.url) }
    #expect(app.acceptDrop(urls, into:app.right))
    try await waitForTransfer { manager.history.count == 2 && !manager.hasWork }
    #expect(manager.history.allSatisfy { $0.outcome == .completed })
    #expect(try String(contentsOf:s.b.child("one.txt").url!,encoding:.utf8) == "one")
    #expect(try String(contentsOf:s.b.child("two.txt").url!,encoding:.utf8) == "two")
}

@Test @MainActor func paneDropResolvesSSHProvider() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    manager.pauseQueue(true)
    let app = Browser(manager:manager)
    app.left.tabs = [Tab(place:s.a)]
    app.right.tabs = [Tab(place:s.b)]
    let entry = Entry(place:Place("/remote/report.txt",on:"sftp://example.test"),folder:false)
    app.left.rows = [entry]
    let provider = try #require(app.dragProvider(entry))
    let object = try await loadObject(provider)
    let url = try #require((object as? NSURL) as URL?)
    let payload = try #require(try await loadData(provider,.cairnEntry))
    #expect(String(data:payload,encoding:.utf8) == url.absoluteString)
    let dropped = try #require(String(data:payload,encoding:.utf8).flatMap(URL.init(string:)))
    #expect(app.acceptDrop([dropped], into:app.right))
    try await waitForTransfer { manager.pending.count == 1 }
    #expect(manager.pending.first?.source == entry.place)
    #expect(manager.pending.first?.destination == s.b.child("report.txt"))
    #expect(manager.pending.first?.moving == false)
}

@Test @MainActor func paneDropResolvesVisibleSSHSelection() throws {
    let app = Browser()
    let root = Place("/remote",on:"sftp://example.test")
    let entries = (0..<512).map { Entry(place:root.child("File \($0) & #.txt"),folder:false) }
    let other = Entry(place:root.child("Other.txt"),folder:false)
    app.left.rows = entries
    app.right.rows = [entries[0],other]
    let ordered = [other] + entries.reversed()
    let urls = try ordered.map { try #require(app.dragURL($0)) }
    let foreign = try #require(Browser().dragURL(other))
    #expect(app.dragSources([foreign] + urls) == ordered.map(\.place))

    // Revalidate at drop time, including entries still visible in the other pane.
    app.left.filter = "no matches"
    #expect(app.dragSources(urls) == [other.place,entries[0].place])
    app.right.rows = []
    #expect(app.dragSources(urls).isEmpty)
}

@Test @MainActor func paneDropRejectsUnsupportedPayloads() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    manager.pauseQueue(true)
    let app = Browser(manager:manager)
    app.left.tabs = [Tab(place:s.a)]
    app.right.tabs = [Tab(place:s.b)]
    let forged = try #require(URL(string:"cairn-drag://forged?entry=/tmp/file"))
    let network = try #require(URL(string:"sftp://example.test/secret"))
    #expect(app.dragSources([forged,network]).isEmpty)
    #expect(!app.acceptDrop([forged], into:app.right))
    #expect(!app.acceptDrop([network], into:app.right))
    #expect(!app.acceptDrop([try #require(s.a.child("here.txt").url)], into:app.left))
    #expect(manager.pending.isEmpty && !manager.hasWork)
}

@Test @MainActor func failureContinuationRetryAndHistory() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    let app = Browser(manager:manager)
    app.left.tabs = [Tab(place:s.a)]
    app.right.tabs = [Tab(place:s.b)]
    let pairs = ["first","collision","last"].map { (s.a.child($0),s.b.child($0)) }
    for pair in pairs { try s.write(pair.0) }
    try s.write(pairs[1].1,"original")
    manager.verifyCopies = true
    app.enqueue(pairs)
    try await waitForTransfer { !manager.hasWork }
    #expect(manager.history.map(\.outcome) == [.completed,.failed,.completed])
    #expect(try Storage.exists(pairs[2].1))
    #expect(try String(contentsOf:pairs[1].1.url!,encoding:.utf8) == "original")
    let failed = try #require(manager.history.first { $0.outcome == .failed })
    #expect(failed.diagnostic != nil)
    #expect(app.inspector && app.inspectorPage == 1)
    try fm.removeItem(at:pairs[1].1.url!)
    app.retry(failed.item)
    try await waitForTransfer { !manager.hasWork }
    #expect(manager.history.first?.outcome == .completed)
    #expect(manager.history.first?.id != failed.id)
    #expect(try String(contentsOf:pairs[1].1.url!,encoding:.utf8) == "Hello")
    let restored = TransferManager(defaults:defaults)
    #expect(restored.verifyCopies && !restored.hasWork)
    #expect(restored.history.map(\.id) == manager.history.map(\.id))
    #expect(restored.history.allSatisfy { $0.diagnostic == nil })
    restored.clearHistory()
    #expect(TransferManager(defaults:defaults).history.isEmpty)
}

@Test @MainActor func reorderHoldResumeAndCancel() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let items = ["a","b","c","d"].map { Transfer(Place("/" + $0),Place("/other/" + $0)) }
    let manager = TransferManager(defaults:defaults) { _,_ in }
    manager.pauseQueue(true)
    manager.enqueue(items)
    manager.reorder(items[1].id,by:-1)
    manager.reorder(items[1].id,by:-1)
    manager.toggleHold(items[2].id)
    manager.cancel(items[3].id)
    #expect(manager.pending == [items[1],items[0],items[2]])
    manager.pauseQueue(false)
    try await waitForTransfer { manager.running == nil }
    #expect(manager.pending == [items[2]])
    #expect(manager.history.map(\.item) == [items[0],items[1],items[3]])
    #expect(manager.history.last?.outcome == .cancelled)
    manager.toggleHold(items[2].id)
    try await waitForTransfer { !manager.hasWork }
    #expect(manager.history.first?.item == items[2])
}

@Test @MainActor func inFlightPauseAndCancel() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let gate = DispatchSemaphore(value:0)
    let manager = TransferManager(defaults:defaults) { _, control in
        _ = gate.wait(timeout:.now() + 5)
        try control.checkpoint()
    }
    let first = Transfer(Place("/one"),Place("/other/one"))
    let second = Transfer(Place("/two"),Place("/other/two"))
    manager.enqueue([first,second])
    manager.toggleHold(first.id)
    gate.signal()
    #expect(manager.isHeld)
    manager.toggleHold(first.id)
    try await waitForTransfer { manager.running == second }
    manager.toggleHold(second.id)
    gate.signal()
    manager.cancel(second.id)
    try await waitForTransfer { !manager.hasWork }
    #expect(manager.history.map(\.outcome) == [.cancelled,.completed])
    #expect(manager.held.isEmpty)
}

@Test func remoteOperationsAndLiveStatistics() throws {
    typealias Remote = TransferEngine.RemoteOperation
    #expect(Remote.directory.rawValue == "copy")
    #expect(Remote.directory.flags.contains("--create-empty-src-dirs"))
    #expect(!Remote.file.flags.contains("--create-empty-src-dirs"))
    #expect(!Remote.move.flags.contains("--create-empty-src-dirs"))
    let control = TransferControl()
    try Tool.run("/bin/sh",["-c",#"echo '{"stats":{"bytes":256,"totalBytes":512}}' >&2"#],control:control,stats:true)
    #expect(control.snapshot.fraction == 0.5)
    do {
        try Tool.run("/bin/sh",["-c",#"echo '{"level":"error","msg":"server offline"}' >&2; exit 1"#],
                     control:control,stats:true)
        Issue.record("Expected failure")
    } catch let error as Problem {
        #expect(error.errorDescription == "server offline")
    }
}

@Test func remoteCollisionAndServerRename() {
    var parser = RemoteStatistics()
    let control = TransferControl()
    for operation in [TransferEngine.RemoteOperation.file,.directory,.move] {
        #expect(operation.flags.contains("--ignore-existing"))
        #expect(operation.flags.contains("--immutable"))
    }
    parser.consume(Data("{\"stats\":{\"bytes\":0,\"totalBytes\":0,\"checks\":1,\"renames\":0}}\n".utf8),control:control)
    #expect(parser.skipped)
    parser.consume(Data("{\"stats\":{\"bytes\":4,\"totalBytes\":4,\"checks\":1,\"renames\":1}}\n".utf8),control:control)
    #expect(!parser.skipped)
}

@Test @MainActor func stopAllAndSaveBoundedHistory() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults) { _, control in
        control.pause(true)
        try control.checkpoint()
    }
    let items = (0..<205).map { Transfer(Place("/\($0)"),Place("/other/\($0)")) }
    manager.enqueue(items)
    var stopped = false
    manager.stopAll { stopped = true }
    try await waitForTransfer { stopped }
    #expect(!manager.hasWork)
    #expect(manager.history.count == 200)
    let restored = TransferManager(defaults:defaults)
    #expect(restored.history.count == 200)
    #expect(restored.history.allSatisfy { $0.outcome == .cancelled })
}

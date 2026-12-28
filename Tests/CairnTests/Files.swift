import Testing
import Foundation
@testable import Cairn

struct Sandbox {
    let dir = fm.temporaryDirectory.appendingPathComponent("Cairn-tests-" + UUID().uuidString)
    let a: Place, b: Place
    init() throws {
        a = Place(dir.appendingPathComponent("A").path)
        b = Place(dir.appendingPathComponent("B").path)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        try Storage.mkdir(a); try Storage.mkdir(b)
    }
    func write(_ p: Place, _ s: String = "Hello") throws { try Data(s.utf8).write(to:p.url!,options:.withoutOverwriting) }
    func clean() { try? fm.removeItem(at:dir) }
}
@Test func names() throws {
    for name in [".","..","","abc/def","a\0b"] { #expect(throws:Problem.self) { try Place.validate(name) } }
    try Place.validate("Résumé & $1.txt")
    #expect(Place("/a/b",on:"test").ancestors.map(\.id) == ["test:/","test:/a","test:/a/b"])
}
@Test func copyMove() throws {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.a.child("résumé #1.txt"), dest = s.b.child(file.title)
    try s.write(file)
    try Storage.transfer(file,to:dest)
    #expect(try Data(contentsOf:dest.url!) == Data("Hello".utf8))
    #expect(throws:Problem.self) { try Storage.transfer(file,to:dest,moving:true) }
    #expect(try Storage.exists(file))
    try Storage.transfer(dest,to:s.b.child("renamed résumé"),moving:true)
    #expect(try !Storage.exists(dest))
    #expect(try Storage.exists(s.b.child("renamed résumé")))
}
@Test func nestedProtection() throws {
    let s = try Sandbox(); defer { s.clean() }
    let sub = s.a.child("sub")
    try Storage.mkdir(sub)
    #expect(throws:Problem.self) { try Storage.transfer(s.a,to:sub.child("A")) }
    #expect(throws:Problem.self) { try Sync.compare(s.a,sub,hidden:true) }
    try fm.createSymbolicLink(at:s.b.child("alias").url!,withDestinationURL:sub.url!)
    try #require(s.a.contains(s.b.child("alias/A")))
    #expect(throws:Problem.self) { try Storage.transfer(s.a,to:s.b.child("alias/A")) }
}
@Test func searchAndHidden() throws {
    let s = try Sandbox(); defer { s.clean() }
    try s.write(s.a.child(".hidden"))
    try Storage.mkdir(s.a.child("sub"))
    try s.write(s.a.child("sub/test.txt"))
    #expect(try Storage.list(s.a,hidden:false).count == 1)
    #expect(try Storage.list(s.a,hidden:true).count == 2)
    #expect(try Search.find(s.a,query:"HELLO",hidden:false,content:true).map(\.name) == ["test.txt"])
    #expect(try Search.find(s.a,query:"test",hidden:true,content:false).count == 1)
}
@Test func comparison() throws {
    let s = try Sandbox(); defer { s.clean() }
    for p in [s.a,s.b] { try Storage.mkdir(p.child("d")) }
    try s.write(s.a.child("d/one"))
    try s.write(s.b.child("two"))
    try s.write(s.a.child("conflict"),"123")
    try s.write(s.b.child("conflict"),"4567")
    let changes = try Sync.compare(s.a,s.b,hidden:true)
    #expect(changes.count == 3)
    let all = Sync.additions(changes,left:s.a,right:s.b,direction:2)
    #expect(all.count == 2)
    #expect(Sync.additions(changes,left:s.a,right:s.b,direction:0).count == 1)
    for (from,to) in all { try Storage.transfer(from,to:to) }
    #expect(try Sync.compare(s.a,s.b,hidden:true).map(\.id) == ["conflict"])
    #expect(try String(contentsOf:s.b.child("conflict").url!,encoding:.utf8) == "4567")
}
@Test func batchRename() throws {
    let items = ["a","b"].map { Entry(place:Place("/" + $0 + ".txt"),folder:false) }
    let plan = try Storage.renamePlan(items,find:"txt",replacement:"md",prefix:"{n}_")
    #expect(plan.map { $0.1.title } == ["001_a.md","002_b.md"])
    #expect(throws:Problem.self) { try Storage.renamePlan(items,find:"a",replacement:"b",prefix:"") }
}
@Test func duplicateNaming() throws {
    func name(_ name: String, folder: Bool = false, taken: Set<String> = [], suffix: String = "copy") throws -> String {
        try Storage.duplicateName(name,folder:folder,suffix:suffix) { taken.contains($0) }
    }
    #expect(try name("report.pdf") == "report copy.pdf")
    #expect(try name("report.pdf",taken:["report copy.pdf"]) == "report copy 2.pdf")
    #expect(try name("report.pdf",taken:["report copy.pdf","report copy 2.pdf"]) == "report copy 3.pdf")
    #expect(try name("report copy.pdf") == "report copy 2.pdf")
    #expect(try name("report copy 2.pdf") == "report copy 3.pdf")
    let last = "report copy \(Int.max).pdf", previous = "report copy \(Int.max - 1).pdf"
    #expect(try name(last) == "report copy \(Int.max) copy.pdf")
    #expect(try name(previous) == last)
    #expect(try name(previous,taken:[last]) == "report copy \(Int.max - 1) copy.pdf")
    #expect(try name("Docs",folder:true) == "Docs copy")
    #expect(try name("Docs",folder:true,taken:["Docs copy","Docs copy 2"]) == "Docs copy 3")
    #expect(try name("Docs copy",folder:true) == "Docs copy 2")
    #expect(try name(".env") == ".env copy")
    #expect(try name("archive.tar.gz") == "archive.tar copy.gz")
    #expect(try name("Rapport.pdf",taken:["Rapport copie.pdf"],suffix:"copie") == "Rapport copie 2.pdf")
}
@Test func zipRoundTrip() throws {
    let s = try Sandbox(); defer { s.clean() }
    try s.write(s.a.child("-t.txt"))
    let zip = s.b.child("a.zip")
    try Tool.run("/usr/bin/zip",["-qry",zip.path,"--","-t.txt"],at:s.a.url)
    try Tool.run("/usr/bin/ditto",["-x","-k",zip.path,s.b.path])
    #expect(try Storage.exists(s.b.child("-t.txt")))
}
@Test @MainActor func tabsAndHistory() throws {
    let s = try Sandbox(); defer { s.clean() }
    let p = Pane(s.a.url!)
    p.go(s.b); p.back()
    #expect(p.current == s.a)
    p.back(true)
    #expect(p.current == s.b)
    p.go(s.a,new:true)
    #expect(p.tabs.count == 2)
    p.close(1)
    #expect(p.current == s.b)
    p.task?.cancel()
}

@Test func remoteProfiles() throws {
    let json = #"[{"name":"lab","type":"sftp"},{"Name":"docs:","Type":"webdav"},{"name":"skip","type":"s3"},{"name":"other","type":"nfs"}]"#
    #expect(try Tool.decodeProfiles(Data(json.utf8)) == ["docs","lab"])
    #expect(Place("/private/tmp/../var/",on:"lab").id == "lab:/private/var")
}
@Test func fileDiff() throws {
    let s = try Sandbox(); defer { s.clean() }
    let a = s.a.child("original.txt"), b = s.b.child("copy.txt")
    try s.write(a,"one\n"); try s.write(b,"two\n")
    let diff = try InspectionTools.diff(Entry(place:a,folder:false),Entry(place:b,folder:false))
    #expect(diff.contains("-one\n+two"))
}
@Test func readArchive() throws {
    let s = try Sandbox(); defer { s.clean() }
    try s.write(s.a.child("example.txt"))
    let zip = s.b.child("test archive.zip")
    try Tool.run("/usr/bin/zip",["-qry",zip.path,"--","example.txt"],at:s.a.url)
    #expect(try InspectionTools.zip(zip) == ["example.txt"])
}
@Test @MainActor func filterAndSort() {
    let p = Pane(home)
    p.rows = [Entry(place:Place("/file.txt"),folder:false,size:2),Entry(place:Place("/dir"),folder:true),Entry(place:Place("/z.txt"),folder:false,size:1)]
    #expect(p.visible.map(\.name) == ["dir","file.txt","z.txt"])
    p.filter = ".txt"
    p.sort = .size
    #expect(p.visible.map(\.name) == ["z.txt","file.txt"])
    p.ascending = false
    #expect(p.visible.first?.name == "file.txt")
}

@Test func updateBackupAndStaleCheck() throws {
    let s = try Sandbox(); defer { s.clean() }
    let a = s.a.child("message"), b = s.b.child("message")
    try s.write(a,"new"); try s.write(b,"old")
    try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:100000)],ofItemAtPath:b.path)
    let change = try #require(try Sync.compare(s.a,s.b,hidden:false).first)
    #expect(Sync.updatePair(change,direction:1) == nil)
    let pair = try #require(Sync.updatePair(change,direction:2))
    let copy = try Sync.update(pair.0,pair.1)
    #expect(try String(contentsOf:copy.file,encoding:.utf8) == "old")
    #expect(try String(contentsOf:b.url!,encoding:.utf8) == "new")
    #expect(throws:Problem.self) { try Sync.update(pair.0,pair.1) }
}

@Test func gitBadgesInNestedFolders() throws {
    let s = try Sandbox(); defer { s.clean() }
    let root = s.a, sources = root.child("Sources"), folder = sources.child("Cairn")
    try Storage.mkdir(sources)
    try Storage.mkdir(folder)
    let tracked = folder.child("résumé with spaces.swift")
    try s.write(tracked)
    try s.write(folder.child("clean.swift"))
    try s.write(root.child("outside.swift"))
    try Tool.run("/usr/bin/git",["init","-q"],at:root.url)
    try Tool.run("/usr/bin/git",["add","."],at:root.url)
    try Tool.run("/usr/bin/git",["-c","user.name=Cairn","-c","user.email=cairn@example.invalid",
        "-c","core.hooksPath=/dev/null","commit","-qm","Initial files","--no-gpg-sign"],at:root.url)
    try Data("edited".utf8).write(to:tracked.url!)
    try s.write(folder.child("new.swift"))
    try s.write(folder.child("another.swift"))
    try Data("outside".utf8).write(to:root.child("outside.swift").url!)

    #expect(Tool.gitStatus(root.url!) == ["Sources":"M ??","outside.swift":"M"])
    #expect(Tool.gitStatus(sources.url!) == ["Cairn":"M ??"])
    let entries = try Storage.list(folder,hidden:false,git:true)
    #expect(entries.first { $0.name == tracked.title }?.git == "M")
    #expect(entries.first { $0.name == "new.swift" }?.git == "??")
    #expect(entries.first { $0.name == "clean.swift" }?.git == "")
    #expect(try Storage.list(folder,hidden:false).allSatisfy { $0.git.isEmpty })

    let untracked = folder.child("new folder")
    try Storage.mkdir(untracked)
    try s.write(untracked.child("new\nfile.swift"))
    try s.write(untracked.child(".gitignore"),"ignored.swift\n")
    try s.write(untracked.child("ignored.swift"))
    #expect(Tool.gitStatus(untracked.url!) == ["new\nfile.swift":"??",".gitignore":"??"])
}

@Test @MainActor func quickOpenMatches() {
    let files = (0..<70).map { Entry(place:Place("/file\($0).txt"),folder:false) }
    let favorite = Entry(place:Place("/files"),folder:true)
    let folders = [favorite,favorite]
    #expect(QuickOpen.matches(folders:folders,items:files,query:"FILE69") == [files[69]])
    #expect(QuickOpen.matches(folders:folders,items:files,query:"missing").isEmpty)
    #expect(QuickOpen.matches(folders:folders,items:files,query:"") == [favorite] + files.prefix(59))
    #expect(QuickOpen.matches(folders:[],items:files,query:"file") == Array(files.prefix(60)))
}

@Test func stageLiteralSelection() throws {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.a.child("a*.txt")
    try s.write(file)
    try s.write(s.a.child("another.txt"))
    try Tool.run("/usr/bin/git",["init","-q"],at:s.a.url)
    try Tool.stage([file.path],at:s.a.url!)
    let staged = try Tool.run("/usr/bin/git",["ls-files","-z"],at:s.a.url)
    #expect(staged == Data("a*.txt\0".utf8))
}

@Test func comparePackageContents() throws {
    let s = try Sandbox(); defer { s.clean() }
    for root in [s.a,s.b] { try Storage.mkdir(root.child("Sample.app")) }
    try s.write(s.a.child("Sample.app/changed"),"one")
    try s.write(s.b.child("Sample.app/changed"),"different")
    try s.write(s.b.child("Sample.app/extra"))
    #expect(try Storage.list(s.a,hidden:true).first?.folder == false)
    let changes = try Sync.compare(s.a,s.b,hidden:true)
    #expect(changes.map(\.relative) == ["Sample.app/changed","Sample.app/extra"])
    #expect(changes.allSatisfy { $0.insidePackage && !$0.selectedByDefault })
    #expect(Sync.additions(changes,left:s.a,right:s.b,direction:2).count == 1)
}

@Test func saveTextChecksOriginal() throws {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.a.child("notes.txt")
    try s.write(file,"external change")
    let draft = Data("draft".utf8)
    let current = Data("external change".utf8)
    #expect(throws:Problem.self) { try Storage.saveText(draft,to:file,original:Data("old".utf8)) }
    #expect(try Data(contentsOf:file.url!) == current)
    try Storage.saveText(draft,to:file,original:current)
    #expect(try Data(contentsOf:file.url!) == draft)
}

@Test @MainActor func partialSyncReportsBackup() async throws {
    let s = try Sandbox(); defer { s.clean() }
    for name in ["first","second"] {
        try s.write(s.a.child(name),"new")
        try s.write(s.b.child(name),"old")
        try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:100000)],ofItemAtPath:s.b.child(name).path)
    }
    let changes = try Sync.compare(s.a,s.b,hidden:false)
    let updates = changes.compactMap { Sync.updatePair($0,direction:0) }
    try #require(updates.count == 2)
    try Data("changed".utf8).write(to:s.b.child("second").url!)
    var paths = [String]()
    do {
        try await Sync.applyUpdates(updates) { paths.append($0.route) }
        Issue.record("The second destination changed after comparison.")
    } catch is Problem {}
    let backup = try #require(try Storage.list(s.b,hidden:true).first { $0.name.hasPrefix(".cairn-backup-") })
    #expect(paths == [s.b.child("first").id + " → " + backup.id])
    #expect(try Data(contentsOf:backup.place.url!) == Data("old".utf8))
    #expect(try Data(contentsOf:s.b.child("second").url!) == Data("changed".utf8))
}

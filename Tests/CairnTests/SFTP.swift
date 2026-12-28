import Foundation
import Darwin
import Testing
@testable import Cairn

@Test func sshAddressAndAliases() throws {
    let a = try SSHAddress("sftp://dev@buildhost:2222/opt/Mon%20projet")
    #expect(a.authority == "sftp://dev@buildhost:2222")
    #expect(a.urlString == "sftp://dev@buildhost:2222/opt/Mon%20projet")
    #expect(try SSHAddress("ssh://lab/a%23b%3Fc").urlString == "sftp://lab/a%23b%3Fc")
    #expect(a.path == "/opt/Mon projet")
    #expect(a.arguments.suffix(3) == ["--","buildhost","sftp"])
    #expect(a.arguments.contains("-oStrictHostKeyChecking=yes"))
    #expect(a.arguments.contains("-oBatchMode=yes"))
    #expect(try SSHAddress("ssh://lab").path == nil)
    #expect(try SSHAddress("sftp://lab/").path == "/")
    #expect(try SSHAddress("sftp://[::1]:2200").host == "::1")
    #expect(SSHAddress.aliases("Host lab dev # demo\nhost *.org !gateway\nHost=lab\nHost *") == ["dev","lab"])
    for value in ["sftp://", "sftp://a:secret@lab", "sftp://-bad", "ssh://dev:0/", "ssh://dev:65536/",
                  "sftp://foo?x=3", "sftp://example/%00", "sftp://%2Doption", "ftp://lab", "ssh://bad;name"] {
        #expect(throws:Problem.self) { try SSHAddress(value) }
    }
    let file = Place("/opt/data",on:a.authority)
    #expect(file.id == "sftp://dev@buildhost:2222/opt/data")
    #expect(file.parent.isSSH && file.url == nil)
    #expect(Place("/opt",on:"lab").id == "lab:/opt")
}

@Test func rejectInvalidSFTPPackets() {
    var truncated = SFTPReader(Data([0xff,0xff,0xff,0xff]))
    #expect(throws:SFTPError.self) { _ = try truncated.bytes() }
    var invalid = SFTPReader(Data([0,0,0,1,0xff]))
    #expect(throws:SFTPError.self) { _ = try invalid.string() }
    var unknown = SFTPReader(Data([0,0,0,16]))
    #expect(throws:SFTPError.self) { _ = try unknown.attributes() }
}

// Use the actual macOS OpenSSH subsystem over its stdio interface. No login,
// network service, developer credentials or rclone installation is needed.
private func localSFTP(_ directory: URL, interrupt: @escaping () throws -> Void = {}) throws -> SFTPClient {
    let transport = try SSHTransport(executable:"/usr/libexec/sftp-server",
                                     arguments:["-d",directory.path],interrupt:interrupt)
    return try SFTPClient(transport:transport)
}

@Test func openSSHSubsystemRoundTrip() throws {
    let s = try Sandbox(); defer { s.clean() }
    let endpoint = "sftp://cairn-test"
    let source = s.a.child("Équipe"), dest = Place(s.b.path,on:endpoint).child("copied")
    try Storage.mkdir(source)
    try Storage.mkdir(source.child("empty"))
    let data = Data((0..<540_123).map { UInt8(truncatingIfNeeded:$0) })
    try data.write(to:source.child("data #1").url!)
    try s.write(source.child(".hidden"),"abc")
    let client = try localSFTP(s.dir)
    try client.checkFolder(s.a.path)
    // Foundation and OpenSSH can spell the same temp directory under
    // /var or /private/var. Verify the actual directory on the same volume.
    let start = try client.realPath(".")
    var resolved = stat(), expected = stat()
    try #require(stat(start,&resolved) == 0)
    try #require(stat(s.dir.path,&expected) == 0)
    #expect(resolved.st_dev == expected.st_dev)
    #expect(resolved.st_ino == expected.st_ino)
    #expect(try client.realPath(s.dir.path) == start)
    let control = TransferControl()
    func run(_ transfer: Transfer) throws {
        try SFTPTransfer.run(transfer,control) { _ in try localSFTP(s.dir) }
    }
    try run(Transfer(source,dest))
    #expect(control.snapshot.bytes == 540_126)
    let entries = try client.list(dest,hidden:false)
    #expect(Set(entries.map(\.name)) == ["empty","data #1"])
    #expect(try client.list(dest,hidden:true).count == 3)
    #expect(try client.stat(dest.child("data #1").path)?.size == Int64(data.count))
    #expect(throws:Problem.self) { try run(Transfer(source,dest)) }
    let moved = dest.parent.child("moved")
    try run(Transfer(dest,moved,moving:true))
    #expect(try client.stat(dest.path) == nil)
    let other = dest.parent.child("other")
    try run(Transfer(moved,other))
    let copy = s.a.child("download")
    try run(Transfer(other,copy))
    #expect(try Data(contentsOf:copy.child("data #1").url!) == data)
    #expect(try Storage.exists(copy.child("empty")))
    #expect(try String(contentsOf:copy.child(".hidden").url!,encoding:.utf8) == "abc")
    #expect(try fm.contentsOfDirectory(atPath:s.b.path).allSatisfy { !$0.hasPrefix(".cairn-transfer-") })
    try fm.createSymbolicLink(atPath:moved.child("link").path,withDestinationPath:"..")
    #expect(throws:Problem.self) { try run(Transfer(moved,s.a.child("bad"))) }
    #expect(try !Storage.exists(s.a.child("bad")))
}

@Test func sftpNoClobberAndCancellation() throws {
    let s = try Sandbox(); defer { s.clean() }
    let client = try localSFTP(s.dir)
    let a = s.a.child("first"), b = s.b.child("existing")
    try s.write(a,"first")
    try s.write(b,"existing")
    #expect(throws:Problem.self) { try client.rename(a.path,b.path) }
    #expect(try String(contentsOf:b.url!,encoding:.utf8) == "existing")
    let control = TransferControl()
    control.cancel()
    #expect(throws:CancellationError.self) {
        try SFTPTransfer.run(Transfer(a,Place(b.path,on:"sftp://lab")),control) { _ in
            Issue.record("Cancelled transfers must not connect")
            return client
        }
    }
}

@Test(arguments:[false,true]) func sftpRejectsChangedTreePermissions(directory: Bool) throws {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.a.child("file"), target = Place(s.b.path,on:"sftp://test").child("copy")
    try s.write(file)
    let changed = directory ? s.a : file
    try fm.setAttributes([.posixPermissions:directory ? 0o755 : 0o644],ofItemAtPath:changed.path)
    let control = TransferControl(preserveMode:true)
    var changedMode = false
    #expect(throws:Problem.self) {
        try SFTPTransfer.run(Transfer(s.a,target),control) { _ in
            try localSFTP(s.dir) {
                if control.snapshot.bytes > 0 && !changedMode {
                    try fm.setAttributes([.posixPermissions:directory ? 0o700 : 0o600],ofItemAtPath:changed.path)
                    changedMode = true
                }
            }
        }
    }
    #expect(changedMode)
    #expect(try fm.contentsOfDirectory(atPath:s.b.path).isEmpty)
}

@Test(arguments:[false,true]) func sftpReadOnlyTreeLateCollision(upload: Bool) throws {
    let s = try Sandbox(); defer { s.clean() }
    let nested = s.a.child("nested"), target = s.b.child("copy")
    try Storage.mkdir(nested)
    try s.write(nested.child("file"))
    defer {
        for folder in [s.a,nested] { try? fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:folder.path) }
    }
    for folder in [nested,s.a] { try fm.setAttributes([.posixPermissions:0o555],ofItemAtPath:folder.path) }
    let item = upload ? Transfer(s.a,Place(target.path,on:"sftp://test")) :
                        Transfer(Place(s.a.path,on:"sftp://test"),target)
    let control = TransferControl(preserveMode:true)
    #expect(throws:Problem.self) {
        try SFTPTransfer.run(item,control) { _ in
            try localSFTP(s.dir) {
                if control.snapshot.bytes > 0 && !fm.fileExists(atPath:target.path) {
                    try s.write(target,"unrelated")
                }
            }
        }
    }
    #expect(try String(contentsOf:target.url!,encoding:.utf8) == "unrelated")
    #expect(try fm.contentsOfDirectory(atPath:s.b.path) == ["copy"])
    #expect(try SFTPTransfer.attributes(nested,nil).permissions == "0555")
}

@Test func sftpInterruptedUploadDrainsWrites() throws {
    let s = try Sandbox(); defer { s.clean() }
    let client = try localSFTP(s.dir)
    let stage = s.a.child(".cairn-transfer-test")
    let control = TransferControl()
    #expect(throws:CancellationError.self) {
        try client.upload(stage.path,size:12,executable:false,control:control,created:{},progress:{ _ in }) { write in
            try write(Data("hello".utf8))
            try write(Data(" world".utf8))
            control.cancel()
            try write(Data("!".utf8))
        }
    }
    // CLOSE and REMOVE must not consume leftover WRITE acknowledgements.
    try client.discard(stage.path,directory:false)
    #expect(try client.stat(stage.path) == nil)
    #expect(try client.list(Place(s.a.path,on:"sftp://lab"),hidden:true).isEmpty)
}

@Test func sftpRefusesUnsupportedRoutes() throws {
    let remote = Place("/data",on:"sftp://lab")
    let cloud = Place("/copy",on:"profile")
    #expect(throws:Problem.self) { try TransferEngine.run(Transfer(remote,cloud),TransferControl()) }
    #expect(throws:Problem.self) { try TransferEngine.run(Transfer(cloud,remote),TransferControl()) }
    #expect(throws:Problem.self) { try TransferEngine.run(Transfer(remote,remote.child("copy")),TransferControl()) }
    #expect(throws:Problem.self) { try TransferEngine.run(Transfer(remote,Place("/copy"),moving:true),TransferControl()) }
}

@Test func sshEditorPublishesAndPreservesMode() throws {
    let s = try Sandbox(); defer { s.clean() }
    let client = try localSFTP(s.dir)
    try #require(client.supportsAtomicSave)
    let target = s.a.child("Été's #1.txt")
    try s.write(target,"Original")
    try fm.setAttributes([.posixPermissions:0o751],ofItemAtPath:target.path)
    let remote = Place(target.path,on:"sftp://test")
    let original = try client.document(remote)
    let draft = Data(String(repeating:"naïve ☀\n",count:20000).utf8)
    try client.save(draft,replacing:original)
    let saved = try client.document(remote)
    #expect(saved.bytes == draft)
    #expect(saved.attributes.permissions == "0751")
    #expect(saved.attributes.owner == original.attributes.owner)
    #expect(saved.attributes.group == original.attributes.group)
    try client.save(Data(),replacing:saved)
    #expect(try Data(contentsOf:target.url!).isEmpty)
    #expect(try fm.contentsOfDirectory(atPath:s.a.path) == [target.title])
}

@Test func sshEditorRefusesStaleBytesAndMetadata() throws {
    let s = try Sandbox(); defer { s.clean() }
    let client = try localSFTP(s.dir)
    let target = s.a.child("data.txt")
    try s.write(target,"hello")
    try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
    let remote = Place(target.path,on:"sftp://test")
    let original = try client.document(remote)
    let other = Data("world".utf8), draft = Data("draft".utf8)
    try other.write(to:target.url!)
    let time = try #require(original.attributes.modified)
    try client.modified(time,at:target.path)
    #expect(try client.stat(target.path) == original.attributes)
    #expect(throws:Problem.self) { try client.save(draft,replacing:original) }
    #expect(try Data(contentsOf:target.url!) == other)
    let refreshed = try client.document(remote)
    try fm.setAttributes([.posixPermissions:0o640],ofItemAtPath:target.path)
    #expect(throws:Problem.self) { try client.save(draft,replacing:refreshed) }
    #expect(try Data(contentsOf:target.url!) == other)
    #expect(try fm.contentsOfDirectory(atPath:s.a.path) == [target.title])
}

@Test func sshEditorRejectsLinksBinaryAndOversize() throws {
    let s = try Sandbox(); defer { s.clean() }
    let client = try localSFTP(s.dir)
    let target = s.a.child("plain"), link = s.a.child("symlink")
    try s.write(target,"ok")
    try fm.createSymbolicLink(atPath:link.path,withDestinationPath:target.path)
    let remote = Place(target.path,on:"sftp://test")
    let original = try client.document(remote)
    #expect(throws:Problem.self) { try client.document(Place(link.path,on:"sftp://test")) }
    #expect(throws:Problem.self) { try client.document(remote.parent) }
    let oversized = Data(repeating:65,count:SSHDocument.limit+1)
    for data in [Data([0,1]),Data([0xff]),oversized] {
        #expect(throws:Problem.self) { try client.save(data,replacing:original) }
        try data.write(to:target.url!)
        #expect(throws:Problem.self) { try client.document(remote) }
    }
}

@Test func sshPermissionsAreScopedAndChecked() throws {
    let s = try Sandbox(); defer { s.clean() }
    let client = try localSFTP(s.dir)
    let target = s.a.child("ordinary")
    try s.write(target)
    let link = s.a.child("link")
    try fm.createSymbolicLink(atPath:link.path,withDestinationPath:target.path)
    try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
    let file = Place(target.path,on:"sftp://test")
    let before = try #require(try client.stat(file.path))
    try client.changePermissions(0o740,at:file,expected:before)
    #expect(try client.stat(file.path)?.permissions == "0740")
    #expect(throws:Problem.self) { try client.changePermissions(0o777,at:file,expected:before) }
    let current = try #require(try client.stat(file.path))
    #expect(throws:Problem.self) { try client.changePermissions(0o4755,at:file,expected:current) }
    let attrs = try #require(try client.stat(link.path))
    #expect(throws:Problem.self) {
        try client.changePermissions(0o600,at:Place(link.path,on:"sftp://test"),expected:attrs)
    }
    try fm.setAttributes([.posixPermissions:0o1700],ofItemAtPath:s.a.path)
    let directory = try #require(try client.stat(s.a.path))
    try client.changePermissions(0o750,at:file.parent,expected:directory)
    #expect(try client.stat(s.a.path)?.permissions == "1750")
    #expect(try client.stat(file.path)?.permissions == "0740")
}

@Test @MainActor func sshModeEntry() {
    #expect(SSHPermissions.parse("0640") == 0o640)
    #expect(SSHPermissions.parse("777") == 0o777)
    #expect(SSHPermissions.parse("000") == 0)
    for invalid in ["","00000","88","728","-10","+77","4755","0o700"] {
        #expect(SSHPermissions.parse(invalid) == nil)
    }
}

private func interruptCopy(_ item: Transfer, directory: URL) throws -> SSHPartial {
    let control = TransferControl(resumable:true)
    do {
        try SFTPTransfer.run(item,control) { _ in
            try SFTPClient(transport:SSHTransport(executable:"/usr/libexec/sftp-server",
                arguments:["-d",directory.path],control:control) {
                if control.snapshot.bytes >= 262144 { throw Problem("Interrupted test channel") }
            })
        }
        Issue.record("Transfer finished despite interruption")
    } catch is Problem {}
    let point = try #require(control.partial)
    #expect(point.streamed >= 262144)
    #expect(!fm.fileExists(atPath:item.destination.path))
    return try JSONDecoder().decode(SSHPartial.self,from:JSONEncoder().encode(point))
}

@Test(arguments:[false,true]) func sftpRejectedWriteKeepsOnlyNonemptyStages(resuming: Bool) throws {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.a.child("source"), target = Place(s.b.path,on:"sftp://test").child("copy")
    try Data(repeating:32,count:900000).write(to:file.url!)
    var item = Transfer(file,target)
    if resuming { item.partial = try interruptCopy(item,directory:s.dir) }
    let control = TransferControl(resumable:true)
    #expect(throws:SFTPError.self) {
        try SFTPTransfer.run(item,control) { _ in
            try SFTPClient(transport:SSHTransport(executable:"/usr/libexec/sftp-server",
                arguments:["-d",s.dir.path,"-P","write"],interrupt:{}))
        }
    }
    #expect(control.partial?.id == item.partial?.id)
    #expect(try fm.contentsOfDirectory(atPath:s.b.path) == (item.partial.map { [$0.stage.title] } ?? []))
    item.partial = control.partial
    try SFTPTransfer.run(item,TransferControl(resumable:true)) { _ in try localSFTP(s.dir) }
    #expect(try Data(contentsOf:URL(fileURLWithPath:target.path)) == Data(contentsOf:file.url!))
}

@Test func resumeBothDirectionsAfterDisconnection() throws {
    let s = try Sandbox(); defer { s.clean() }
    let source = s.a.child("sample.bin")
    let data = Data((0..<4096).map { UInt8(truncatingIfNeeded:$0) })
    let payload = (0..<180).reduce(into:Data()) { result,_ in result.append(data) }
    try payload.write(to:source.url!)
    try fm.setAttributes([.posixPermissions:0o754],ofItemAtPath:source.path)
    let remote = Place(s.b.path,on:"sftp://test").child("copy")
    for route in [Transfer(source,remote),Transfer(remote,s.a.child("download"))] {
        let saved = try interruptCopy(route,directory:s.dir)
        var retry = Transfer(route.source,route.destination)
        retry.partial = saved
        let control = TransferControl(resumable:true,preserveMode:true)
        try SFTPTransfer.run(retry,control) { _ in try localSFTP(s.dir) }
        #expect(control.snapshot.bytes == Int64(payload.count))
        #expect(control.partial == nil)
        #expect(!fm.fileExists(atPath:saved.stage.path))
        #expect(try Data(contentsOf:URL(fileURLWithPath:route.destination.path)) == payload)
        #expect(try SFTPTransfer.attributes(Place(route.destination.path),nil).permissions == "0754")
    }
}

@Test func resumeRejectsCorruptPartialOrCollision() throws {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.a.child("source"), target = s.b.child("copy")
    try Data(repeating:32,count:650000).write(to:file.url!)
    var item = Transfer(Place(file.path,on:"sftp://test"),target)
    let point = try interruptCopy(item,directory:s.dir)
    item.partial = point
    func retry() throws {
        try SFTPTransfer.run(item,TransferControl(resumable:true)) { _ in try localSFTP(s.dir) }
    }
    try s.write(target,"unrelated")
    #expect(throws:Problem.self) { try retry() }
    #expect(try Data(contentsOf:target.url!) == Data("unrelated".utf8))
    try fm.removeItem(at:target.url!)
    let original = try Data(contentsOf:point.stage.url!)
    try Data(repeating:90,count:original.count).write(to:point.stage.url!)
    #expect(throws:Problem.self) { try retry() }
    try original.write(to:point.stage.url!)
    try Data("changed".utf8).write(to:file.url!)
    #expect(throws:Problem.self) { try retry() }
    #expect(try !Storage.exists(target))
    try point.discard()
    #expect(try !Storage.exists(point.stage))
}

@Test func resumeRejectsChangedDownloadWithUnchangedMetadata() throws {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.a.child("source"), target = s.b.child("copy")
    var data = Data(repeating:32,count:650000)
    try data.write(to:file.url!)
    var item = Transfer(Place(file.path,on:"sftp://test"),target)
    let point = try interruptCopy(item,directory:s.dir)
    try #require(point.streamed >= 262144 && point.streamed < 600000)
    item.partial = point
    // Change bytes inside and beyond the saved prefix, keeping size and mtime.
    data[65536] = 65
    data[600000] = 66
    try data.write(to:file.url!)
    try fm.setAttributes([.modificationDate:point.info.date],ofItemAtPath:file.path)
    let client = try localSFTP(s.dir)
    try #require(try client.stat(file.path) == point.info)
    let control = TransferControl(resumable:true)
    #expect(throws:Problem.self) {
        try SFTPTransfer.run(item,control) { _ in client }
    }
    #expect(control.snapshot.phase == .verifying)
    #expect(control.snapshot.verified == 2 * point.streamed)
    #expect(try !Storage.exists(target))
    #expect(try Data(contentsOf:point.stage.url!) == Data(repeating:32,count:Int(point.streamed)))
}

private func resumeAfterLateCollision(upload: Bool, mode: Int, preserveMode: Bool) throws -> SFTPAttributes {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.a.child("source"), target = s.b.child("copy")
    let payload = Data(repeating:44,count:100000)
    try payload.write(to:file.url!)
    try fm.setAttributes([.posixPermissions:mode],ofItemAtPath:file.path)
    let control = TransferControl(resumable:true,preserveMode:true)
    var item = upload ? Transfer(file,Place(target.path,on:"sftp://test")) :
                        Transfer(Place(file.path,on:"sftp://test"),target)
    #expect(throws:Problem.self) {
        try SFTPTransfer.run(item,control) { _ in
            try SFTPClient(transport:SSHTransport(executable:"/usr/libexec/sftp-server",
                arguments:["-d",s.dir.path],control:control) {
                if control.snapshot.bytes == payload.count && !fm.fileExists(atPath:target.path) {
                    try s.write(target,"unrelated")
                }
            })
        }
    }
    let point = try #require(control.partial)
    try #require(point.streamed == payload.count)
    let attrs = try SFTPTransfer.attributes(Place(point.stage.path),nil)
    try #require((attrs.mode ?? 0) & 0o777 == UInt32(mode))
    try #require(try Data(contentsOf:target.url!) == Data("unrelated".utf8))
    try fm.removeItem(at:target.url!)
    item.partial = point
    let retry = TransferControl(resumable:true,preserveMode:preserveMode)
    try SFTPTransfer.run(item,retry) { _ in try localSFTP(s.dir) }
    #expect(try Data(contentsOf:target.url!) == payload)
    #expect(!fm.fileExists(atPath:point.stage.path))
    return try SFTPTransfer.attributes(target,nil)
}

@Test(arguments:[false,true]) func resumeWithPermissionPreservationDisabled(upload: Bool) throws {
    let published = try resumeAfterLateCollision(upload:upload,mode:0o644,preserveMode:false)
    #expect(published.permissions == "0600")
}

@Test(arguments:[false,true]) func resumeCompleteReadOnlyStage(upload: Bool) throws {
    let published = try resumeAfterLateCollision(upload:upload,mode:0o444,preserveMode:true)
    #expect(published.permissions == "0444")
}

@Test(arguments:[false,true]) func executableUploadWithoutSetstat(resumable: Bool) throws {
    let s = try Sandbox(); defer { s.clean() }
    let file = s.a.child("source")
    try s.write(file)
    try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path)
    let target = Place(s.b.path,on:"sftp://test").child("copy")
    let control = TransferControl(resumable:resumable)
    try SFTPTransfer.run(Transfer(file,target),control) { _ in
        try SFTPClient(transport:SSHTransport(executable:"/usr/libexec/sftp-server",
            arguments:["-d",s.dir.path,"-P","setstat,lsetstat"],interrupt:{}))
    }
    let published = try SFTPTransfer.attributes(Place(target.path),nil)
    #expect(published.permissions == "0700")
}

@Test func resumableEmptyFileRoundTrip() throws {
    let s = try Sandbox(); defer { s.clean() }
    let source = s.a.child("empty"), target = s.a.child("download")
    let remote = Place(s.b.path,on:"sftp://test").child("copy")
    try s.write(source,"")
    for item in [Transfer(source,remote),Transfer(remote,target)] {
        try SFTPTransfer.run(item,TransferControl(resumable:true)) { _ in try localSFTP(s.dir) }
        #expect(try Data(contentsOf:URL(fileURLWithPath:item.destination.path)).isEmpty)
    }
}

@Test func sftpKeepBothOnUploadAndDownload() throws {
    let s = try Sandbox(); defer { s.clean() }
    let src = s.a.child("a.txt"), dst = s.b.child("a.txt")
    try s.write(src,"new")
    try s.write(dst,"old")
    let remote = Place(dst.path,on:"sftp://test")
    for item in [Transfer(src,remote),Transfer(remote,src)] {
        let control = TransferControl(resumable:true,batch:CopyConflict.Batch([item]))
        control.present = { [weak control] conflict in
            #expect(conflict.replacement == nil)
            control?.answer(.keepBoth,all:false)
        }
        try SFTPTransfer.run(item,control) { _ in try localSFTP(s.dir) }
        let copy = try #require(control.redirected)
        #expect(copy.parent == item.destination.parent)
        #expect(copy.title == "a \(tr("duplicate.copy")).txt")
        #expect(try String(contentsOfFile:copy.path,encoding:.utf8) == (item.source.isSSH ? "old" : "new"))
    }
    #expect(try String(contentsOfFile:dst.path,encoding:.utf8) == "old")
    #expect(try String(contentsOfFile:src.path,encoding:.utf8) == "new")
}

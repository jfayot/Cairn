import Foundation
import Testing
@testable import Cairn

@Test func sshAddressAndAliases() throws {
    let a = try SSHAddress("sftp://dev@hercule:2222/opt/Mon%20projet")
    #expect(a.authority == "sftp://dev@hercule:2222")
    #expect(a.path == "/opt/Mon projet")
    #expect(a.arguments.suffix(3) == ["--","hercule","sftp"])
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
    #expect(file.id == "sftp://dev@hercule:2222/opt/data")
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
private func localSFTP(_ directory: URL) throws -> SFTPClient {
    let transport = try SSHTransport(executable:"/usr/libexec/sftp-server",
                                     arguments:["-d",directory.path],interrupt:{})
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
    #expect(try client.realPath(".") == s.dir.resolvingSymlinksInPath().path)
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

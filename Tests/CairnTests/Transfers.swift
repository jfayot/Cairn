import Foundation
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

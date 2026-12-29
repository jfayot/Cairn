import AppKit
import Testing
@testable import Cairn

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_TEST_KEYCHAIN"] == "1"))
func sshKeychainRoundTrip() throws {
    let account = "cairn-test-\(UUID().uuidString)@localhost:22"
    let original = try SSHPassword(Data(UUID().uuidString.utf8))
    let replacement = try SSHPassword(Data(UUID().uuidString.utf8))
    let store = SSHKeychain()
    try store.save(original,for:account)
    defer { try? store.forget(account) }
    #expect(try SSHKeychain().read(account).bytes == original.bytes)
    #expect(throws:Problem.self) { try store.read(account + "0") }
    try store.save(replacement,for:account)
    #expect(try store.read(account).bytes == replacement.bytes)
    try store.forget(account)
    #expect(throws:Problem.self) { try store.read(account) }
}

// Use the signed bundle as the actual askpass executable. Both the server
// and its host key are disposable. No access to login credentials is needed.
@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_SSH_TEST_NODE"] != nil))
@MainActor func sshLoginIntegration() async throws {
    let node = try #require(ProcessInfo.processInfo.environment["CAIRN_SSH_TEST_NODE"])
    let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let helper = root.appendingPathComponent("dist/Cairn.app/Contents/MacOS/Cairn")
    try #require(fm.isExecutableFile(atPath:helper.path))
    let sandbox = try Sandbox(); defer { sandbox.clean() }
    let server = Process(), input = Pipe(), output = Pipe()
    server.executableURL = URL(fileURLWithPath:node)
    server.arguments = [root.appendingPathComponent("Tests/Integration/password-server.cjs").path]
    server.standardInput = input
    server.standardOutput = output
    try server.run()
    defer {
        try? input.fileHandleForWriting.close()
        if server.isRunning { server.terminate() }
        server.waitUntilExit()
    }
    let secret = UUID().uuidString + " ' \" $ test "
    let password = try SSHPassword(Data(secret.utf8))
    try input.fileHandleForWriting.write(contentsOf:Data((secret + "\n").utf8))
    let greeting = String(decoding:output.fileHandleForReading.availableData,as:UTF8.self)
    let fields = greeting.split(separator:"\n")
    try #require(fields.count == 3)
    let port = try #require(Int(fields[0]))
    let address = try SSHAddress("sftp://tester@127.0.0.1:\(port)",authentication:.password)
    let hosts = sandbox.dir.appendingPathComponent("known_hosts")
    let options = ["-oGlobalKnownHostsFile=none","-oUserKnownHostsFile=\(hosts.path)"]
    func channel(_ value: SSHPassword) throws -> SSHAskPass {
        try #require(try SSHAskPass.prepare(address,password:value,helper:helper))
    }
    func open(_ channel: SSHAskPass) throws -> SFTPClient {
        let transport = try SSHTransport(executable:"/usr/bin/ssh",arguments:options + address.arguments,
                                         askpass:channel,interrupt:{})
        return try SFTPClient(transport:transport)
    }

    // Simulate askpass calls from the test process. Reject an unexpected
    // parent, password-change prompt, replay or cancellation.
    func response(_ channel: SSHAskPass, _ prompt: String = "tester@127.0.0.1's password: ") throws -> Data {
        let process = Process(), reply = Pipe()
        process.executableURL = helper
        process.environment = SSHAskPass.environment(channel)
        process.arguments = [prompt]
        process.standardOutput = reply
        try process.run()
        let bytes = reply.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return bytes
    }
    let foreign = try channel(password)
    foreign.start(sshPID:server.processIdentifier)
    #expect(try response(foreign).isEmpty)
    foreign.cancel()
    let once = try channel(password)
    once.start(sshPID:getpid())
    #expect(try response(once,"Enter new password: ").isEmpty)
    #expect(try response(once) == password.bytes)
    #expect(try response(once).isEmpty)
    let cancelled = try channel(password)
    cancelled.start(sshPID:getpid())
    cancelled.cancel()
    #expect(try response(cancelled).isEmpty)

    for key in fields.dropFirst() {
        let untrusted = try channel(password)
        do { _ = try open(untrusted); Issue.record("Accepted an unknown or changed host") }
        catch { #expect(error.localizedDescription == tr("ssh.hostKey")) }
        #expect(!untrusted.delivered)
        try Data("[127.0.0.1]:\(port) \(key)\n".utf8).write(to:hosts)
    }
    let rejected = try channel(SSHPassword(Data("invalid".utf8)))
    do { _ = try open(rejected); Issue.record("Accepted a wrong password") }
    catch { #expect(error.localizedDescription == tr("ssh.passwordDenied")) }
    #expect(rejected.delivered)

    let keyOnly = try SSHAddress("sftp://keyonly@127.0.0.1:\(port)",authentication:.password)
    let unsupported = try #require(try SSHAskPass.prepare(keyOnly,password:password,helper:helper))
    do {
        _ = try SFTPClient(transport:SSHTransport(executable:"/usr/bin/ssh",arguments:options + keyOnly.arguments,
                                                 askpass:unsupported,interrupt:{}))
        Issue.record("Accepted a password for a key-only account")
    } catch { #expect(error.localizedDescription == tr("ssh.passwordUnsupported")) }
    #expect(!unsupported.delivered)

    let browse = try open(channel(password))
    let transfer = try open(channel(password))
    try browse.checkFolder("/")
    #expect(try transfer.realPath(".") == "/")
    _ = NSApplication.shared
    let terminal = TerminalSession()
    defer { terminal.stop() }
    let interactive = try channel(password)
    terminal.launchSSH(try options + address.terminalArguments(in:"/"),channel:interactive)
    let view = try #require(terminal.view)
    try await waitForShell { terminal.exited }
    let transcript = String(decoding:view.getBufferAsData(),as:UTF8.self)
    #expect(interactive.delivered)
    #expect(transcript.contains("Cairn terminal connected"))
    #expect(!transcript.contains(secret))
    #expect(try browse.realPath("/") == "/")
}

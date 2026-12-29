import Foundation
import Testing
@testable import Cairn

@Test func sshPasswordAddresses() throws {
    let url = "sftp://Dev@BUILD.example/one"
    let a = try SSHAddress(url,authentication:.password)
    let b = try SSHAddress("ssh://Dev@build.example:22/two",authentication:.password)
    #expect(a.account == "Dev@build.example:22")
    #expect(a.authority == b.authority)
    #expect(try SSHAddress(url).authority != a.authority)
    #expect(try SSHAddress(a.urlString) == a)
    #expect(try SSHAddress("sftp://Dev@[0:0:0:0:0:0:0:1]:2222",authentication:.password).account == "Dev@[::1]:2222")
    for bad in ["sftp://host", "sftp://user:secret@host", "sftp://u@-host", "sftp://u@host:",
                "sftp+password://u:secret@host", "sftp+password://host", "sftp://u@host:0"] {
        #expect(throws:Problem.self) { try SSHAddress(bad,authentication:.password) }
    }
    let place = Place("/one",on:a.authority)
    #expect(place.isSSH && place.child("file").isSSH)
    let restored = try JSONDecoder().decode(Place.self,from:JSONEncoder().encode(place))
    #expect(restored == place)
    #expect(try SSHAddress(restored.id).authentication == .password)
    for args in [a.arguments,try a.terminalArguments(in:"/one")] {
        #expect(args.contains("-F") && args.contains("none"))
        for flag in ["BatchMode=no","StrictHostKeyChecking=yes","UpdateHostKeys=no","PubkeyAuthentication=no",
                     "PreferredAuthentications=password","PasswordAuthentication=yes","NumberOfPasswordPrompts=1",
                     "KbdInteractiveAuthentication=no","ForwardAgent=no","ControlPath=none"] {
            #expect(args.contains("-o" + flag))
        }
    }
}

@Test func sshPasswordBoundaries() throws {
    let key = try SSHAddress("sftp://dev@lab")
    let direct = try SSHAddress(key.urlString,authentication:.password)
    let secret = "sëcret $(ignored) ' \" 🔐 "
    let password = try SSHPassword(Data(secret.utf8))
    #expect(String(describing:password) == "<redacted>")
    #expect(password.bytes == Data(secret.utf8))
    for bad in ["", "a\r", "a\nb", "abc\0d", String(repeating:"é",count:512)] {
        #expect(throws:Problem.self) { try SSHPassword(Data(bad.utf8)) }
    }
    #expect(try SSHAskPass.prepare(key,password:password) == nil)
    #expect(SSHAskPass.environment(nil)["SSH_ASKPASS_REQUIRE"] == "never")
    #expect(throws:Problem.self) { try SSHAskPass.prepare(direct,password:nil) }
    let channel: SSHAskPass
    // The test only prepares and cancels this listener. It never executes a helper.
    if let path = ProcessInfo.processInfo.environment["CAIRN_TEST_SIGNED_HELPER"] {
        channel = try #require(try SSHAskPass.prepare(direct,password:password,helper:URL(fileURLWithPath:path)))
    } else {
        channel = try #require(try SSHAskPass.prepare(direct,password:password))
    }
    let env = SSHAskPass.environment(channel)
    #expect(env["SSH_ASKPASS_REQUIRE"] == "force")
    #expect(!env.values.contains { $0.contains(secret) })
    #expect(!direct.arguments.contains { $0.contains(secret) })
    let file = Place("/file",on:direct.authority)
    let item = Transfer(file,Place("/copy"))
    let record = TransferRecord(item:item,outcome:.failed,date:Date(),bytes:0)
    #expect(try !String(decoding:JSONEncoder().encode(record),as:UTF8.self).contains(secret))
    channel.cancel()
    #expect(!channel.delivered)
}

private final class TestCredentials: SSHCredentialStore, @unchecked Sendable {
    var entries = [String:SSHPassword]()
    var deny = false
    var reads = 0
    func read(_ account: String) throws -> SSHPassword {
        reads += 1
        guard !deny, let password = entries[account] else { throw Problem("Unavailable") }
        return password
    }
    func save(_ password: SSHPassword, for account: String) throws {
        guard !deny else { throw Problem("Unavailable") }
        entries[account] = password
    }
    func forget(_ account: String) { entries[account] = nil }
}

@Test func sshPasswordLifecycle() throws {
    let s = try Sandbox(); defer { s.clean() }
    let store = TestCredentials(), pool = SSHConnections()
    let address = try SSHAddress("sftp://dev@lab",authentication:.password)
    let old = try SSHPassword(Data("old value".utf8))
    let new = try SSHPassword(Data("new value".utf8))
    var attempts = 0
    func open(_ endpoint: String, _ password: SSHPassword) throws -> SFTPClient {
        attempts += 1
        #expect(endpoint == address.authority)
        guard password.bytes == new.bytes else { throw Problem("Rejected") }
        return try SFTPClient(transport:SSHTransport(executable:"/usr/libexec/sftp-server",
                                                     arguments:["-d",s.dir.path],interrupt:{}))
    }
    func login(_ method: SSHLogin, test: Bool = false) throws -> SSHConnections.LoginResult {
        try SSHConnections.authenticate(address,login:method,test:test,store:store,open:open)
    }
    let save = SSHLogin.entered(new,remember:true)
    pool.install(try login(save,test:true))
    #expect(store.entries.isEmpty && store.reads == 0)
    #expect(pool.password(for:address.authority) == nil)
    pool.install(try login(.entered(new,remember:false)))
    #expect(pool.password(for:address.authority)?.bytes == new.bytes)
    #expect(store.entries.isEmpty)
    try store.save(old,for:address.account)
    #expect(throws:Problem.self) { try login(.saved) }
    #expect(store.reads == 1 && attempts == 3)
    #expect(store.entries[address.account]?.bytes == old.bytes)
    #expect(pool.password(for:address.authority)?.bytes == new.bytes)
    let invalid = try SSHAddress(address.authority + s.dir.appendingPathComponent("missing").path)
    #expect(throws:(any Error).self) {
        try SSHConnections.authenticate(invalid,login:save,test:false,store:store,open:open)
    }
    #expect(store.entries[address.account]?.bytes == old.bytes)
    store.deny = true
    #expect(throws:Problem.self) { try login(.saved) }
    let failedSave = try login(save)
    #expect(failedSave.warning != nil)
    pool.install(failedSave)
    #expect(try pool.resolve(address) == failedSave.place)
    store.deny = false
    pool.install(try login(save))
    #expect(store.entries[address.account]?.bytes == new.bytes)
    pool.disconnect(address.authority)
    #expect(pool.password(for:address.authority) == nil)
    let reads = store.reads
    #expect(throws:Problem.self) { try pool.resolve(address) }
    #expect(store.reads == reads)
    pool.install(try login(.saved))
    store.forget(address.account)
    #expect(pool.password(for:address.authority)?.bytes == new.bytes)
    pool.closeAll()
    #expect(pool.password(for:address.authority) == nil)
}

@Test @MainActor func sshPasswordQueuedTransfer() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    manager.pauseQueue(true)
    let browser = Browser(manager:manager)
    let remote = try SSHAddress("sftp://user@site",authentication:.password).authority
    let item = Transfer(Place("/file",on:remote),Place("/copy"))
    manager.enqueue([item])
    #expect(browser.sessionRemotes.contains(remote))
    manager.cancel(item.id)
    #expect(!browser.sessionRemotes.contains(remote))
    #expect(throws:Problem.self) { try TerminalSession().startSSH(at:Place("/",on:remote)) }
}

import Foundation

// SFTP v3, the binary subsystem provided by OpenSSH. Remote paths are
// length-prefixed data throughout. They never become shell commands.
enum SFTPError: LocalizedError {
    case malformed, status(UInt32,String)
    var errorDescription: String? {
        switch self {
        case .malformed: return tr("ssh.protocol")
        case .status(let code,let message): return tr("ssh.status",["code":String(code),"message":message])
        }
    }
}

private func number<T: FixedWidthInteger>(_ value: T) -> Data {
    withUnsafeBytes(of:value.bigEndian) { Data($0) }
}
private func uint(_ n: UInt32) -> Data { number(n) }
private func field(_ data: Data) -> Data { uint(UInt32(data.count)) + data }
private func field(_ string: String) -> Data { field(Data(string.utf8)) }

struct SFTPReader {
    private let data: Data
    private var offset = 0
    init(_ data: Data) { self.data = data }
    var atEnd: Bool { offset == data.count }
    mutating func take(_ n: Int) throws -> Data {
        guard n >= 0, n <= data.count - offset else { throw SFTPError.malformed }
        defer { offset += n }
        return data.subdata(in:offset..<(offset+n))
    }
    mutating func byte() throws -> UInt8 { try take(1)[0] }
    mutating func int() throws -> UInt32 {
        try take(4).withUnsafeBytes { UInt32(bigEndian:$0.loadUnaligned(as:UInt32.self)) }
    }
    mutating func bytes() throws -> Data {
        let n = try int()
        return try take(Int(n))
    }
    mutating func string() throws -> String {
        guard let value = try String(data:bytes(),encoding:.utf8), !value.contains("\0") else { throw SFTPError.malformed }
        return value
    }
    mutating func attributes() throws -> SFTPAttributes {
        let flags = try int()
        guard flags & 0x7ffffff0 == 0 else { throw SFTPError.malformed }
        var attrs = SFTPAttributes()
        if flags & 1 != 0 {
            let size = try take(8).withUnsafeBytes { UInt64(bigEndian:$0.loadUnaligned(as:UInt64.self)) }
            guard size <= Int64.max else { throw SFTPError.malformed }
            attrs.size = Int64(size)
        }
        if flags & 2 != 0 { attrs.owner = try int(); attrs.group = try int() }
        if flags & 4 != 0 { attrs.mode = try int() }
        if flags & 8 != 0 { _ = try int(); attrs.modified = try int() }
        if flags & 0x80000000 != 0 {
            let count = try int()
            guard count <= 1024 else { throw SFTPError.malformed }
            for _ in 0..<count { _ = try bytes(); _ = try bytes() }
        }
        return attrs
    }
}

struct SFTPAttributes: Hashable, Sendable, Codable {
    var size: Int64?
    var owner: UInt32?
    var group: UInt32?
    var mode: UInt32?
    var modified: UInt32?
    var directory: Bool { (mode ?? 0) & 0xf000 == 0x4000 }
    var regular: Bool { (mode ?? 0) & 0xf000 == 0x8000 }
    var link: Bool { (mode ?? 0) & 0xf000 == 0xa000 }
    var permissions: String { mode.map { String(format:"%04o",$0 & 0o7777) } ?? "—" }
    var date: Date { modified.map { Date(timeIntervalSince1970:Double($0)) } ?? .distantPast }
}

final class SFTPClient {
    private let transport: SSHTransport
    private var serial: UInt32 = 0
    private var extensionsV1 = Set<String>()
    var supportsAtomicSave: Bool { extensionsV1.contains("posix-rename@openssh.com") }
    var live: Bool { transport.live }

    convenience init(_ authority: String, password: SSHPassword? = nil, control: TransferControl? = nil,
                     interrupt: @escaping () throws -> Void) throws {
        let address = try SSHAddress(authority)
        guard address.authority == authority else { throw Problem(tr("ssh.invalid")) }
        let askpass = try SSHAskPass.prepare(address,password:password)
        try self.init(transport:SSHTransport(executable:"/usr/bin/ssh",arguments:address.arguments,
                                              control:control,askpass:askpass,interrupt:interrupt))
    }

    init(transport: SSHTransport) throws {
        self.transport = transport
        try transport.send(field(Data([1]) + uint(3)))
        var reply = try packet()
        guard try reply.byte() == 2, try reply.int() == 3 else { throw SFTPError.malformed }
        try transport.checkLogin()
        while !reply.atEnd {
            let name = try reply.string()
            if try reply.bytes() == Data("1".utf8) { extensionsV1.insert(name) }
        }
    }

    private func packet() throws -> SFTPReader {
        var prefix = SFTPReader(try transport.read(4))
        return SFTPReader(try transport.read(Int(prefix.int())))
    }

    @discardableResult private func send(_ type: UInt8, _ body: Data) throws -> UInt32 {
        guard body.count <= 1_048_576 else { throw SFTPError.malformed }
        serial &+= 1
        try transport.send(field(Data([type]) + uint(serial) + body))
        return serial
    }

    private func receive(_ expected: UInt8) throws -> (UInt32,SFTPReader) {
        var p = try packet()
        let type = try p.byte(), id = try p.int()
        if type == 101 {
            let code = try p.int()
            if code != 0 { throw SFTPError.status(code,try p.string()) }
        }
        guard type == expected else { throw SFTPError.malformed }
        return (id,p)
    }

    @discardableResult private func request(_ type: UInt8, _ body: Data, reply: UInt8 = 101) throws -> SFTPReader {
        let id = try send(type,body)
        let (received,p) = try receive(reply)
        guard id == received else { throw SFTPError.malformed }
        return p
    }

    func realPath(_ path: String) throws -> String {
        var p = try request(16,field(path),reply:104)
        guard try p.int() == 1 else { throw SFTPError.malformed }
        let name = try p.string()
        guard name.hasPrefix("/") else { throw SFTPError.malformed }
        return name
    }

    func stat(_ path: String) throws -> SFTPAttributes? {
        do {
            var p = try request(7,field(path),reply:105)
            return try p.attributes()
        } catch SFTPError.status(2,_) { return nil }
    }

    func checkFolder(_ path: String) throws {
        var opened = try request(11,field(path),reply:102)
        try close(field(opened.bytes()))
    }

    func list(_ folder: Place, hidden: Bool, control: TransferControl? = nil) throws -> [Entry] {
        var opened = try request(11,field(folder.path),reply:102)
        let handle = try field(opened.bytes())
        defer { _ = try? close(handle) }
        var items = [Entry](), seen = Set<String>()
        while true {
            try control?.checkpoint()
            var p: SFTPReader
            do { p = try request(12,handle,reply:104) }
            catch SFTPError.status(1,_) { break }
            let count = try p.int()
            guard count > 0 && count <= 100_000 else { throw SFTPError.malformed }
            for _ in 0..<count {
                let name = try p.string()
                _ = try p.bytes() // Ignore human-readable longname.
                let a = try p.attributes()
                if name == "." || name == ".." || (!hidden && name.hasPrefix(".")) { continue }
                try Place.validate(name)
                guard seen.insert(name).inserted else { throw Problem(tr("error.duplicates")) }
                items.append(Entry(place:folder.child(name),folder:a.directory,size:a.size ?? 0,
                                   date:a.date,link:a.link,sshAttributes:a))
            }
        }
        return items
    }

    func mkdir(_ path: String) throws { try request(14,field(path) + uint(4) + uint(0o700)) }
    func rename(_ source: String, _ target: String) throws {
        guard try stat(target) == nil else { throw Problem(tr("error.exists",["name":target])) }
        // Standard v3 RENAME refuses replacement, unlike posix-rename@openssh.com.
        try request(18,field(source) + field(target))
    }
    func discard(_ path: String, directory: Bool) throws { try request(directory ? 15 : 13,field(path)) }
    func modified(_ date: UInt32, at path: String) throws {
        try request(9,field(path) + uint(8) + uint(date) + uint(date))
    }

    // Keep overwrite semantics separate from RENAME used by the transfer manager.
    // The editor alone can publish a replacement after checking its original.
    fileprivate func replaceForEdit(_ stage: String, _ path: String) throws {
        guard supportsAtomicSave else { throw Problem(tr("ssh.atomicRequired")) }
        try request(200,field("posix-rename@openssh.com") + field(stage) + field(path))
    }

    fileprivate func setMode(_ bits: UInt32, at path: String) throws {
        let changes = field(path) + uint(4) + uint(bits)
        if extensionsV1.contains("lsetstat@openssh.com") {
            try request(200,field("lsetstat@openssh.com") + changes)
        } else {
            // SFTP v3 has no no-follow flag. Callers must lstat immediately before SETSTAT.
            try request(9,changes)
        }
    }

    private func openFile(_ path: String, write: Bool, executable: Bool = false) throws -> Data {
        // WRITE | CREAT | EXCL, with owner-only permissions for new payloads.
        let flags = write ? uint(0x2a) + uint(4) + uint(executable ? 0o700 : 0o600) : uint(1) + uint(0)
        var p = try request(3,field(path) + flags,reply:102)
        return try field(p.bytes())
    }

    private func close(_ handle: Data) throws { try request(4,handle) }

    // Bound the outstanding data to eight 32 KiB requests. Accept out-of-order
    // responses and restart at the exact next offset after a short read.
    func download(_ path: String, size: Int64, from start: Int64 = 0, control: TransferControl, consume: (Data) throws -> Void) throws {
        guard start >= 0, start <= size else { throw SFTPError.malformed }
        let handle = try openFile(path,write:false)
        var offset = start
        while offset < size {
            try control.checkpoint()
            var requests = [UInt32:(Int64,Int)]()
            var next = offset
            while next < size && requests.count < 8 {
                let count = min(32768,Int(size-next))
                let id = try send(5,handle + number(UInt64(next)) + uint(UInt32(count)))
                requests[id] = (next,count)
                next += Int64(count)
            }
            var blocks = [Int64:Data]()
            while !requests.isEmpty {
                let (id,reply) = try receive(103)
                var p = reply
                let block = try p.bytes()
                guard let (position,count) = requests.removeValue(forKey:id), !block.isEmpty, block.count <= count else {
                    throw SFTPError.malformed
                }
                blocks[position] = block
            }
            while let block = blocks.removeValue(forKey:offset) {
                try control.pace(block.count)
                try consume(block)
                offset += Int64(block.count)
            }
        }
        try close(handle)
    }

    func upload(_ path: String, size: Int64, executable: Bool, resumeAt: Int64? = nil, control: TransferControl,
                created: () -> Void, progress: @escaping (Int) -> Void,
                produce: (_ consume: (Data) throws -> Void) throws -> Void) throws {
        let handle: Data
        if let position = resumeAt {
            // WRITE only. Neither create nor truncate an interrupted stage.
            guard position >= 0, position <= size else { throw Problem(tr("resume.invalid")) }
            var p = try request(3,field(path) + uint(2) + uint(0),reply:102)
            handle = try field(p.bytes())
            var reply = try request(8,handle,reply:105)
            let live = try reply.attributes()
            guard live.regular, live.size == position else {
                try? close(handle)
                throw Problem(tr("resume.invalid"))
            }
        } else {
            handle = try openFile(path,write:true,executable:executable)
            created()
        }
        var offset = resumeAt ?? 0
        var pending = [UInt32:Int]()
        func acknowledge() throws {
            var reply = try packet()
            guard try reply.byte() == 101, let count = try pending.removeValue(forKey:reply.int()) else {
                throw SFTPError.malformed
            }
            let status = try reply.int()
            guard status == 0 else { throw SFTPError.status(status,try reply.string()) }
            progress(count)
        }
        do {
            try produce { block in
                try control.checkpoint()
                guard !block.isEmpty, block.count <= 32768, Int64(block.count) <= size-offset else {
                    throw Problem(tr("error.changed",["name":path]))
                }
                let id = try send(6,handle + number(UInt64(offset)) + field(block))
                pending[id] = block.count
                offset += Int64(block.count)
                if pending.count == 8 { try acknowledge() }
            }
            while !pending.isEmpty { try acknowledge() }
        } catch {
            // Keep the channel aligned for CLOSE and removal of the staged
            // files when the source fails or cancellation interrupts a batch.
            while !pending.isEmpty {
                do { try acknowledge() }
                catch SFTPError.status { continue }
                catch { break }
            }
            try? close(handle)
            throw error
        }
        try close(handle)
        guard offset == size else { throw Problem(tr("error.changed",["name":path])) }
    }
}

// The editor holds its snapshot in memory. A file can change without changing
// its length or its one-second SFTP modification time, so compare bytes too.
struct SSHDocument: Equatable, Sendable {
    static let limit = 4_194_304
    let place: Place
    let attributes: SFTPAttributes
    let bytes: Data
}

extension SFTPClient {
    func document(_ file: Place) throws -> SSHDocument {
        guard supportsAtomicSave else { throw Problem(tr("ssh.atomicRequired")) }
        guard file.isSSH, let attrs = try stat(file.path), attrs.regular,
              let size = attrs.size, (0...Int64(SSHDocument.limit)).contains(size) else {
            throw Problem(tr("error.editSize"))
        }
        guard let mode = attrs.mode, mode & 0o7000 == 0 else { throw Problem(tr("ssh.editMode")) }
        var bytes = Data()
        try download(file.path,size:size,control:TransferControl()) { bytes.append($0) }
        guard bytes.count == size, try stat(file.path) == attrs else { throw Problem(tr("error.editChanged")) }
        guard !bytes.contains(0), String(data:bytes,encoding:.utf8) != nil else { throw Problem(tr("error.encoding")) }
        return SSHDocument(place:file,attributes:attrs,bytes:bytes)
    }

    func save(_ bytes: Data, replacing original: SSHDocument) throws {
        guard supportsAtomicSave else { throw Problem(tr("ssh.atomicRequired")) }
        guard bytes.count <= SSHDocument.limit else { throw Problem(tr("error.editSize")) }
        guard !bytes.contains(0), String(data:bytes,encoding:.utf8) != nil else { throw Problem(tr("error.encoding")) }
        let file = original.place, attrs = original.attributes
        guard file.isSSH, attrs.regular, let mode = attrs.mode, mode & 0o7000 == 0,
              try stat(file.path) == attrs else { throw Problem(tr("error.editChanged")) }
        if bytes == original.bytes { return }
        let stage = file.parent.child(".cairn-edit-" + UUID().uuidString)
        var created = false
        defer { if created { try? discard(stage.path,directory:false) } }
        try upload(stage.path,size:Int64(bytes.count),executable:false,control:TransferControl(),
                   created:{ created = true },progress:{ _ in }) { write in
            for i in stride(from:0,to:bytes.count,by:32768) {
                try write(bytes.subdata(in:i..<min(i+32768,bytes.count)))
            }
        }
        guard let staged = try stat(stage.path), staged.regular, staged.size == Int64(bytes.count),
              staged.owner == attrs.owner, staged.group == attrs.group else { throw Problem(tr("ssh.editMode")) }
        // Confirm the payload while the staging file is still private.
        guard try document(stage).bytes == bytes else { throw Problem(tr("transfer.mismatch",["name":file.title])) }
        guard try document(file) == original else { throw Problem(tr("error.editChanged")) }
        if staged.mode != mode { try changePermissions(mode & 0o777,at:stage,expected:staged) }
        guard try stat(file.path) == attrs else { throw Problem(tr("error.editChanged")) }
        try replaceForEdit(stage.path,file.path)
        created = false
    }

    func changePermissions(_ bits: UInt32, at file: Place, expected: SFTPAttributes) throws {
        guard file.isSSH, file.path != "/", bits <= 0o777, expected.regular || expected.directory,
              let mode = expected.mode, let current = try stat(file.path), current == expected else {
            throw Problem(tr("ssh.modeChanged"))
        }
        let desired = (mode & 0o7000) | bits
        if mode & 0o7777 == desired { return }
        try setMode(desired,at:file.path)
        guard let after = try stat(file.path), after.mode == ((mode & ~UInt32(0o777)) | bits),
              after.owner == expected.owner, after.group == expected.group else {
            throw Problem(tr("ssh.modeUnconfirmed"))
        }
    }
}

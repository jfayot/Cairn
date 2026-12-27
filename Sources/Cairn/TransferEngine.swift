import Foundation
import CryptoKit
import Darwin

struct Transfer: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let source: Place
    let destination: Place
    let moving: Bool
    let verify: Bool

    init(_ source: Place, _ destination: Place, moving: Bool = false, verify: Bool = false) {
        id = UUID()
        self.source = source
        self.destination = destination
        self.moving = moving
        self.verify = verify && !moving && source.remote == nil && destination.remote == nil
    }

    func involves(_ matches: (Place) -> Bool) -> Bool { matches(source) || matches(destination) }
}

struct TransferProgress: Equatable, Sendable {
    enum Phase { case preparing, copying, verifying, moving }
    var phase = Phase.preparing
    var bytes: Int64 = 0
    var total: Int64 = 0
    var fraction: Double? { total > 0 ? min(1,Double(bytes) / Double(total)) : nil }
}

// The worker owns a dedicated dispatch queue. Never block a cooperative Swift task
// or the main actor while a copyfile callback waits for Resume.
final class TransferControl: @unchecked Sendable {
    private let condition = NSCondition()
    private var paused = false
    private var cancelled = false
    private var process: Process?
    private var suspended = false
    private var progress = TransferProgress()

    var snapshot: TransferProgress { condition.withLock { progress } }

    func update(_ value: TransferProgress) {
        condition.withLock { progress = value }
    }

    func pause(_ value: Bool) {
        condition.withLock {
            guard !cancelled, paused != value else { return }
            paused = value
            if value { suspended = process?.suspend() == true }
            else {
                if suspended { _ = process?.resume(); suspended = false }
                condition.broadcast()
            }
        }
    }

    func cancel() {
        condition.withLock {
            cancelled = true
            if suspended { _ = process?.resume(); suspended = false }
            if let process, process.isRunning { process.terminate() }
            condition.broadcast()
        }
    }

    func attach(_ child: Process?) {
        condition.withLock {
            process = child
            suspended = false
            guard let child, child.isRunning else { return }
            if cancelled { child.terminate() }
            else if paused { suspended = child.suspend() }
        }
    }

    func checkpoint() throws {
        condition.lock()
        defer { condition.unlock() }
        while paused && !cancelled { condition.wait() }
        if cancelled { throw CancellationError() }
    }
}

enum TransferEngine {
    typealias Worker = @Sendable (Transfer,TransferControl) throws -> Void

    static func run(_ item: Transfer, _ control: TransferControl) throws {
        try control.checkpoint()
        let source = item.source, destination = item.destination
        guard !source.contains(destination) else { throw Problem(tr("error.destination")) }
        guard !item.moving || source.remote == destination.remote else { throw Problem(tr("error.crossMove")) }
        guard try !Storage.exists(destination, control:control) else {
            throw Problem(tr("error.exists",["name":destination.title]))
        }
        try control.checkpoint()
        guard let to = destination.url else {
            try remote(source,destination,moving:item.moving,control:control)
            return
        }
        if item.moving, let from = source.url {
            control.update(.init(phase:.moving))
            try publish(from,to)
            return
        }

        let parent = to.deletingLastPathComponent()
        let total: Int64
        if let from = source.url {
            total = try size(from,control)
        } else {
            struct Size: Decodable { let bytes: Int64 }
            let data = try Tool.cloud("size",[source.id],flags:["--json"],control:control)
            total = try JSONDecoder().decode(Size.self,from:data).bytes
        }
        let capacity = try? parent.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity
        try checkSpace(total,available:capacity.map { Int64($0) })
        try control.checkpoint()

        try stage(to,control) { payload in
            control.update(.init(phase:.copying,total:total))
            if let from = source.url {
                try LocalCopy(control:control,total:total).copy(from,payload)
                if item.verify {
                    control.update(.init(phase:.verifying,bytes:total,total:total))
                    try verify(from,payload,control)
                }
            } else {
                try remote(source,Place(payload.path),moving:false,control:control)
            }
            control.update(.init(phase: item.verify ? .verifying : .copying, bytes:total,total:total))
        }
    }

    static func stage(_ to: URL, _ control: TransferControl, copy: (URL) throws -> Void) throws {
        let parent = to.deletingLastPathComponent()
        // Publish only a complete, verified payload. Never remove a user destination,
        // even if another program creates it while the transfer is running.
        let stage = parent.appendingPathComponent(".cairn-transfer-" + UUID().uuidString)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:stage) }
        let payload = stage.appendingPathComponent("payload")
        try copy(payload)
        try control.checkpoint()
        try publish(payload,to)
    }

    static func checkSpace(_ bytes: Int64, available: Int64?) throws {
        if let available, bytes > available {
            throw Problem(tr("transfer.space",["required":formatBytes(bytes),"free":formatBytes(available)]))
        }
    }

    private static func publish(_ from: URL, _ to: URL) throws {
        guard renamex_np(from.path,to.path,UInt32(RENAME_EXCL)) != 0 else { return }
        let code = errno
        if code == EEXIST { throw Problem(tr("error.exists",["name":to.lastPathComponent])) }
        if code == EXDEV { throw Problem(tr("error.crossMove")) }
        throw NSError(domain:NSPOSIXErrorDomain,code:Int(code),userInfo:[NSFilePathErrorKey:to.path])
    }

    private static func remote(_ from: Place, _ to: Place, moving: Bool, control: TransferControl) throws {
        control.update(.init(phase:moving ? .moving : .copying,total:control.snapshot.total))
        _ = try Tool.cloud(moving ? "moveto" : "copyto",[from.id,to.id],
                           flags:["--immutable","--create-empty-src-dirs","--use-json-log",
                                  "--stats=500ms","--stats-log-level=NOTICE"],control:control,stats:true)
    }

    // Include hidden files and package contents, but never descend through a symlink.
    private static func size(_ url: URL, _ control: TransferControl) throws -> Int64 {
        try control.checkpoint()
        let attrs = try fm.attributesOfItem(atPath:url.path)
        switch attrs[.type] as? FileAttributeType {
        case .typeSymbolicLink: return 0
        case .typeRegular: return (attrs[.size] as? NSNumber)?.int64Value ?? 0
        case .typeDirectory:
            var bytes: Int64 = 0
            for child in try fm.contentsOfDirectory(at:url,includingPropertiesForKeys:nil) {
                bytes += try size(child,control)
            }
            return bytes
        default: throw Problem(tr("transfer.unsupported",["name":url.lastPathComponent]))
        }
    }

    static func verify(_ source: URL, _ copy: URL, _ control: TransferControl) throws {
        try control.checkpoint()
        let mismatch = Problem(tr("transfer.mismatch",["name":source.lastPathComponent]))
        let type = try fm.attributesOfItem(atPath:source.path)[.type] as? FileAttributeType
        guard try fm.attributesOfItem(atPath:copy.path)[.type] as? FileAttributeType == type else { throw mismatch }
        switch type {
        case .typeRegular:
            guard try digest(source,control) == digest(copy,control) else { throw mismatch }
        case .typeSymbolicLink:
            guard try fm.destinationOfSymbolicLink(atPath:source.path) == fm.destinationOfSymbolicLink(atPath:copy.path) else { throw mismatch }
        case .typeDirectory:
            let names = try fm.contentsOfDirectory(atPath:source.path)
            guard try names.sorted() == fm.contentsOfDirectory(atPath:copy.path).sorted() else { throw mismatch }
            for name in names {
                try verify(source.appendingPathComponent(name),copy.appendingPathComponent(name),control)
            }
        default: throw mismatch
        }
    }

    private static func digest(_ url: URL, _ control: TransferControl) throws -> SHA256.Digest {
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            try control.checkpoint()
            guard let data = try handle.read(upToCount:1_048_576), !data.isEmpty else { break }
            hash.update(data:data)
        }
        return hash.finalize()
    }
}

// Darwin copies metadata and resource forks along with the data. A recursive copy
// gets a fresh state (and byte counter) for each file.
private final class LocalCopy {
    let control: TransferControl
    let total: Int64
    var completed: Int64 = 0
    var current: Int64 = 0
    var failure: Int32?

    init(control: TransferControl, total: Int64) { self.control = control; self.total = total }

    func copy(_ source: URL, _ target: URL) throws {
        guard let state = copyfile_state_alloc() else { throw POSIXError(.ENOMEM) }
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what,stage,state,path,_,context in
            guard let context else { return COPYFILE_QUIT }
            let worker = Unmanaged<LocalCopy>.fromOpaque(context).takeUnretainedValue()
            if stage == COPYFILE_ERR {
                if worker.failure == nil { worker.failure = errno }
                return COPYFILE_QUIT
            }
            do { try worker.control.checkpoint() } catch { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
                var count: off_t = 0
                if copyfile_state_get(state,UInt32(COPYFILE_STATE_COPIED),&count) == 0 { worker.current = count }
            } else if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH {
                // A clone has no data callbacks.
                if worker.current == 0, let path {
                    var info = stat()
                    if lstat(path,&info) == 0 && (info.st_mode & S_IFMT) == S_IFREG { worker.current = info.st_size }
                }
                worker.completed += worker.current
                worker.current = 0
            } else { return COPYFILE_CONTINUE }
            worker.control.update(.init(phase:.copying,bytes:worker.completed + worker.current,total:worker.total))
            return COPYFILE_CONTINUE
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard copyfile_state_set(state,UInt32(COPYFILE_STATE_STATUS_CTX),context) == 0,
              copyfile_state_set(state,UInt32(COPYFILE_STATE_STATUS_CB),unsafeBitCast(callback,to:UnsafeRawPointer.self)) == 0
        else { throw POSIXError(.EINVAL) }
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_NOFOLLOW | COPYFILE_CLONE | COPYFILE_EXCL)
        let result = copyfile(source.path,target.path,state,flags)
        let code = failure ?? errno
        try control.checkpoint()
        if result != 0 || failure != nil {
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(code == 0 ? EIO : code),userInfo:[NSFilePathErrorKey:source.path])
        }
    }
}

// JSON records can span reads. Keep only the latest diagnostic, never the full log.
struct RemoteStatistics {
    private struct Line: Decodable {
        struct Stats: Decodable { let bytes: Int64; let totalBytes: Int64 }
        let stats: Stats?
        let level: String?
        let msg: String?
    }
    private var buffer = Data()
    private(set) var error: String?

    mutating func consume(_ data: Data, control: TransferControl?) {
        buffer.append(data)
        while let end = buffer.firstIndex(of:10) {
            let line = buffer[..<end]
            defer { buffer.removeSubrange(...end) }
            guard !line.isEmpty else { continue }
            guard let record = try? JSONDecoder().decode(Line.self,from:line) else {
                error = String(decoding:line.suffix(1200),as:UTF8.self)
                continue
            }
            if let stats = record.stats, let control {
                let old = control.snapshot
                control.update(.init(phase:old.phase,bytes:max(0,stats.bytes),total:max(old.total,stats.totalBytes)))
            } else if record.level == "error" || record.level == "fatal" {
                error = record.msg.map { String($0.suffix(1200)) }
            }
        }
        if buffer.count > 1_048_576 { buffer.removeAll() }
    }
}

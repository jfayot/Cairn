import Foundation
import CryptoKit
import Darwin

// The same bounded reader is used for restart validation and folder comparison.
enum FileBlocks {
    static func read(_ file: Place, client: SFTPClient?, from start: Int64 = 0, to end: Int64,
                     control: TransferControl, paced: Bool = false, consume: (Data) throws -> Void) throws {
        guard start >= 0, start <= end else { throw SFTPError.malformed }
        try control.checkpoint()
        if let client {
            try client.download(file.path,size:end,from:start,control:control,consume:consume)
            return
        }
        guard file.remote == nil else { throw Problem(tr("sync.unsupported")) }
        let fd = open(file.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd,&st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size >= end else {
            throw Problem(tr("error.changed",["name":file.title]))
        }
        try handle.seek(toOffset:UInt64(start))
        var remaining = end - start
        while remaining > 0 {
            try Task.checkCancellation()
            try control.checkpoint()
            guard let block = try handle.read(upToCount:min(Int(remaining),paced ? 32768 : 262144)), !block.isEmpty else {
                throw Problem(tr("error.changed",["name":file.title]))
            }
            if paced { try control.pace(block.count) }
            try consume(block)
            remaining -= Int64(block.count)
        }
    }

    static func hash(_ file: Place, client: SFTPClient?, from start: Int64 = 0, to end: Int64,
                     control: TransferControl) throws -> SHA256 {
        var hash = SHA256()
        try read(file,client:client,from:start,to:end,control:control) { hash.update(data:$0) }
        return hash
    }
}

// Only a queue-owned single regular file may have a restart point. The stage
// name is derived from a UUID, never an arbitrary path read from history.
struct SSHPartial: Codable, Equatable, Sendable {
    let id: UUID
    let source: Place
    let destination: Place
    let info: SFTPAttributes
    let streamed: Int64
    let digest: Data
    var stage: Place { destination.parent.child(".cairn-transfer-" + id.uuidString) }

    private func validate(input: SFTPClient?, output: SFTPClient?, control: TransferControl) throws -> (Int64,SHA256) {
        let invalid = Problem(tr("resume.invalid"))
        let actual = try SFTPTransfer.attributes(stage,output)
        guard actual.regular, let length = actual.size, length > 0, length <= streamed,
              streamed <= (info.size ?? -1) else { throw invalid }
        let prefix = try FileBlocks.hash(stage,client:output,to:length,control:control)
        if let input, output == nil {
            // Validate every local byte. Check distant samples of the unchanged
            // remote source without downloading the whole prefix a second time.
            guard length == streamed, Data(prefix.finalize()) == digest else { throw invalid }
            let width = min(length,Int64(32768))
            for start in Set([0,(length-width)/2,length-width]) {
                let remote = try FileBlocks.hash(source,client:input,from:start,to:start+width,control:control)
                let local = try FileBlocks.hash(stage,client:nil,from:start,to:start+width,control:control)
                guard remote.finalize() == local.finalize() else { throw invalid }
            }
        } else {
            // A lost WRITE acknowledgement may leave more bytes on the server
            // than Activity saw. Trust only the verified length actually present.
            var origin = try FileBlocks.hash(source,client:input,to:length,control:control)
            guard origin.finalize() == prefix.finalize() else { throw invalid }
            try FileBlocks.read(source,client:input,from:length,to:streamed,control:control) { origin.update(data:$0) }
            guard Data(origin.finalize()) == digest else { throw invalid }
        }
        guard try SFTPTransfer.attributes(stage,output) == actual else { throw invalid }
        return (length,prefix)
    }

    func discard() throws {
        if let endpoint = stage.remote {
            guard stage.isSSH else { throw Problem(tr("resume.invalid")) }
            try SSHConnections.shared.use(endpoint,readOnly:false) { client in
                guard let attrs = try client.stat(stage.path) else { return }
                guard attrs.regular, let size = attrs.size, size <= streamed else { throw Problem(tr("resume.invalid")) }
                try client.discard(stage.path,directory:false)
            }
        } else {
            guard try Storage.exists(stage) else { return }
            let attrs = try SFTPTransfer.attributes(stage,nil)
            guard attrs.regular, attrs.size == streamed else { throw Problem(tr("resume.invalid")) }
            guard unlink(stage.path) == 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
        }
    }

    static func copy(_ item: Transfer, info: SFTPAttributes, input: SFTPClient?, output: SFTPClient?,
                     control: TransferControl) throws {
        let source = item.source, target = item.destination
        let invalid = Problem(tr("resume.invalid"))
        guard info.regular, let size = info.size, size >= 0 else { throw invalid }
        let id = item.partial?.id ?? UUID()
        let stage = target.parent.child(".cairn-transfer-" + id.uuidString)
        var offset: Int64 = 0
        var hash = SHA256()
        if let point = item.partial {
            guard point.source == source, point.destination == target, point.info == info else { throw invalid }
            (offset,hash) = try point.validate(input:input,output:output,control:control)
        }
        if let parent = target.parent.url {
            let space = try? parent.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity
            try TransferEngine.checkSpace(size-offset,available:space.map { Int64($0) })
        }
        var owned = item.partial != nil
        var streamed = offset, acknowledged = offset
        control.update(.init(phase:.copying,bytes:offset,total:size))
        func progress(_ n: Int) {
            acknowledged += Int64(n)
            control.update(.init(phase:.copying,bytes:acknowledged,total:size))
        }
        func remember(_ block: Data) {
            hash.update(data:block)
            streamed += Int64(block.count)
        }
        do {
            try control.checkpoint()
            if let output {
                try output.upload(stage.path,size:size,executable:false,resumeAt:item.partial == nil ? nil : offset,
                                  control:control,created:{ owned = true },progress:progress) { write in
                    try FileBlocks.read(source,client:input,from:offset,to:size,control:control,paced:true) { block in
                        remember(block)
                        try write(block)
                    }
                }
            } else {
                let flags = O_WRONLY | O_NOFOLLOW | O_NONBLOCK | (owned ? O_APPEND : O_CREAT | O_EXCL)
                let fd = open(stage.path,flags,0o600)
                guard fd >= 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
                let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
                defer { try? handle.close() }
                var st = stat()
                guard fstat(fd,&st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, st.st_size == offset else {
                    throw invalid
                }
                owned = true
                try FileBlocks.read(source,client:input,from:offset,to:size,control:control) { block in
                    try control.checkpoint()
                    try handle.write(contentsOf:block)
                    remember(block)
                    progress(block.count)
                }
                try handle.synchronize()
            }
            try control.checkpoint()
            guard streamed == size, try SFTPTransfer.attributes(source,input) == info else {
                throw Problem(tr("error.changed",["name":source.title]))
            }
            let staged = try SFTPTransfer.attributes(stage,output)
            guard staged.regular, staged.size == size else { throw invalid }
            if let date = info.modified {
                if let output {
                    do { try output.modified(date,at:stage.path) }
                    catch SFTPError.status(8,_) {}
                    catch SFTPError.status(3,_) {}
                } else { try fm.setAttributes([.modificationDate:info.date],ofItemAtPath:stage.path) }
            }
            var permissions = info
            if !control.preserveMode { permissions.mode = (info.mode ?? 0) & 0o100 == 0 ? 0o600 : 0o700 }
            if control.preserveMode || (permissions.mode == 0o700) {
                try SFTPTransfer.setPermissions(permissions,at:stage,client:output)
            }
            try control.checkpoint()
            if let output { try output.rename(stage.path,target.path) }
            else if let from = stage.url, let to = target.url { try TransferEngine.publish(from,to) }
            else { throw invalid }
            control.retain(nil)
        } catch {
            if owned && streamed > 0 {
                control.retain(SSHPartial(id:id,source:source,destination:target,info:info,
                                          streamed:streamed,digest:Data(hash.finalize())))
            } else if owned {
                if let output { try? output.discard(stage.path,directory:false) }
                else { _ = unlink(stage.path) }
            }
            throw error
        }
    }
}

import Foundation
import Darwin

// The same traversal streams local → SSH, SSH → local and SSH → SSH. File
// bytes never need a full in-memory buffer or an intermediate local copy.
enum SFTPTransfer {
    private struct Node {
        let source: Place
        let relative: String
        let info: SFTPAttributes
    }

    static func attributes(_ file: Place, _ client: SFTPClient?) throws -> SFTPAttributes {
        if let client {
            guard let attrs = try client.stat(file.path) else { throw Problem(tr("error.changed",["name":file.title])) }
            return attrs
        }
        var st = stat()
        guard lstat(file.path,&st) == 0 else {
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno),userInfo:[NSFilePathErrorKey:file.path])
        }
        return SFTPAttributes(size:st.st_size,mode:UInt32(st.st_mode),modified:UInt32(clamping:st.st_mtimespec.tv_sec))
    }

    static func setPermissions(_ mode: UInt32, at file: Place, client: SFTPClient?) throws {
        let bits = mode & 0o777
        if let client {
            let current = try attributes(file,client)
            try client.changePermissions(bits,at:file,expected:current)
        } else {
            try fm.setAttributes([.posixPermissions:Int(bits)],ofItemAtPath:file.path)
        }
    }

    static func run(_ item: Transfer, _ control: TransferControl,
                    connect: ((String) throws -> SFTPClient)? = nil) throws {
        func openSession(_ authority: String) throws -> SFTPClient {
            if let connect { return try connect(authority) }
            return try SFTPClient(authority,password:SSHConnections.shared.password(for:authority),control:control) {
                try Task.checkCancellation()
            }
        }
        var item = item
        let source = item.source
        var target = item.destination
        guard (source.remote == nil || source.isSSH), (target.remote == nil || target.isSSH) else {
            throw Problem(tr("ssh.mixed"))
        }
        let samePathCopy = control.batch != nil && !item.moving && source == target
        guard samePathCopy || !source.contains(target), source.path != "/", target.path != "/" else {
            throw Problem(tr("error.destination"))
        }
        try control.checkpoint()
        let input = try source.remote.map(openSession)
        let output = try target.remote.map { authority in
            if item.moving, authority == source.remote, let input { return input }
            return try openSession(authority)
        }
        func exists(_ place: Place) throws -> Bool {
            if let output { return try output.stat(place.path) != nil }
            return try Storage.exists(place)
        }
        if try exists(target) {
            _ = try control.resolve(&item,directory:attributes(source,input).directory,exists:exists)
            target = item.destination
        }
        guard source != target else { throw Problem(tr("error.destination")) }
        try control.checkpoint()
        if item.moving {
            guard let output, source.remote == target.remote else { throw Problem(tr("error.crossMove")) }
            control.update(.init(phase:.moving))
            try output.rename(source.path,target.path)
            return
        }

        let rootInfo = try attributes(source,input)
        if item.partial != nil || (control.canResume && rootInfo.regular) {
            try SSHPartial.copy(item,info:rootInfo,input:input,output:output,control:control)
            return
        }

        // Snapshot names before creating the stage. Never follow symbolic links
        // or copy devices into a local file, even inside a selected directory.
        var plan = [Node]()
        var total: Int64 = 0
        func visit(_ file: Place, relative: String, known: SFTPAttributes? = nil, depth: Int = 0) throws {
            try control.checkpoint()
            guard depth <= 256 else { throw Problem(tr("error.destination")) }
            let info = try known ?? attributes(file,input)
            guard info.directory || info.regular else { throw Problem(tr("ssh.special",["name":file.title])) }
            plan.append(Node(source:file,relative:relative,info:info))
            if info.regular {
                guard let size = info.size, size >= 0, size <= Int64.max-total else { throw SFTPError.malformed }
                total += size
                return
            }
            let prefix = relative.isEmpty ? "" : relative + "/"
            if let input {
                for child in try input.list(file,hidden:true,control:control) {
                    try visit(child.place,relative:prefix + child.name,known:child.sshAttributes,depth:depth+1)
                }
            } else {
                for name in try fm.contentsOfDirectory(atPath:file.path) {
                    try Place.validate(name)
                    try visit(file.child(name),relative:prefix + name,depth:depth+1)
                }
            }
        }
        try visit(source,relative:"",known:rootInfo)
        control.update(.init(phase:.copying,total:total))
        var bytes: Int64 = 0
        func progress(_ count: Int) {
            bytes += Int64(count)
            control.update(.init(phase:.copying,bytes:bytes,total:total))
        }

        var created = [(String,Bool)]()
        var restricted = [Place]()
        func restoreDirectoryAccess() {
            // Permissions were applied children first. Reopen parents first so
            // cleanup can reach every staged child, even after a late collision.
            for folder in restricted.reversed() {
                if let output {
                    guard output.live else { break }
                    guard let current = try? output.stat(folder.path), current.directory else { continue }
                    try? output.changePermissions(0o700,at:folder,expected:current)
                } else {
                    _ = fchmodat(AT_FDCWD,folder.path,0o700,AT_SYMLINK_NOFOLLOW)
                }
            }
        }

        func populate(_ root: Place) throws {
            for node in plan {
                try control.checkpoint()
                let dest = node.relative.isEmpty ? root : root.child(node.relative)
                let current = try attributes(node.source,input)
                guard current.directory == node.info.directory, current.regular == node.info.regular,
                      current.directory || (current.size == node.info.size && current.modified == node.info.modified) else {
                    throw Problem(tr("error.changed",["name":node.source.title]))
                }
                if node.info.directory {
                    if let output {
                        try output.mkdir(dest.path)
                        created.append((dest.path,true))
                    } else {
                        try fm.createDirectory(atPath:dest.path,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                    }
                    continue
                }
                let size = node.info.size ?? 0
                let exec = (node.info.mode ?? 0) & 0o100 != 0
                func produce(_ consume: (Data) throws -> Void) throws {
                    if let input {
                        try input.download(node.source.path,size:size,control:control,consume:consume)
                    } else {
                        let fd = open(node.source.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                        guard fd >= 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
                        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
                        defer { try? handle.close() }
                        var st = stat()
                        guard fstat(fd,&st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size == size else {
                            throw Problem(tr("error.changed",["name":node.source.title]))
                        }
                        while let block = try handle.read(upToCount:32768), !block.isEmpty {
                            try control.pace(block.count)
                            try consume(block)
                        }
                    }
                }
                if let output {
                    try output.upload(dest.path,size:size,executable:exec,control:control,
                                      created:{ created.append((dest.path,false)) },progress:progress,produce:produce)
                    if let modified = node.info.modified {
                        do { try output.modified(modified,at:dest.path) }
                        catch SFTPError.status(8,_) { /* SETSTAT unsupported. */ }
                        catch SFTPError.status(3,_) { /* Server controls timestamps. */ }
                    }
                } else {
                    let fd = open(dest.path,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,exec ? 0o700 : 0o600)
                    guard fd >= 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
                    let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
                    try produce { data in
                        try control.checkpoint()
                        try handle.write(contentsOf:data)
                        progress(data.count)
                    }
                    try handle.close()
                    if node.info.modified != nil { try fm.setAttributes([.modificationDate:node.info.date],ofItemAtPath:dest.path) }
                }
                let after = try attributes(node.source,input)
                guard after.regular, after.size == size, after.modified == node.info.modified else {
                    throw Problem(tr("error.changed",["name":node.source.title]))
                }
            }
            if control.preserveMode {
                // Apply restrictive directory permissions after filling their children.
                for node in plan.reversed() {
                    try control.checkpoint()
                    // A chmod need not change the source's size or modification time.
                    guard let mode = node.info.mode, try attributes(node.source,input).mode == mode else {
                        throw Problem(tr("error.changed",["name":node.source.title]))
                    }
                    let dest = node.relative.isEmpty ? root : root.child(node.relative)
                    if node.info.directory && mode & 0o700 != 0o700 { restricted.append(dest) }
                    try setPermissions(mode,at:dest,client:output)
                }
            }
        }

        if let to = target.url {
            let capacity = try? to.deletingLastPathComponent().resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity
            try TransferEngine.checkSpace(total,available:capacity.map { Int64($0) })
            try TransferEngine.stage(to,control,onFailure:restoreDirectoryAccess) { try populate(Place($0.path)) }
        } else if let output {
            let stage = target.parent.child(".cairn-transfer-" + UUID().uuidString)
            do {
                try populate(stage)
                try control.checkpoint()
                try output.rename(stage.path,target.path)
            } catch {
                // Remove only entries successfully created by this attempt. A
                // disconnected server may retain a hidden staging path.
                restoreDirectoryAccess()
                for (path,directory) in created.reversed() {
                    do { try output.discard(path,directory:directory) }
                    catch SFTPError.status { continue }
                    catch { break }
                }
                throw error
            }
        }
    }
}

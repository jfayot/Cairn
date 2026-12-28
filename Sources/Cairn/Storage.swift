import Foundation
import os
import UniformTypeIdentifiers

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct MountedVolume: Identifiable {
    enum Kind { case fixed, removable, network }
    let url: URL
    let name: String
    let kind: Kind
    let mountID: NSObject?
    var id: URL { url }
    var canUnmount: Bool { kind != .fixed && mountID != nil }
    var actionTitle: String {
        kind == .network ? tr("sidebar.disconnect",["name":name]) : tr("sidebar.unmount",["name":name])
    }
    func contains(_ place: Place) -> Bool {
        let root = Place(url.path)
        // Avoid synchronous file system queries against an unreachable server on the main thread.
        return kind == .network ? root.containsPath(place) : root.contains(place)
    }

    static func classify(_ url: URL, local: Bool?, removable: Bool?, ejectable: Bool?, internalDevice: Bool?) -> Kind {
        guard url.isFileURL, url.path != "/", let local else { return .fixed }
        if !local { return .network }
        return removable == true || ejectable == true || internalDevice == false ? .removable : .fixed
    }

    static func list() -> [MountedVolume] {
        let keys: Set<URLResourceKey> = [.volumeIsLocalKey,.volumeIsRemovableKey,.volumeIsEjectableKey,
                                         .volumeIsInternalKey,.volumeIdentifierKey]
        let urls = fm.mountedVolumeURLs(includingResourceValuesForKeys:Array(keys),options:[.skipHiddenVolumes]) ?? []
        return urls.map { url in
            let values = try? url.resourceValues(forKeys:keys)
            let kind = classify(url,local:values?.volumeIsLocal,removable:values?.volumeIsRemovable,
                                ejectable:values?.volumeIsEjectable,internalDevice:values?.volumeIsInternal)
            return MountedVolume(url:url,name:fm.displayName(atPath:url.path),kind:kind,
                                 mountID:values?.volumeIdentifier as? NSObject)
        }
    }

    func unmount() async throws {
        // A different device can reuse the same mount point between listing and clicking.
        guard canUnmount, Self.list().contains(where: { $0.url == url && $0.kind == kind && $0.mountID == mountID }) else {
            throw Problem(tr("error.volumeChanged",["name":name]))
        }
        try await fm.unmountVolume(at:url,options:[.withoutUI])
    }
}

struct Place: Hashable, Codable, Identifiable {
    var path: String
    var remote: String?
    init(_ path: String, on remote: String? = nil) {
        var parts = [Substring]()
        for component in path.split(separator:"/") {
            if component == ".." { _ = parts.popLast() }
            else if component != "." { parts.append(component) }
        }
        self.path = "/" + parts.joined(separator:"/")
        self.remote = remote
    }
    var id: String { (remote.map { isSSH ? $0 : $0 + ":" } ?? "") + path }
    var title: String { path == "/" ? serverName : (path as NSString).lastPathComponent }
    var url: URL? { remote == nil ? URL(fileURLWithPath: path) : nil }
    var parent: Place { path == "/" ? self : Place((path as NSString).deletingLastPathComponent, on: remote) }
    func child(_ name: String) -> Place { Place((path as NSString).appendingPathComponent(name), on: remote) }
    var ancestors: [Place] {
        var list = [self]
        while let last = list.last, last.path != "/" && last.parent != last { list.append(last.parent) }
        return list.reversed()
    }
    static func validate(_ name: String) throws {
        guard !["", ".", ".."].contains(name), !name.contains("/"), !name.contains("\0") else {
            throw Problem(tr("error.invalidName",["name":name]))
        }
    }
    func containsPath(_ other: Place) -> Bool {
        remote == other.remote && (path == other.path || other.path.hasPrefix(path == "/" ? "/" : path + "/"))
    }
    func contains(_ other: Place) -> Bool {
        guard remote == other.remote else { return false }
        if containsPath(other) { return true }
        if let source = url, var destination = other.url {
            // The final destination usually doesn't exist. Resolve its nearest
            // existing ancestor, then compare physical identities up to root.
            while destination.path != "/" && !fm.fileExists(atPath: destination.path) {
                destination.deleteLastPathComponent()
            }
            destination = destination.resolvingSymlinksInPath()
            var src = stat()
            if stat(source.path, &src) == 0 {
                while true {
                    var dst = stat()
                    if stat(destination.path, &dst) == 0 && dst.st_dev == src.st_dev && dst.st_ino == src.st_ino {
                        return true
                    }
                    if destination.path == "/" { break }
                    destination.deleteLastPathComponent()
                }
            }
        }
        return false
    }
}

struct Entry: Identifiable, Hashable {
    let place: Place
    var folder: Bool
    var size: Int64 = 0
    var date: Date = .distantPast
    var tags: [String] = []
    var git = ""
    var link = false
    var package = false
    var sshAttributes: SFTPAttributes?
    var isDirectory: Bool { folder || package }
    var id: String { place.id }
    var name: String { place.title }
    var ext: String { (name as NSString).pathExtension.lowercased() }
    var kind: String { folder ? tr("pane.folder") : UTType(filenameExtension: ext)?.localizedDescription ?? tr("pane.file") }
    var bytes: String { folder ? "—" : formatBytes(size) }
    var modified: String {
        date == .distantPast ? "—" : date.formatted(.dateTime.day().month(.twoDigits).year(.twoDigits)
            .hour().minute().locale(Localization.shared.locale))
    }
}
func formatBytes(_ value: Int64) -> String {
    value.formatted(.byteCount(style:.file).locale(Localization.shared.locale))
}

enum Tool {
    // Browsing has a separate lifetime from the transfer queue.
    @TaskLocal private static var browsingProcess: OSAllocatedUnfairLock<Process?>?

    static func browse<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let process = OSAllocatedUnfairLock<Process?>(initialState:nil)
        let job = Task.detached(priority:.userInitiated) {
            try Task.checkCancellation()
            return try $browsingProcess.withValue(process,operation:operation)
        }
        return try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
            if let child = process.withLock({ $0 }), child.isRunning { child.terminate() }
        }
    }

    @discardableResult
    static func run(_ path: String, _ args: [String], at cwd: URL? = nil, input: Data? = nil,
                    allowed: Set<Int32> = [0], outputLimit: Int? = nil,
                    control: TransferControl? = nil, stats: Bool = false) throws -> Data {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.currentDirectoryURL = cwd
        p.standardOutput = out
        p.standardInput = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        p.environment = env
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tmp) }
        let err = tmp.appendingPathComponent("stderr")
        try Data().write(to: err)
        let log = try FileHandle(forWritingTo: err)
        defer { try? log.close() }
        if stats {
            // Drain the rclone JSON stream continuously, without buffering a long transfer's log.
            p.standardOutput = FileHandle.nullDevice
            p.standardError = out
        } else { p.standardError = log }
        if let input {
            let file = tmp.appendingPathComponent("stdin")
            try input.write(to: file)
            p.standardInput = try FileHandle(forReadingFrom: file)
        }
        if browsingProcess != nil { try Task.checkCancellation() }
        try control?.checkpoint()
        try p.run()
        control?.attach(p)
        defer { control?.attach(nil) }
        browsingProcess?.withLock { current in
            if Task.isCancelled {
                if p.isRunning { p.terminate() }
            } else { current = p }
        }
        defer { browsingProcess?.withLock { $0 = nil } }
        // A preview can stop at the limit without buffering the rest of a large patch.
        let reader = out.fileHandleForReading
        var data = Data()
        var diagnostics = RemoteStatistics()
        if stats {
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                diagnostics.consume(chunk,control:control)
            }
            diagnostics.consume(Data([10]),control:control)
        } else if let outputLimit {
            while data.count < outputLimit {
                let chunk = reader.readData(ofLength:min(65536,outputLimit - data.count))
                if chunk.isEmpty { break }
                data.append(chunk)
            }
        } else { data = reader.readDataToEndOfFile() }
        let limited = data.count == outputLimit
        if limited {
            reader.closeFile()
            if p.isRunning { p.terminate() }
        }
        p.waitUntilExit()
        if browsingProcess != nil { try Task.checkCancellation() }
        if p.terminationStatus != 0 || !stats { try control?.checkpoint() }
        guard limited || allowed.contains(p.terminationStatus) else {
            if let message = diagnostics.error { throw Problem(message) }
            let msg = String(decoding: (try Data(contentsOf: err)).suffix(2400), as: UTF8.self)
            throw Problem(msg.isEmpty ? tr("error.exit",["path":path,"code":String(p.terminationStatus)]) : msg)
        }
        if diagnostics.skipped { throw Problem(tr("transfer.skipped")) }
        return data
    }

    static var rclone: String? {
        ["/opt/homebrew/bin/rclone", "/usr/local/bin/rclone"].first { fm.isExecutableFile(atPath: $0) }
    }
    static func cloud(_ cmd: String, _ args: [String], flags: [String] = [],
                      control: TransferControl? = nil, stats: Bool = false) throws -> Data {
        guard let rclone else { throw Problem(tr("error.rclone")) }
        return try run(rclone, [cmd, "--ask-password=false", "--retries=1", "--contimeout=12s",
                                "--sftp-known-hosts-file", home.appendingPathComponent(".ssh/known_hosts").path,
                                ] + flags + ["--"] + args,control:control,stats:stats)
    }

    static func remotes() throws -> [String] {
        try decodeProfiles(cloud("listremotes", [], flags:["--json"]))
    }

    static func decodeProfiles(_ data: Data) throws -> [String] {
        let objects = try JSONSerialization.jsonObject(with:data) as? [[String:Any]] ?? []
        let supported = Set(["sftp","ftp","webdav","drive","onedrive","dropbox","b2","swift","smb","box","pcloud","icloud"])
        return objects.compactMap { row -> String? in
            guard let backend = (row["type"] ?? row["Type"]) as? String, supported.contains(backend),
                  let name = (row["name"] ?? row["Name"]) as? String else { return nil }
            return name.hasSuffix(":") ? String(name.dropLast()) : name
        }.sorted()
    }

    static func stage(_ paths: [String], at folder: URL) throws {
        try GitRepository.updateIndex(paths,stage:true,at:folder)
    }

    static func gitStatus(_ folder: URL) -> [String:String] {
        func status(_ untracked: String) -> Data? {
            try? run("/usr/bin/git", ["-c","core.fsmonitor=false","status","--porcelain=v1","-z",
                "--no-renames","--untracked-files=\(untracked)","--","."], at:folder)
        }
        // Porcelain paths start at the repository root, even when Git runs in a subfolder.
        guard var data = status("normal"), !data.isEmpty,
              let output = try? run("/usr/bin/git",["rev-parse","--show-prefix"],at:folder) else { return [:] }
        let prefix = String(decoding:output.dropLast(),as:UTF8.self)
        let length = prefix.count
        // Git can collapse a wholly untracked folder into one entry for the folder itself.
        if data == Data("?? \(prefix)\0".utf8), let expanded = status("all") { data = expanded }

        var badges = [String:[String]]()
        for row in data.split(separator:0) {
            let path = String(decoding:row.dropFirst(3),as:UTF8.self)
            guard path.hasPrefix(prefix) else { continue }
            let name = String(path.dropFirst(length).prefix { $0 != "/" })
            guard !name.isEmpty else { continue }
            let code = String(decoding:row.prefix(2),as:UTF8.self).trimmingCharacters(in:.whitespaces)
            if !badges[name,default:[]].contains(code) { badges[name,default:[]].append(code) }
        }
        return badges.mapValues { $0.joined(separator:" ") }
    }
}

enum Storage {
    // macOS directory enumeration can reject a final symlink. Keep the original
    // path for navigation and use its target only for enumeration.
    private static func directoryURL(_ url: URL) -> URL {
        (try? url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == true
            ? url.resolvingSymlinksInPath() : url
    }

    // Listing a branch should not fetch tags, file sizes or Git status for every file.
    static func folders(_ root: Place, hidden: Bool) throws -> [Place] {
        if root.isSSH {
            return try list(root,hidden:hidden).filter { $0.folder && !$0.link }
                .map(\.place).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        guard let url = root.url else { return [] }
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isPackageKey,.isSymbolicLinkKey]
        let urls = try fm.contentsOfDirectory(at:directoryURL(url),includingPropertiesForKeys:Array(keys),
                                              options:hidden ? [] : .skipsHiddenFiles)
        var names = [String]()
        // A chain of symbolic links can revisit any logical ancestor, even across volumes.
        lazy var ancestors = Set(root.ancestors.compactMap { $0.url?.resolvingSymlinksInPath().path })
        for child in urls {
            try Task.checkCancellation()
            guard let info = try? child.resourceValues(forKeys:keys) else { continue }
            if info.isSymbolicLink == true {
                let target = child.resolvingSymlinksInPath()
                guard let resolved = try? target.resourceValues(forKeys:keys),
                      resolved.isDirectory == true, resolved.isPackage != true,
                      !ancestors.contains(target.path) else { continue }
            } else if info.isDirectory != true || info.isPackage == true { continue }
            names.append(child.lastPathComponent)
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map(root.child)
    }

    struct RemoteRow: Decodable {
        let Name: String
        let IsDir: Bool
        let Size: Int64
        let ModTime: String?
    }
    static func list(_ root: Place, hidden: Bool, git: Bool = false, control: TransferControl? = nil) throws -> [Entry] {
        if root.isSSH, let endpoint = root.remote {
            return try SSHConnections.shared.use(endpoint) { try $0.list(root,hidden:hidden) }
        }
        guard let url = root.url else {
            let rows = try JSONDecoder().decode([RemoteRow].self, from: Tool.cloud("lsjson", [root.id],control:control))
            guard Set(rows.map(\.Name)).count == rows.count else { throw Problem(tr("error.duplicates")) }
            let iso = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
            fractional.formatOptions.insert(.withFractionalSeconds)
            return try rows.filter { hidden || !$0.Name.hasPrefix(".") }.map {
                try Place.validate($0.Name)
                let time = $0.ModTime ?? ""
                return Entry(place: root.child($0.Name), folder: $0.IsDir, size: $0.Size,
                             date: fractional.date(from: time) ?? iso.date(from: time) ?? .distantPast)
            }
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isPackageKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey,.tagNamesKey]
        let urls = try fm.contentsOfDirectory(at: directoryURL(url), includingPropertiesForKeys: Array(keys), options: hidden ? [] : .skipsHiddenFiles)
        let status = git ? Tool.gitStatus(url) : [:]
        return urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: keys) else { return nil }
            let link = v.isSymbolicLink == true
            let dir = link ? (try? u.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory : v.isDirectory
            let package = dir == true && v.isPackage == true
            return Entry(place: root.child(u.lastPathComponent), folder: dir == true && !package,
                         size: Int64(v.fileSize ?? 0), date: v.contentModificationDate ?? .distantPast,
                         tags: v.tagNames ?? [], git: status[u.lastPathComponent] ?? "", link: link, package:package)
        }
    }
    static func exists(_ item: Place, control: TransferControl? = nil) throws -> Bool {
        if let u = item.url { return fm.fileExists(atPath: u.path) || (try? fm.destinationOfSymbolicLink(atPath: u.path)) != nil }
        if item.isSSH, let endpoint = item.remote {
            return try SSHConnections.shared.use(endpoint) { try $0.stat(item.path) != nil }
        }
        return try list(item.parent, hidden: true,control:control).contains { $0.name == item.title }
    }
    static func mkdir(_ item: Place) throws {
        if let url = item.url { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
        else if item.isSSH, let endpoint = item.remote {
            try SSHConnections.shared.use(endpoint,readOnly:false) { try $0.mkdir(item.path) }
        } else { _ = try Tool.cloud("mkdir", [item.id]) }
    }
    static func transfer(_ source: Place, to dest: Place, moving: Bool = false) throws {
        if source.isSSH || dest.isSSH {
            try TransferEngine.run(Transfer(source,dest,moving:moving),TransferControl())
            return
        }
        guard !source.contains(dest) else { throw Problem(tr("error.destination")) }
        guard try !exists(dest) else { throw Problem(tr("error.exists",["name":dest.title])) }
        if let from = source.url, let to = dest.url {
            if moving { try fm.moveItem(at: from, to: to) }
            else { try fm.copyItem(at: from, to: to) }
        } else {
            guard !moving || source.remote == dest.remote else {
                throw Problem(tr("error.crossMove"))
            }

            _ = try Tool.cloud(moving ? "moveto" : "copyto", [source.id,dest.id],flags:["--immutable"])
        }
    }

    static func temporary(_ name: String) throws -> URL {
        try Place.validate(name)
        let base = fm.temporaryDirectory.appendingPathComponent("Cairn-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return base.appendingPathComponent(name)
    }
    static func localCopy(_ item: Place) throws -> URL {
        if let url = item.url { return url }
        let target = try temporary(item.title)
        try transfer(item, to: Place(target.path))
        return target
    }
    static func saveText(_ bytes: Data, to item: Place, original: Data, snapshot: SSHDocument? = nil) throws {
        if item.isSSH, let endpoint = item.remote {
            guard let snapshot, snapshot.place == item, snapshot.bytes == original else {
                throw Problem(tr("error.editChanged"))
            }
            try SSHConnections.shared.use(endpoint,readOnly:false) { try $0.save(bytes,replacing:snapshot) }
            return
        }
        let local = try localCopy(item)
        guard try Data(contentsOf:local) == original else { throw Problem(tr("error.editChanged")) }
        try bytes.write(to:local,options:.atomic)
        if item.remote != nil { _ = try Tool.cloud("copyto",[local.path,item.id]) }
    }
    // Finder-style duplicate name: insert the localized "copy" marker before
    // the extension for files, and continue the numbering when duplicating a copy.
    static func duplicateName(_ name: String, folder: Bool, suffix: String,
                              isTaken: (String) throws -> Bool) throws -> String {
        let ns = name as NSString
        let ext = folder ? "" : ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        var base = stem
        let marker = " " + suffix
        var number = 0
        if let range = stem.range(of:marker,options:.backwards), range.lowerBound > stem.startIndex {
            let rest = stem[range.upperBound...]
            if rest.isEmpty {
                number = 1
            } else if rest.hasPrefix(" "), let value = Int(rest.dropFirst()), value >= 2,
                      String(value) == String(rest.dropFirst()) {
                number = value
            }
            if number > 0 { base = String(stem[..<range.lowerBound]) }
        }
        while true {
            // Treat an exhausted counter as part of the original filename.
            if number == Int.max { base = stem; number = 0 }
            number += 1
            let label = number == 1 ? suffix : "\(suffix) \(number)"
            let candidate = ext.isEmpty ? "\(base) \(label)" : "\(base) \(label).\(ext)"
            if try !isTaken(candidate) { return candidate }
        }
    }
    static func renamePlan(_ entries: [Entry], find: String, replacement: String, prefix: String) throws -> [(Place,Place)] {
        var seen = Set<Place>()
        return try entries.enumerated().compactMap { idx, e in
            let base = find.isEmpty ? e.name : e.name.replacingOccurrences(of: find, with: replacement)
            let name = prefix.replacingOccurrences(of: "{n}", with: String(format: "%03d", idx+1)) + base
            try Place.validate(name)
            let destination = e.place.parent.child(name)
            guard seen.insert(destination).inserted else { throw Problem(tr("error.renameDuplicate")) }
            return e.place == destination ? nil : (e.place, destination)
        }
    }
}

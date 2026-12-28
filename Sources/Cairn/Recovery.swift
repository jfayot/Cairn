import Foundation
import Darwin

// lstat identifies the directory entry itself, including a dangling symbolic link.
struct LocalVersion: Codable, Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let born: Int
    let birthNanos: Int
    let modified: Int
    let nanos: Int
    let size: off_t
    let mode: mode_t
    let changed: Int
    let changeNanos: Int

    init(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path,&info) == 0 else {
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno),userInfo:[NSFilePathErrorKey:url.path])
        }
        device = info.st_dev
        inode = info.st_ino
        born = info.st_birthtimespec.tv_sec
        birthNanos = info.st_birthtimespec.tv_nsec
        modified = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
        size = info.st_size
        mode = info.st_mode
        changed = info.st_ctimespec.tv_sec
        changeNanos = info.st_ctimespec.tv_nsec
    }

    var regular: Bool { mode & S_IFMT == S_IFREG }
    var directory: Bool { mode & S_IFMT == S_IFDIR }

    func sameItem(as other: LocalVersion) -> Bool {
        device == other.device && inode == other.inode && born == other.born && birthNanos == other.birthNanos
    }

    func check(_ url: URL) throws {
        guard try LocalVersion(url) == self else { throw Problem(tr("error.changed",["name":url.lastPathComponent])) }
    }
}

struct LocalBackup: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let original: URL
    let date: Date
    let version: LocalVersion?
    var file: URL { original.deletingLastPathComponent().appendingPathComponent(".cairn-backup-" + id.uuidString) }
    var route: String { original.path + " → " + file.path }

    static func replace(_ destination: URL, expected: LocalVersion, with stage: URL) throws -> LocalBackup {
        guard expected.regular, try LocalVersion(stage).regular else { throw Problem(tr("error.update")) }
        let id = UUID()
        let name = ".cairn-backup-" + id.uuidString
        try expected.check(destination)
        _ = try fm.replaceItemAt(destination,withItemAt:stage,backupItemName:name,
                                 options:[.withoutDeletingBackupItem,.usingNewMetadataOnly])
        let backup = destination.deletingLastPathComponent().appendingPathComponent(name)
        return LocalBackup(id:id,original:destination,date:Date(),version:try? LocalVersion(backup))
    }

    // Keep both the hidden backup and any newer work at the original path.
    func restore() throws -> URL {
        guard original.isFileURL, let version, version.regular else { throw Problem(tr("backup.unavailable")) }
        try version.check(file)
        let parent = original.deletingLastPathComponent()
        var to = original
        if try Storage.exists(Place(to.path)) {
            let name = try Storage.duplicateName(original.lastPathComponent,folder:false,suffix:tr("backup.suffix")) {
                try Storage.exists(Place(parent.appendingPathComponent($0).path))
            }
            to = parent.appendingPathComponent(name)
        }
        try TransferEngine.stage(to,TransferControl()) { payload in
            try fm.copyItem(at:file,to:payload)
            try version.check(file)
            guard try LocalVersion(payload).regular else { throw Problem(tr("backup.unavailable")) }
        }
        return to
    }
}

struct UndoMove: Sendable {
    let original: URL
    let current: URL
    let version: LocalVersion

    static func move(_ source: URL, to target: URL) throws -> UndoMove {
        let version = try LocalVersion(source)
        try TransferEngine.publish(source,target)
        return UndoMove(original:source,current:target,version:version)
    }

    static func trash(_ source: URL) throws -> UndoMove {
        let version = try LocalVersion(source)
        var location: NSURL?
        try fm.trashItem(at:source,resultingItemURL:&location)
        guard let url = location as URL? else { throw Problem(tr("undo.noTrashPath")) }
        return UndoMove(original:source,current:url,version:version)
    }

    func check() throws {
        // A rename changes ctime. The same file can legitimately have been edited since the move.
        guard try version.sameItem(as:LocalVersion(current)) else {
            throw Problem(tr("error.changed",["name":current.lastPathComponent]))
        }
        guard try !Storage.exists(Place(original.path)) else {
            throw Problem(tr("error.exists",["name":original.lastPathComponent]))
        }
    }

    func restore() throws {
        try check()
        try TransferEngine.publish(current,original)
    }
}

extension Browser {
    func renameBatch(_ pairs: [(Place,Place)]) {
        moveBatch(tr("dialog.multi")) { steps in
            for (_,dest) in pairs where try Storage.exists(dest) {
                throw Problem(tr("error.nameTaken",["name":dest.title]))
            }
            for (src,dest) in pairs {
                if let from = src.url, let to = dest.url {
                    steps.append(try UndoMove.move(from,to:to))
                } else { try Storage.transfer(src,to:dest,moving:true) }
            }
        }
    }

    // Keep an undo group for the successful prefix even if a later item fails.
    func moveBatch(_ name: String, _ operation: @escaping @Sendable (inout [UndoMove]) throws -> Void) {
        work(name) { [weak self] in
            var steps = [UndoMove]()
            let result = Result { try operation(&steps) }
            await self?.registerUndo(steps,name:name)
            try result.get()
        }
    }

    func registerUndo(_ steps: [UndoMove], name: String) {
        guard !steps.isEmpty, let undoManager else { return }
        undoManager.registerUndo(withTarget:self) { app in
            MainActor.assumeIsolated { app.undoMoves(steps,name:name) }
        }
        undoManager.setActionName(name)
    }

    private func undoMoves(_ steps: [UndoMove], name: String) {
        let previous = undoTask
        tasks += 1
        undoTask = Task {
            defer { tasks -= 1 }
            await previous?.value
            do {
                try await Task.detached(priority:.userInitiated) {
                    for step in steps { try step.check() }
                    for step in steps.reversed() { try step.restore() }
                }.value
                log("✓ " + tr("undo.action",["name":name]))
            } catch {
                fail(tr("undo.action",["name":name]) + " — " + error.localizedDescription)
            }
            refresh()
        }
    }

    func restore(_ backup: LocalBackup) {
        guard transfers.backups.contains(backup), !busy else { return }
        work(tr("backup.restore"),{ try backup.restore() }) { [weak self] url in
            guard let self else { return }
            log(tr("backup.restored",["path":url.path]))
            let folder = Place(url.deletingLastPathComponent().path)
            let pane = dual && other.current == folder ? other : active
            pane.go(folder)
            pane.selection = [Place(url.path).id]
        }
    }
}

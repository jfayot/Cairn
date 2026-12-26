import Foundation

struct Change: Identifiable {
    let relative: String
    let left: Entry?
    let right: Entry?
    var insidePackage = false
    var selectedByDefault: Bool { !insidePackage && (left == nil || right == nil) }
    var id: String { relative }
    var conflict: Bool {
        guard let left, let right else { return false }
        return left.isDirectory != right.isDirectory || left.link || right.link || abs(left.date.timeIntervalSince(right.date)) < 1
    }
    var status: String {
        if left == nil { return tr("sync.rightOnly") }
        if right == nil { return tr("sync.leftOnly") }
        if conflict { return tr("sync.conflict") }
        return left!.date > right!.date ? tr("sync.leftNewer") : tr("sync.rightNewer")
    }
}

enum Sync {
    static func compare(_ left: Place, _ right: Place, hidden: Bool) throws -> [Change] {
        guard !left.contains(right), !right.contains(left) else { throw Problem(tr("error.compareRoots")) }
        var changes = [Change]()
        func scan(_ a: Place, _ b: Place, _ prefix: String, insidePackage: Bool) throws {
            try Task.checkCancellation()
            let lhs = try Storage.list(a, hidden: hidden), rhs = try Storage.list(b, hidden: hidden)
            let l = Dictionary(grouping: lhs, by: \.name), r = Dictionary(grouping: rhs, by: \.name)
            for name in Set(l.keys).union(r.keys).sorted() {
                guard (l[name]?.count ?? 0) <= 1, (r[name]?.count ?? 0) <= 1 else { throw Problem(tr("error.ambiguous",["name":name])) }
                let x = l[name]?.first, y = r[name]?.first, relative = prefix + name
                if let x, let y {
                    if x.isDirectory && y.isDirectory && !x.link && !y.link {
                        try scan(x.place, y.place, relative + "/", insidePackage:insidePackage || x.package || y.package)
                        continue
                    }
                    if !x.isDirectory && !y.isDirectory && !x.link && !y.link && x.size == y.size && abs(x.date.timeIntervalSince(y.date)) < 1 { continue }
                }
                changes.append(Change(relative:relative, left:x, right:y, insidePackage:insidePackage))
            }
        }
        let packageRoot = [left,right].contains {
            (try? $0.url?.resourceValues(forKeys:[.isPackageKey]))?.isPackage == true
        }
        try scan(left, right, "", insidePackage:packageRoot)
        return changes
    }
    // A one-sided directory represents its entire tree. Existing files are never overwritten.
    static func additions(_ changes: [Change], left: Place, right: Place, direction: Int) -> [(Place,Place)] {
        changes.compactMap { change in
            if direction != 1, let src = change.left, change.right == nil {
                return (src.place, right.child(change.relative))
            }
            if direction != 0, let src = change.right, change.left == nil {
                return (src.place, left.child(change.relative))
            }
            return nil
        }
    }
}

enum Search {
    static func find(_ root: Place, query: String, hidden: Bool, content: Bool) throws -> [Entry] {
        var pending = [root], found = [Entry]()
        while let folder = pending.popLast() {
            try Task.checkCancellation()
            for item in try Storage.list(folder, hidden: hidden) {
                if item.folder && !item.link { pending.append(item.place) }
                if content {
                    guard !item.folder, !item.link, item.size < 4_194_304, let url = item.place.url,
                          (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                          let text = try? String(contentsOf: url, encoding: .utf8), text.localizedCaseInsensitiveContains(query) else { continue }
                } else if !item.name.localizedStandardContains(query) && !item.tags.contains(where: { $0.localizedStandardContains(query) }) { continue }
                found.append(item)
                if found.count == 5000 { return found }
            }
        }
        return found
    }
}

extension Sync {
    // Replacing an existing file is available only for explicitly selected,
    // regular local files. Keep the previous version beside the destination.
    static func updatePair(_ change: Change, direction: Int) -> (Entry,Entry)? {
        guard let a = change.left, let b = change.right, !change.conflict,
              a.place.url != nil, b.place.url != nil, !a.isDirectory, !b.isDirectory,
              a.date != .distantPast, b.date != .distantPast else { return nil }
        if a.date > b.date && direction != 1 { return (a,b) }
        if b.date > a.date && direction != 0 { return (b,a) }
        return nil
    }
    static func applyUpdates(_ updates: [(Entry,Entry)], onBackup: @MainActor (String) -> Void) async throws {
        for (source,target) in updates {
            let backup = try update(source,target)
            await onBackup(target.id + " → " + backup.path)
        }
    }
    static func update(_ source: Entry, _ target: Entry) throws -> URL {
        guard let from = source.place.url, let to = target.place.url, from != to,
              source.date > target.date else { throw Problem(tr("error.update")) }
        func verify(_ url: URL,_ snapshot: Entry) throws {
            let v = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.contentModificationDateKey,.fileSizeKey])
            guard v.isRegularFile == true, v.isSymbolicLink != true, v.contentModificationDate == snapshot.date,
                  Int64(v.fileSize ?? -1) == snapshot.size else { throw Problem(tr("error.changed",["name":url.lastPathComponent])) }
        }
        try verify(from,source)
        let parent = to.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".cairn-stage-" + UUID().uuidString)
        let backup = ".cairn-backup-" + UUID().uuidString
        try fm.copyItem(at:from,to:stage)
        defer { try? fm.removeItem(at:stage) }
        try verify(from,source)
        try verify(to,target)
        _ = try fm.replaceItemAt(to,withItemAt:stage,backupItemName:backup,options:[.withoutDeletingBackupItem,.usingNewMetadataOnly])
        return parent.appendingPathComponent(backup)
    }
}

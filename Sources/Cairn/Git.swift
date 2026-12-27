import Foundation

struct GitChange: Identifiable, Hashable {
    enum Group: CaseIterable {
        case conflicts, staged, unstaged, untracked
        var title: String {
            switch self {
            case .conflicts: tr("git.conflicts")
            case .staged: tr("git.staged")
            case .unstaged: tr("git.unstaged")
            case .untracked: tr("git.untracked")
            }
        }
    }

    struct ID: Hashable {
        let group: Group
        let path: String
    }
    let group: Group
    let path: String
    let code: String
    var original: String?
    var id: ID { ID(group:group,path:path) }
    var paths: [String] { [original,path].compactMap { $0 } }
    var label: String { original.map { $0 + " → " + path } ?? path }
    var canStage: Bool { group == .unstaged || group == .untracked }
}

struct GitStatus {
    var branch = ""
    var head = ""
    var upstream: String?
    var ahead: Int?
    var behind: Int?
    var changes = [GitChange]()

    // Porcelain v2 uses fixed leading fields, then a verbatim path. Renames
    // consume an additional NUL-delimited record containing the original path.
    init(_ data: Data) throws {
        var records = data.split(separator:0).makeIterator()
        let invalid = Problem(tr("git.invalidStatus"))
        while let record = records.next() {
            guard let row = String(data:record,encoding:.utf8) else { throw invalid }
            if row.hasPrefix("# ") {
                let header = row.split(separator:" ",maxSplits:2)
                guard header.count == 3 else { continue }
                switch header[1] {
                case "branch.head": branch = String(header[2])
                case "branch.oid": head = String(header[2])
                case "branch.upstream": upstream = String(header[2])
                case "branch.ab":
                    let counts = header[2].split(separator:" ")
                    if counts.count == 2 {
                        ahead = Int(counts[0])
                        behind = Int(counts[1].dropFirst())
                    }
                default: break
                }
                continue
            }
            if row.hasPrefix("? ") {
                changes.append(GitChange(group:.untracked,path:String(row.dropFirst(2)),code:"??"))
                continue
            }
            let fields: Int
            switch row.first {
            case "1": fields = 8
            case "2": fields = 9
            case "u": fields = 10
            default: throw invalid
            }
            let parts = row.split(separator:" ",maxSplits:fields,omittingEmptySubsequences:false)
            guard parts.count == fields + 1, parts[1].count == 2 else { throw invalid }
            let path = String(parts[fields]), xy = parts[1]
            if row.first == "u" {
                changes.append(GitChange(group:.conflicts,path:path,code:String(xy)))
                continue
            }
            var original: String?
            if row.first == "2" {
                guard let next = records.next(), let old = String(data:next,encoding:.utf8) else { throw invalid }
                original = old
            }
            for (group,code) in zip([GitChange.Group.staged,.unstaged],xy) where code != "." {
                changes.append(GitChange(group:group,path:path,code:String(code),original:code == "R" ? original : nil))
            }
        }
    }
}

struct GitDiff {
    struct Line {
        enum Kind { case header, hunk, addition, deletion, context }
        let text: String
        let kind: Kind
        var old: Int?
        var new: Int?
    }

    static let limit = 2_097_152
    var lines = [Line]()
    let truncated: Bool

    init(_ data: Data) {
        truncated = data.count > Self.limit
        var old = 0, new = 0, inHunk = false
        for bytes in data.prefix(Self.limit).split(separator:10) {
            let text = String(decoding:bytes,as:UTF8.self)
            if text.hasPrefix("@@ ") {
                let ranges = text.split(separator:" ",maxSplits:3)
                func start(_ range: Substring) -> Int {
                    Int(range.dropFirst().prefix(while:{ $0.isNumber })) ?? 0
                }
                if ranges.count >= 3 {
                    old = start(ranges[1])
                    new = start(ranges[2])
                    inHunk = true
                }
                lines.append(Line(text:text,kind:.hunk))
            } else if inHunk && text.hasPrefix("+") {
                lines.append(Line(text:text,kind:.addition,new:new))
                new += 1
            } else if inHunk && text.hasPrefix("-") {
                lines.append(Line(text:text,kind:.deletion,old:old))
                old += 1
            } else if inHunk && text.hasPrefix(" ") {
                lines.append(Line(text:text,kind:.context,old:old,new:new))
                old += 1
                new += 1
            } else {
                if text.hasPrefix("diff ") { inHunk = false }
                lines.append(Line(text:text,kind:.header))
            }
        }
    }
}

struct GitRepository {
    let root: URL
    private static let git = "/usr/bin/git"

    init(at folder: URL) throws {
        let data = try Tool.run(Self.git,["rev-parse","--show-toplevel"],at:folder)
        guard let path = String(data:data.dropLast(),encoding:.utf8), path.hasPrefix("/") else {
            throw Problem(tr("git.invalidStatus"))
        }
        root = URL(fileURLWithPath:path,isDirectory:true)
    }

    func status() throws -> GitStatus {
        try GitStatus(Tool.run(Self.git,["-c","core.fsmonitor=false","status","--porcelain=v2","-z",
                                        "--branch","--ahead-behind","--renames","--untracked-files=all"],at:root))
    }

    func diff(_ change: GitChange) throws -> GitDiff {
        var args = ["--literal-pathspecs","-c","core.fsmonitor=false","diff","--no-color","--no-ext-diff",
                    "--no-textconv","--no-relative","--find-renames","--unified=3"]
        switch change.group {
        case .untracked:
            let file = root.appendingPathComponent(change.path)
            let type = try fm.attributesOfItem(atPath:file.path)[.type] as? FileAttributeType
            guard type == .typeRegular || type == .typeSymbolicLink else { throw Problem(tr("git.noPreview")) }
            args += ["--no-index","--","/dev/null",change.path]
        case .staged: args += ["--cached","--"] + change.paths
        case .unstaged: args += ["--"] + change.paths
        case .conflicts: args += ["--ours","--",change.path]
        }
        return try GitDiff(Tool.run(Self.git,args,at:root,allowed:change.group == .untracked ? [0,1] : [0],
                                    outputLimit:GitDiff.limit + 1))
    }

    enum Action: Sendable {
        case stage([String]), unstage([String]), commit(String), fetch, pull, push
        var title: String {
            switch self {
            case .stage: tr("git.stage")
            case .unstage: tr("git.unstage")
            case .commit: tr("git.commitButton")
            case .fetch: tr("git.fetch")
            case .pull: tr("git.pull")
            case .push: tr("git.push")
            }
        }
    }

    func perform(_ action: Action) throws {
        switch action {
        case .stage(let paths): try Self.updateIndex(paths,stage:true,at:root)
        case .unstage(let paths): try Self.updateIndex(paths,stage:false,at:root)
        case .commit(let message): try Tool.run(Self.git,["commit","-F","-"],at:root,input:Data(message.utf8))
        case .fetch: try Tool.run(Self.git,["fetch"],at:root)
        case .pull: try Tool.run(Self.git,["pull","--ff-only"],at:root)
        case .push: try Tool.run(Self.git,["push"],at:root)
        }
    }

    // Reading literal paths from stdin also supports selections larger than ARG_MAX.
    static func updateIndex(_ paths: [String], stage: Bool, at folder: URL) throws {
        guard !paths.isEmpty else { return }
        let command = stage ? ["add"] : ["reset","-q"]
        let args = ["--literal-pathspecs"] + command + ["--pathspec-from-file=-","--pathspec-file-nul"]
        try Tool.run(git,args,at:folder,input:Data((paths.joined(separator:"\0") + "\0").utf8))
    }
}

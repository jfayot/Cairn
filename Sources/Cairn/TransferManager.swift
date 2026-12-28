import Foundation
import Observation

struct TransferRecord: Identifiable, Codable {
    enum Outcome: String, Codable { case completed, failed, cancelled, skipped }
    var id: UUID { item.id }
    var item: Transfer
    let outcome: Outcome
    let date: Date
    let bytes: Int64
    // External tools may include private server details in their errors.
    var diagnostic: String? = nil
    private enum CodingKeys: CodingKey { case item, outcome, date, bytes }
}

struct TransferRate {
    private var lastTime: TimeInterval?
    private var lastBytes: Int64 = 0
    private(set) var bytesPerSecond: Double = 0

    mutating func sample(_ bytes: Int64, at now: TimeInterval) {
        defer { lastTime = now; lastBytes = bytes }
        guard let lastTime, now > lastTime, bytes >= lastBytes else { bytesPerSecond = 0; return }
        let rate = Double(bytes - lastBytes) / (now - lastTime)
        bytesPerSecond = bytesPerSecond == 0 ? rate : (0.75 * bytesPerSecond + 0.25 * rate)
        if bytesPerSecond < 1 { bytesPerSecond = 0 }
    }

    func remaining(_ progress: TransferProgress) -> TimeInterval? {
        guard bytesPerSecond > 0, progress.expected > progress.processed else { return nil }
        return Double(progress.expected - progress.processed) / bytesPerSecond
    }
}

@MainActor @Observable final class TransferManager {
    private(set) var pending = [Transfer]()
    private(set) var running: Transfer?
    private(set) var held = Set<UUID>()
    private(set) var paused = false
    private(set) var cancelling = false
    private(set) var progress = TransferProgress()
    private(set) var rate = TransferRate()
    private(set) var history: [TransferRecord]
    private(set) var earlierFailures = [TransferRecord]()
    private(set) var conflict: CopyConflict?
    private(set) var backups: [LocalBackup]
    var sshLimit: Int {
        didSet { defaults.set(sshLimit,forKey:"sshLimit"); control?.setLimit(sshLimit) }
    }
    var preserveMode: Bool { didSet { defaults.set(preserveMode,forKey:"sshPermissions") } }
    var verifyCopies: Bool { didSet { defaults.set(verifyCopies,forKey:"verifyTransfers") } }

    @ObservationIgnored var finished: ((TransferRecord) -> Void)?
    @ObservationIgnored var moved: (([UndoMove]) -> Void)?
    @ObservationIgnored var backedUp: ((LocalBackup) -> Void)?
    @ObservationIgnored private var copies = [UUID:CopyConflict.Batch]()
    private final class MoveGroup {
        var remaining = 0
        var completed = [UndoMove]()
    }
    @ObservationIgnored private var moves = [UUID:MoveGroup]()
    @ObservationIgnored var dock: ((TransferProgress?,Bool) -> Void)?
    @ObservationIgnored private var control: TransferControl?
    @ObservationIgnored private var timer: Task<Void,Never>?
    @ObservationIgnored private var saveTask: Task<Void,Never>?
    @ObservationIgnored private var backupsChanged = false
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var whenStopped: (() -> Void)?
    private let worker: TransferEngine.Worker
    private let queue = DispatchQueue(label:"Cairn.Transfers",qos:.utility)
    private let defaults: UserDefaults
    private static let key = "transferHistory.v1"
    private static let backupKey = "fileBackups.v1"

    init(defaults: UserDefaults = .standard,
         worker: @escaping TransferEngine.Worker = { try TransferEngine.run($0,$1) }) {
        self.defaults = defaults
        self.worker = worker
        sshLimit = defaults.integer(forKey:"sshLimit")
        preserveMode = defaults.bool(forKey:"sshPermissions")
        verifyCopies = defaults.bool(forKey:"verifyTransfers")
        history = defaults.data(forKey:Self.key).flatMap {
            try? JSONDecoder().decode([TransferRecord].self,from:$0)
        } ?? []
        backups = defaults.data(forKey:Self.backupKey).flatMap {
            try? JSONDecoder().decode([LocalBackup].self,from:$0)
        } ?? []
    }

    var hasWork: Bool { running != nil || !pending.isEmpty }
    var isHeld: Bool { running.map { held.contains($0.id) } ?? false }

    func involves(_ matches: (Place) -> Bool) -> Bool {
        running?.involves(matches) == true || pending.contains { $0.involves(matches) }
    }

    func enqueue(_ items: [Transfer], resolveCopies: Bool = false) {
        guard !items.isEmpty, whenStopped == nil else { return }
        let group = MoveGroup()
        let batch = resolveCopies ? CopyConflict.Batch(items) : nil
        for item in items {
            if item.moving, item.source.remote == nil, item.destination.remote == nil {
                group.remaining += 1
                moves[item.id] = group
            } else if !item.moving, item.partial == nil, let batch { copies[item.id] = batch }
        }
        pending.append(contentsOf:items)
        start()
    }

    func resolve(_ id: UUID, _ choice: CopyConflict.Choice, all: Bool) {
        guard let conflict, conflict.id == id, running?.id == id,
              choice != .replace || conflict.replacement != nil else { return }
        self.conflict = nil
        control?.answer(choice,all:all)
    }

    func remember(_ backup: LocalBackup) {
        backups.insert(backup,at:0)
        backupsChanged = true
        scheduleSave()
        backedUp?(backup)
    }

    func forget(_ backup: LocalBackup) {
        backups.removeAll { $0.id == backup.id }
        backupsChanged = true
        saveHistory()
    }

    // Large selections can finish hundreds of small replacements per second.
    // Coalesce writes during work and flush on queue stop or application exit.
    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(1)) } catch { return }
            self?.saveHistory()
        }
    }

    // Queue pause leaves a running transfer alone. Holding an individual waiting
    // item lets subsequent items pass it, while an in-flight pause keeps its place.
    func pauseQueue(_ value: Bool) {
        paused = value
        start()
    }

    func toggleHold(_ id: UUID) {
        guard running?.id == id || pending.contains(where:{ $0.id == id }) else { return }
        if !held.insert(id).inserted { held.remove(id) }
        if running?.id == id {
            control?.pause(isHeld)
            rate = TransferRate()
            dock?(progress,isHeld)
        } else { start() }
    }

    func reorder(_ id: UUID, by offset: Int) {
        guard let i = pending.firstIndex(where:{ $0.id == id }), pending.indices.contains(i + offset) else { return }
        let item = pending.remove(at:i)
        pending.insert(item,at:i + offset)
    }

    func cancel(_ id: UUID) {
        if let item = running, item.id == id {
            cancelling = true
            conflict = nil
            control?.cancel()
        } else if let i = pending.firstIndex(where:{ $0.id == id }) {
            held.remove(id)
            let item = pending.remove(at:i)
            if let point = item.partial { forget(point) }
            record(item,.cancelled,bytes:0)
        }
    }

    func stopAll(completion: @escaping () -> Void) {
        whenStopped = completion
        let waiting = pending
        pending.removeAll()
        for item in waiting {
            held.remove(item.id)
            if let point = item.partial { forget(point) }
            record(item,.cancelled,bytes:0)
        }
        if let running { cancel(running.id) } else { stopped() }
    }

    func forget(_ partial: SSHPartial) {
        for i in history.indices where history[i].item.partial?.id == partial.id { history[i].item.partial = nil }
        for i in earlierFailures.indices where earlierFailures[i].item.partial?.id == partial.id {
            earlierFailures[i].item.partial = nil
        }
        saveHistory()
    }

    func clearHistory() {
        history.removeAll()
        earlierFailures.removeAll()
        saveHistory()
    }

    func saveHistory() {
        saveTask?.cancel()
        saveTask = nil
        if history.isEmpty { defaults.removeObject(forKey:Self.key) }
        else if let data = try? JSONEncoder().encode(Array(history.prefix(200))) {
            defaults.set(data,forKey:Self.key)
        }
        if backupsChanged {
            if backups.isEmpty { defaults.removeObject(forKey:Self.backupKey) }
            else if let data = try? JSONEncoder().encode(backups) { defaults.set(data,forKey:Self.backupKey) }
            backupsChanged = false
        }
    }

    private func start() {
        guard running == nil, !paused, whenStopped == nil,
              let index = pending.firstIndex(where:{ !held.contains($0.id) }) else { return }
        let item = pending.remove(at:index)
        let token = TransferControl(resumable:true,preserveMode:preserveMode,batch:copies[item.id])
        token.present = { [weak self] collision in
            Task { @MainActor in
                guard let self, self.running?.id == collision.id, !self.cancelling else { return }
                self.conflict = collision
            }
        }
        token.setLimit(sshLimit)
        token.retain(item.partial)
        running = item
        control = token
        progress = TransferProgress()
        rate = TransferRate()
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options:.userInitiated,reason:"Cairn file transfers")
        }
        dock?(progress,false)
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
                guard let self, self.running?.id == item.id else { return }
                if let target = token.redirected, self.running?.destination != target {
                    self.running?.destination = target
                }
                self.sample(token.snapshot)
            }
        }
        queue.async { [worker, self] in
            let result = Result { try worker(item,token) }
            Task { @MainActor in
                self.complete(item,result,bytes:token.snapshot.bytes)
            }
        }
    }

    private func sample(_ value: TransferProgress) {
        if progress.phase != value.phase { rate = TransferRate() }
        progress = value
        if !isHeld { rate.sample(value.processed,at:ProcessInfo.processInfo.systemUptime) }
        dock?(value,isHeld)
    }

    private func complete(_ item: Transfer, _ result: Result<Void,Error>, bytes: Int64) {
        var item = item
        if let destination = control?.redirected { item.destination = destination }
        if let backup = control?.backup { remember(backup) }
        if let step = control?.undo { moves[item.id]?.completed.append(step) }
        let point = control?.partial
        if let previous = item.partial { forget(previous) }
        item.partial = point
        timer?.cancel()
        timer = nil
        control = nil
        held.remove(item.id)
        cancelling = false
        running = nil
        switch result {
        case .success: record(item,.completed,bytes:bytes)
        case .failure(let error) where error is CopyConflict.Skipped: record(item,.skipped,bytes:0)
        case .failure(let error) where error is CancellationError: record(item,.cancelled,bytes:bytes)
        case .failure(let error): record(item,.failed,bytes:bytes,diagnostic:error.localizedDescription)
        }
        start()
        if running == nil { stopped() }
    }

    private func stopped() {
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        dock?(nil,false)
        saveHistory()
        let resume = whenStopped
        whenStopped = nil
        resume?()
    }

    private func record(_ item: Transfer, _ outcome: TransferRecord.Outcome, bytes: Int64, diagnostic: String? = nil) {
        copies[item.id] = nil
        if let group = moves.removeValue(forKey:item.id) {
            group.remaining -= 1
            if group.remaining == 0, !group.completed.isEmpty { moved?(group.completed) }
        }
        let entry = TransferRecord(item:item,outcome:outcome,date:Date(),bytes:bytes,diagnostic:diagnostic)
        history.insert(entry,at:0)
        // Keep every failed item retryable for this session, even in a large selection.
        if history.count > 200 {
            let removed = history.removeLast()
            if removed.outcome == .failed || removed.item.partial != nil { earlierFailures.append(removed) }
        }
        scheduleSave()
        finished?(entry)
    }
}

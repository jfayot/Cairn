import SwiftUI

struct TransferInspector: View {
    @Environment(Browser.self) private var app
    @Bindable var manager: TransferManager
    @State private var failuresOnly = false
    @State private var clearing = false
    @State private var discarding: SSHPartial?
    @State private var restoring: LocalBackup?
    @State private var forgetting: LocalBackup?

    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text(tr("transfer.queue",["count":String(manager.pending.count)])).font(.headline)
                Spacer()
                icon(manager.paused ? "play.fill" : "pause.fill",
                     manager.paused ? tr("help.resume") : tr("help.pause")) {
                    manager.pauseQueue(!manager.paused)
                }
                if !manager.history.isEmpty {
                    icon(failuresOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                         tr("transfer.failuresOnly")) { failuresOnly.toggle() }
                        .foregroundStyle(failuresOnly ? Color.accentColor : Color.secondary)
                }
                Menu {
                    Toggle(tr("transfer.verify"),isOn:$manager.verifyCopies)
                    Toggle(tr("resume.mode"),isOn:$manager.preserveMode)
                    Picker(tr("resume.limit"),selection:$manager.sshLimit) {
                        Text(tr("resume.unlimited")).tag(0)
                        ForEach([1,2,5,10,25,50,100],id:\.self) { limit in
                            Text(String(limit) + " MiB/s").tag(limit)
                        }
                    }
                    Divider()
                    Button(tr("transfer.clear"),role:.destructive) { clearing = true }
                        .disabled(manager.history.isEmpty)
                } label: { Image(systemName:"ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(tr("transfer.options"))
            }
            if manager.paused {
                Label(tr("inspector.pause"),systemImage:"pause.circle").foregroundStyle(.orange)
            }
            if manager.sshLimit > 0 {
                Label("SSH · " + String(manager.sshLimit) + " MiB/s",systemImage:"speedometer").font(.caption)
            }
            if manager.verifyCopies {
                Label(tr("transfer.verify"),systemImage:"checkmark.shield").font(.caption).foregroundStyle(.secondary)
            }
            if let item = manager.running { current(item) }
            else if manager.pending.isEmpty {
                Text(tr("inspector.noTransfers")).foregroundStyle(.secondary)
            }
        }.padding(.horizontal,12)
        Divider()
        ScrollView {
            LazyVStack(alignment:.leading,spacing:10) {
                if !manager.backups.isEmpty, !failuresOnly {
                    DisclosureGroup(tr("guide.backups") + " (\(manager.backups.count))") {
                        ForEach(manager.backups) { backup in
                            backupRow(backup)
                            Divider()
                        }
                    }
                    Divider()
                }
                if !failuresOnly {
                    ForEach(manager.pending) { item in
                        waiting(item)
                        Divider()
                    }
                }
                if !manager.history.isEmpty {
                    HStack {
                        Text(tr("transfer.history")).font(.headline)
                        Spacer()
                    }
                    if failuresOnly { Text(tr("transfer.failuresOnly")).font(.caption).foregroundStyle(.secondary) }
                    ForEach(manager.history) { record in
                        if !failuresOnly || record.outcome == .failed {
                            history(record)
                            Divider()
                        }
                    }
                    ForEach(manager.earlierFailures) { record in
                        history(record)
                        Divider()
                    }
                }
            }.padding(.horizontal,12).padding(.bottom,10)
        }.frame(maxHeight:.infinity)
        .confirmationDialog(tr("backup.confirm"),isPresented:Binding(
            get:{ restoring != nil },set:{ if !$0 { restoring = nil } }
        ),titleVisibility:.visible,presenting:restoring) { backup in
            Button(tr("backup.restore")) { app.restore(backup) }.disabled(app.busy)
            Button(tr("action.cancel"),role:.cancel) {}
        } message: { backup in Text(backup.original.path + "\n\n" + tr("backup.detail")) }
        .confirmationDialog(tr("backup.forgetPrompt"),isPresented:Binding(
            get:{ forgetting != nil },set:{ if !$0 { forgetting = nil } }
        ),titleVisibility:.visible,presenting:forgetting) { backup in
            Button(tr("backup.remove"),role:.destructive) { manager.forget(backup) }
            Button(tr("action.cancel"),role:.cancel) {}
        } message: { backup in Text(backup.file.path) }
        .confirmationDialog(tr("transfer.confirmClear"),isPresented:$clearing,titleVisibility:.visible) {
            Button(tr("transfer.clear"),role:.destructive) { manager.clearHistory(); failuresOnly = false }
        } message: { Text(tr("resume.clearNote")) }
        .confirmationDialog(tr("resume.remove"),isPresented:Binding(
            get:{ discarding != nil },set:{ if !$0 { discarding = nil } }
        ),titleVisibility:.visible,presenting:discarding) { partial in
            Button(tr("resume.remove"),role:.destructive) {
                guard !manager.involves({ $0 == partial.destination }) else { return }
                app.work(tr("resume.remove"),{ try partial.discard() }) { manager.forget(partial) }
            }
            Button(tr("action.cancel"),role:.cancel) {}
        } message: { partial in Text(partial.stage.id) }
    }

    private func backupRow(_ backup: LocalBackup) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(backup.original.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Text(backup.original.deletingLastPathComponent().path).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(.secondary).help(backup.original.path)
            Text(backup.date,format:.dateTime.year().month().day().hour().minute().second())
                .foregroundStyle(.secondary)
            HStack {
                Button(tr("backup.restore")) { restoring = backup }.buttonStyle(.link).disabled(app.busy)
                Spacer()
                icon("magnifyingglass",tr("backup.reveal")) {
                    NSWorkspace.shared.activateFileViewerSelecting([backup.file])
                }
                icon("xmark.circle",tr("backup.forget")) { forgetting = backup }
            }
        }.font(.caption).help(backup.file.path)
    }

    private func icon(_ symbol: String,_ title: String, action: @escaping () -> Void) -> some View {
        Button(action:action) { Image(systemName:symbol).frame(width:19,height:19).contentShape(Rectangle()) }
            .buttonStyle(.borderless).accessibilityLabel(title).help(title)
    }

    private func route(_ item: Transfer) -> some View {
        VStack(alignment:.leading,spacing:2) {
            Text(item.source.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(item.source.id)
            Text("→ " + item.destination.id).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(item.destination.id)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func controls(_ item: Transfer) -> some View {
        let held = manager.held.contains(item.id)
        return HStack(spacing:4) {
            icon(held ? "play.fill" : "pause.fill",held ? tr("transfer.resume") : tr("transfer.pause")) {
                manager.toggleHold(item.id)
            }
            icon("xmark.circle",tr("help.removeTransfer")) { manager.cancel(item.id) }
        }
    }

    private var status: String {
        if manager.cancelling { return tr("transfer.stopping") }
        if manager.isHeld { return tr("transfer.paused") }
        switch manager.progress.phase {
        case .preparing: return tr("transfer.preparing")
        case .copying: return tr("transfer.copying")
        case .moving: return tr("transfer.moving")
        case .verifying: return tr("transfer.verifying")
        }
    }

    private func current(_ item: Transfer) -> some View {
        let value = manager.progress
        let speed = manager.rate.bytesPerSecond
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(status).foregroundStyle(manager.isHeld ? Color.orange : Color.accentColor).fontWeight(.medium)
                Spacer()
                controls(item).disabled(manager.cancelling)
            }
            route(item)
            if let fraction = value.fraction {
                ProgressView(value:fraction)
                HStack {
                    Text(formatBytes(value.processed) + " / " + formatBytes(value.expected))
                    Spacer()
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                }.font(.caption).monospacedDigit()
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            if !manager.isHeld && !manager.cancelling && speed > 0 {
                HStack {
                    Text(formatBytes(Int64(speed)) + "/s")
                    Spacer()
                    if let seconds = manager.rate.remaining(value) {
                        let time = Duration.seconds(seconds.rounded(.up)).formatted(.time(pattern:.hourMinuteSecond))
                        Text("≈ " + time).help(tr("transfer.remaining"))
                    }
                }.monospacedDigit().foregroundStyle(.secondary).font(.caption)
            }
        }
    }

    private func waiting(_ item: Transfer) -> some View {
        VStack(alignment:.leading,spacing:4) {
            route(item)
            HStack(spacing:4) {
                icon("chevron.up",tr("transfer.up")) { manager.reorder(item.id,by:-1) }
                    .disabled(manager.pending.first?.id == item.id)
                icon("chevron.down",tr("transfer.down")) { manager.reorder(item.id,by:1) }
                    .disabled(manager.pending.last?.id == item.id)
                if manager.held.contains(item.id) {
                    Image(systemName:"pause.circle.fill").foregroundStyle(.orange).accessibilityLabel(tr("transfer.paused"))
                } else {
                    Image(systemName:item.moving ? "arrow.right" : "doc.on.doc")
                        .foregroundStyle(.secondary).accessibilityLabel(item.moving ? tr("transfer.moving") : tr("transfer.copying"))
                }
                Spacer()
                controls(item)
            }
        }
    }

    private func history(_ entry: TransferRecord) -> some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                switch entry.outcome {
                case .completed:
                    Label(entry.item.verify ? tr("transfer.verified") : tr("transfer.completed"),
                          systemImage:entry.item.verify ? "checkmark.shield" : "checkmark.circle").foregroundStyle(.green)
                case .failed:
                    Label(tr("transfer.failed"),systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                case .cancelled:
                    Label(tr("transfer.cancelled"),systemImage:"xmark.circle").foregroundStyle(.secondary)
                case .skipped:
                    Label(tr("conflict.skipped"),systemImage:"forward.end").foregroundStyle(.secondary)
                }
                Spacer()
                if entry.outcome == .failed || entry.outcome == .cancelled {
                    Button(entry.item.partial == nil ? tr("transfer.retry") : tr("transfer.resume")) {
                        app.retry(entry.item)
                    }.buttonStyle(.link)
                        .disabled(manager.involves { $0 == entry.item.destination } || app.tasks > 0)
                }
            }
            route(entry.item)
            if let partial = entry.item.partial {
                HStack {
                    Label(tr("resume.saved"),systemImage:"arrow.triangle.2.circlepath").help(partial.stage.id)
                    Spacer()
                    icon("trash",tr("resume.remove")) { discarding = partial }
                        .disabled(manager.involves { $0 == entry.item.destination } || app.tasks > 0)
                }.font(.caption).foregroundStyle(.secondary)
            }
            if let message = entry.diagnostic {
                Text(message).font(.caption).textSelection(.enabled).lineLimit(4).help(message)
            }
            HStack {
                Text(entry.date,format:.dateTime.day().month().hour().minute())
                Spacer()
                if entry.bytes > 0 { Text(formatBytes(entry.bytes)) }
            }.font(.caption).foregroundStyle(.secondary)
        }.contextMenu {
            Button(tr("menu.copyPath")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.item.destination.id,forType:.string)
            }
        }
    }
}

// Install the custom tile only while work is running. Closing or hiding the
// browser does not own the transfer queue or its progress display.
@MainActor final class TransferDock: NSView {
    private var fraction: Double?
    private var paused = false

    static func display(_ value: TransferProgress?, paused: Bool) {
        let tile = NSApp.dockTile
        guard let value else {
            if tile.contentView is TransferDock { tile.contentView = nil; tile.display() }
            return
        }
        let view = tile.contentView as? TransferDock ?? TransferDock(frame:NSRect(origin:.zero,size:tile.size))
        view.fraction = value.fraction
        view.paused = paused
        if tile.contentView !== view { tile.contentView = view }
        tile.display()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage.draw(in:bounds)
        let bar = NSRect(x:bounds.width * 0.1,y:bounds.height * 0.12,width:bounds.width * 0.8,height:bounds.height * 0.1)
        let path = NSBezierPath(roundedRect:bar,xRadius:bar.height/2,yRadius:bar.height/2)
        NSColor.black.withAlphaComponent(0.75).setFill()
        path.fill()
        path.addClip()
        var fill = bar
        if let fraction { fill.size.width *= CGFloat(fraction) }
        else { fill.size.width *= 0.25; fill.origin.x += bar.width * 0.375 }
        (paused ? NSColor.systemOrange : NSColor.systemGreen).setFill()
        NSBezierPath(rect:fill).fill()
    }
}

@MainActor final class TransferAppDelegate: NSObject, NSApplicationDelegate {
    weak var browser: Browser?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let browser else { return .terminateNow }
        let alert = NSAlert()
        switch browser.quitState {
        case .ready: return .terminateNow
        case .editing,.busy:
            alert.messageText = browser.quitState == .editing ? tr("quit.draft") : tr("quit.busy")
            alert.addButton(withTitle:tr("transfer.stay"))
            alert.runModal()
            return .terminateCancel
        case .transfers: break
        }
        alert.messageText = tr("transfer.quit")
        alert.informativeText = tr("transfer.quitDetail")
        alert.addButton(withTitle:tr("transfer.stay"))
        alert.addButton(withTitle:tr("transfer.quitCancel"))
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        DispatchQueue.main.async {
            browser.transfers.stopAll { sender.reply(toApplicationShouldTerminate:browser.quitState == .ready) }
        }
        return .terminateLater
    }
}

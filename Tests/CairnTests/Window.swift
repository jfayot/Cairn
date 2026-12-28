import Testing
import SwiftUI
@testable import Cairn

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_SNAPSHOT"] != nil))
@MainActor func windowSnapshot() async throws {
    let output = try #require(ProcessInfo.processInfo.environment["CAIRN_SNAPSHOT"])
    _ = NSApplication.shared
    let model = Browser()
    let sidebar = model.sidebar
    defer { model.sidebar = sidebar }
    // Keep saved favorites and mounted volume names out of public screenshots.
    model.sidebar = false
    let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    model.left.go(Place(root.path))
    model.right.go(Place(root.appendingPathComponent("Sources/Cairn").path))
    await model.left.task?.value
    await model.right.task?.value
    let localization = Localization.shared
    let original = localization.language
    defer { localization.language = original }
    localization.language = "en"
    let view = NSHostingView(rootView: MainView().environment(model))
    let bounds = NSRect(x:0,y:0,width:1500,height:670)
    let window = NSWindow(contentRect:bounds,styleMask:[.titled,.resizable,.closable],backing:.buffered,defer:false)
    window.contentView = view
    view.frame = bounds
    view.layoutSubtreeIfNeeded()
    try await Task.sleep(for:.milliseconds(500))
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in:view.bounds))
    view.cacheDisplay(in:view.bounds,to:bitmap)
    let bytes = try #require(bitmap.representation(using:.png,properties:[:]))
    try bytes.write(to:URL(fileURLWithPath:output))
    #expect(!model.right.visible.isEmpty)
    let list = try #require(tables(in:view).first(where: { $0.numberOfColumns > 1 }))
    #expect(list.tableColumns.first?.title == "Name")
    #expect(list.tableColumns.contains { $0.title == "Kind" })
    let item = try #require(model.right.visible.first)
    model.right.selection = [item.id]
    localization.language = "fr"
    try await Task.sleep(for:.milliseconds(250))
    #expect(list.tableColumns.first?.title == "Nom")
    #expect(list.tableColumns.contains { $0.title == "Type" })
    #expect(model.right.selection == [item.id])
    localization.language = "en"
    try await Task.sleep(for:.milliseconds(250))
    #expect(list.tableColumns.first?.title == "Name")
    window.orderOut(nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_CLICKS"] == "1"))
@MainActor func selectionClicks() throws {
    let policy = NSApplication.shared.activationPolicy()
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    defer { NSApp.setActivationPolicy(policy) }
    let sandbox = try Sandbox()
    defer { sandbox.clean() }
    let model = Browser()
    model.sidebar = false
    for (pane,root) in [(model.left,sandbox.a),(model.right,sandbox.b)] {
        pane.tabs[0].place = root
        for name in ["Alpha","Bravo","Charlie"] { try Storage.mkdir(root.child(name)) }
        pane.rows = try Storage.list(root,hidden:false)
    }
    let view = NSHostingView(rootView:MainView().environment(model))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1160,height:670),styleMask:[.titled,.resizable],
                          backing:.buffered,defer:false)
    window.contentView = view
    window.alphaValue = 0
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps:true)
    defer { window.orderOut(nil) }
    waitForKeyWindow(window)
    try #require(window.isKeyWindow)
    view.layoutSubtreeIfNeeded()
    let lists = tables(in:view).filter { $0.numberOfColumns > 1 }.sorted { $0.convert(.zero,to:nil).x < $1.convert(.zero,to:nil).x }
    try #require(lists.count == 2)
    func position(_ table: NSTableView, _ row: Int, _ offset: CGFloat) -> NSPoint {
        let cell = table.frameOfCell(atColumn:0,row:row)
        return table.convert(NSPoint(x:cell.minX + offset,y:cell.midY),to:nil)
    }
    try click(window,at:position(lists[0],0,12),drift:1)
    #expect(model.left.selection == [sandbox.a.child("Alpha").id])
    try click(window,at:position(lists[1],1,38),drift:2)
    #expect(!model.isLeft)
    #expect(model.right.selection == [sandbox.b.child("Bravo").id])
    try click(window,at:position(lists[1],2,150),flags:.command)
    #expect(model.right.selection == [sandbox.b.child("Bravo").id,sandbox.b.child("Charlie").id])
    let folder = position(lists[1],0,38)
    try click(window,at:folder)
    try click(window,at:folder,count:2)
    #expect(model.right.current == sandbox.b.child("Alpha"))
    model.right.task?.cancel()

    model.left.mode = .grid
    RunLoop.current.run(until:Date(timeIntervalSinceNow:0.15))
    let first = view.convert(NSPoint(x:60,y:115),to:nil)
    let second = view.convert(NSPoint(x:170,y:115),to:nil)
    try click(window,at:second,drift:1)
    #expect(model.isLeft)
    #expect(model.left.selection == [sandbox.a.child("Bravo").id])
    try click(window,at:first,flags:.command)
    #expect(model.left.selection == [sandbox.a.child("Alpha").id,sandbox.a.child("Bravo").id])
    try click(window,at:second)
    #expect(model.left.current == sandbox.a)
    try click(window,at:second,count:2)
    #expect(model.left.current == sandbox.a.child("Bravo"))
    #expect(model.left.selection.isEmpty)
    model.left.task?.cancel()
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_CLICKS"] == "1"))
@MainActor func renameClicks() throws {
    _ = NSApplication.shared
    let sandbox = try Sandbox()
    defer { sandbox.clean() }
    let model = Browser()
    model.transfers.pauseQueue(true)
    let pane = model.active, folder = sandbox.a.child("Folder.1"), file = sandbox.a.child("Résumé.txt")
    try Storage.mkdir(folder)
    try sandbox.write(file)
    pane.tabs = [Tab(place:sandbox.a)]
    pane.index = 0
    pane.mode = .list
    pane.rows = try Storage.list(sandbox.a,hidden:false)
    let view = NSHostingView(rootView:PaneView(pane:pane).environment(model))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:650,height:410),styleMask:[.titled,.resizable],
                          backing:.buffered,defer:false)
    window.contentView = view
    window.alphaValue = 0
    window.makeKeyAndOrderFront(nil)
    settle(0.15)
    let policy = NSApp.activationPolicy()
    NSApp.setActivationPolicy(.accessory)
    defer { NSApp.setActivationPolicy(policy) }
    NSApp.activate(ignoringOtherApps:true)
    defer { window.orderOut(nil); pane.stopLoading() }
    waitForKeyWindow(window)
    try #require(window.isKeyWindow)
    view.layoutSubtreeIfNeeded()
    func point(_ row: Int, _ offset: CGFloat = 38) throws -> NSPoint {
        let table = try #require(tables(in:view).first { $0.numberOfColumns > 1 })
        let cell = table.frameOfCell(atColumn:0,row:row)
        return table.convert(NSPoint(x:cell.minX + offset,y:cell.midY),to:nil)
    }
    func settle(_ delay: TimeInterval = NSEvent.doubleClickInterval + 0.15) {
        RunLoop.current.run(until:Date(timeIntervalSinceNow:delay))
    }
    func expectNoEditor(line: Int = #line) {
        settle()
        #expect(!(window.firstResponder is NSTextView), "Unexpected editor on line \(line)")
    }
    func edit(_ location: NSPoint) throws -> NSTextView {
        try click(window,at:location,drift:1)
        settle()
        return try #require(window.firstResponder as? NSTextView)
    }

    // Neither selecting nor interrupting a pending click should edit the item.
    try click(window,at:point(1))
    expectNoEditor()
    #expect(pane.selection == [file.id])
    try click(window,at:point(1))
    try click(window,at:point(1,12))
    expectNoEditor()
    try click(window,at:point(1),flags:.shift)
    expectNoEditor()
    try click(window,at:point(0),flags:.command)
    #expect(pane.selection == [file.id,folder.id])
    try click(window,at:point(1))
    expectNoEditor()
    pane.selection = [file.id]
    settle(0.1)
    try click(window,at:point(1))
    try click(window,at:point(0))
    expectNoEditor()

    // Replace the selected stem and commit exactly once with Return.
    try click(window,at:point(1))
    let editor = try edit(point(1))
    #expect(editor.string == file.title)
    #expect((editor.string as NSString).substring(with:editor.selectedRange()) == "Résumé")
    editor.insertText("New name",replacementRange:editor.selectedRange())
    try key(window,36,"\r")
    settle(0.1)
    #expect(!(window.firstResponder is NSTextView))
    #expect(model.transfers.pending.count == 1)
    #expect(model.transfers.pending.first?.source == file)
    #expect(model.transfers.pending.first?.destination == sandbox.a.child("New name.txt"))
    #expect(model.transfers.pending.first?.moving == true)

    pane.mode = .columns
    settle(0.15)
    try click(window,at:point(0))
    let folderEditor = try edit(point(0))
    #expect(folderEditor.selectedRange().length == folder.title.utf16.count)
    folderEditor.insertText("Draft",replacementRange:folderEditor.selectedRange())
    try key(window,53,"\u{1B}")
    settle(0.1)
    #expect(!(window.firstResponder is NSTextView))
    #expect(model.transfers.pending.count == 1)

    try click(window,at:point(0))
    try click(window,at:point(0),count:2)
    expectNoEditor()
    #expect(pane.current == folder)
    pane.stopLoading()
    pane.tabs = [Tab(place:sandbox.a)]
    pane.rows = try Storage.list(sandbox.a,hidden:false)

    pane.mode = .grid
    settle(0.15)
    let density = Density(rawValue:UserDefaults.standard.object(forKey:"density") as? Int ?? 1) ?? .normal
    let name = view.convert(NSPoint(x:62,y:95 + density.gridIcon),to:nil)
    try click(window,at:name)
    expectNoEditor()
    #expect(pane.selection == [folder.id])
    try click(window,at:name,flags:.command)
    #expect(pane.selection.isEmpty)
    try click(window,at:name,drift:1)
    #expect(pane.selection == [folder.id])
    try click(window,at:name,drift:20)
    expectNoEditor()
    _ = try edit(name)
    try click(window,at:view.convert(NSPoint(x:450,y:280),to:nil))
    #expect(!(window.firstResponder is NSTextView))
    #expect(model.transfers.pending.count == 1)
    // Clicking another tile saves the original entry, even as the selection changes.
    let gridEditor = try edit(name)
    #expect(gridEditor.string == folder.title)
    gridEditor.insertText("Renamed",replacementRange:gridEditor.selectedRange())
    try click(window,at:view.convert(NSPoint(x:165,y:100),to:nil))
    #expect(pane.selection == [file.id])
    #expect(model.transfers.pending.count == 2)
    #expect(model.transfers.pending.last?.source == folder)
    #expect(model.transfers.pending.last?.destination == sandbox.a.child("Renamed"))
    try click(window,at:name)
    try click(window,at:name)
    try click(window,at:name,count:2)
    expectNoEditor()
    #expect(pane.current == folder)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_CLICKS"] == "1"))
@MainActor func folderDoubleClick() throws {
    _ = NSApplication.shared
    let sandbox = try Sandbox()
    defer { sandbox.clean() }
    let model = Browser()
    let pane = model.active, folder = sandbox.a.child("Folder"), file = folder.child("inside.txt")
    try Storage.mkdir(folder)
    try sandbox.write(file)
    for i in 1...40 { try sandbox.write(sandbox.a.child("Sample \(i)")) }
    pane.index = 0
    pane.tabs = [Tab(place:sandbox.a)]
    pane.mode = .list
    let parentRows = try Storage.list(sandbox.a,hidden:false)
    let children = try Storage.list(folder,hidden:false)
    pane.rows = parentRows
    let view = NSHostingView(rootView:PaneView(pane:pane).environment(model))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:650,height:410),styleMask:[.titled,.resizable],
                          backing:.buffered,defer:false)
    window.contentView = view
    window.alphaValue = 0
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil); pane.stopLoading() }
    RunLoop.current.run(until:Date(timeIntervalSinceNow:0.15))
    let policy = NSApp.activationPolicy()
    NSApp.setActivationPolicy(.accessory)
    defer { NSApp.setActivationPolicy(policy) }
    NSApp.activate(ignoringOtherApps:true)
    waitForKeyWindow(window)
    try #require(window.isKeyWindow)
    // Load both sets of rows before the next layout pass, as on a fast local disk.
    // Retain the old table through layout so SwiftUI also processes its outgoing rows.
    for mode in [Mode.list,.columns,.list] {
        pane.mode = mode
        RunLoop.current.run(until:Date(timeIntervalSinceNow:0.1))
        let table = try #require(tables(in:view).first { $0.numberOfColumns > 1 })
        let cell = table.frameOfCell(atColumn:0,row:0)
        let point = table.convert(NSPoint(x:cell.minX+38,y:cell.midY),to:nil)
        try click(window,at:point)
        #expect(pane.selection == [folder.id])
        try click(window,at:point,count:2,settle:false)
        try #require(pane.current == folder)
        pane.stopLoading()
        pane.rows = children
        RunLoop.current.run(until:Date(timeIntervalSinceNow:0.15))
        view.layoutSubtreeIfNeeded()
        #expect(pane.visible.map(\.id) == [file.id])
        #expect(tables(in:view).first { $0.numberOfColumns > 1 }?.numberOfRows == 1)
        #expect(pane.selection.isEmpty)
        #expect(!(window.firstResponder is NSTextView))
        withExtendedLifetime(table) {}
        pane.back()
        pane.stopLoading()
        pane.rows = parentRows
        RunLoop.current.run(until:Date(timeIntervalSinceNow:0.15))
        view.layoutSubtreeIfNeeded()
        #expect(tables(in:view).first { $0.numberOfColumns > 1 }?.numberOfRows == parentRows.count)
    }
}

@MainActor func tables(in view: NSView) -> [NSTableView] {
    if let table = view as? NSTableView { return [table] }
    return view.subviews.flatMap { tables(in:$0) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_CLICKS"] == "1"))
@MainActor func gridMenuClicks() throws {
    let policy = NSApplication.shared.activationPolicy()
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    defer { NSApp.setActivationPolicy(policy) }
    let sandbox = try Sandbox()
    defer { sandbox.clean() }
    let first = sandbox.a.child("Alpha"), second = sandbox.a.child("Bravo")
    try Storage.mkdir(first)
    try Storage.mkdir(second)
    let model = Browser()
    let pane = model.active
    defer { pane.stopLoading() }
    pane.index = 0
    pane.tabs = [Tab(place:sandbox.a)]
    pane.mode = .grid
    pane.sortOrder = [EntrySort(.name)]
    pane.rows = try Storage.list(sandbox.a,hidden:false)
    pane.selection = [first.id,second.id]
    let view = NSHostingView(rootView:PaneView(pane:pane).environment(model))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:650,height:410),styleMask:[.titled,.resizable],
                          backing:.buffered,defer:false)
    window.contentView = view
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps:true)
    defer { window.orderOut(nil) }
    waitForKeyWindow(window)
    try #require(window.isKeyWindow)
    view.layoutSubtreeIfNeeded()
    let point = view.convert(NSPoint(x:165,y:100),to:nil)

    func choose(_ title: String) throws {
        // Dismiss the menu after AppKit enters its tracking loop, then invoke its real action.
        @MainActor final class Capture { var menu: NSMenu? }
        let captured = Capture()
        let observer = NotificationCenter.default.addObserver(forName:NSMenu.didBeginTrackingNotification,object:nil,queue:.main) { note in
            MainActor.assumeIsolated {
                captured.menu = note.object as? NSMenu
                let timer = Timer(timeInterval:0.1,repeats:false) { _ in
                    MainActor.assumeIsolated { captured.menu?.cancelTracking() }
                }
                RunLoop.current.add(timer,forMode:.eventTracking)
                RunLoop.current.add(timer,forMode:.common)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let now = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:now,
                windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,
                pressure:type == .rightMouseDown ? 1 : 0)
        }
        NSApp.postEvent(try #require(event(.rightMouseUp)),atStart:true)
        NSApp.sendEvent(try #require(event(.rightMouseDown)))
        let menu = try #require(captured.menu)
        let index = menu.indexOfItem(withTitle:title)
        try #require(index >= 0)
        menu.performActionForItem(at:index)
        RunLoop.current.run(until:Date(timeIntervalSinceNow:0.1))
    }

    try choose(tr("menu.rename"))
    #expect(model.dialog == .multi)
    #expect(pane.selection == [first.id,second.id])
    model.dialog = nil
    try choose(tr("menu.openNewTab"))
    #expect(pane.tabs.count == 2)
    #expect(pane.current == second)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_CLICKS"] == "1"))
@MainActor func dragClicks() throws {
    let policy = NSApplication.shared.activationPolicy()
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    defer { NSApp.setActivationPolicy(policy) }
    for remote in [false,true] {
        try checkDrag(remote:remote,mode:.list)
        try checkDrag(remote:remote,mode:.grid)
    }
}

@MainActor private func checkDrag(remote: Bool, mode: Mode) throws {
    let sandbox = try Sandbox()
    defer { sandbox.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    manager.pauseQueue(true)
    let model = Browser(manager:manager)
    let layout = (model.sidebar,model.dual,model.stacked,model.isLeft)
    defer { (model.sidebar,model.dual,model.stacked,model.isLeft) = layout }
    model.sidebar = mode == .list
    model.dual = true
    model.stacked = false
    let root = remote ? Place("/remote",on:"sftp://example.test") : sandbox.a
    let names = mode == .grid ? ["Alpha.txt","Bravo.txt","Charlie.txt"] : ["Alpha.txt"]
    let sources = names.map(root.child)
    if remote {
        model.left.rows = sources.map { Entry(place:$0,folder:false) }
    } else {
        for file in sources { try sandbox.write(file,"dragged") }
        model.left.rows = try Storage.list(sandbox.a,hidden:false)
    }
    try sandbox.write(sandbox.b.child("Target.txt"),"existing")
    model.left.tabs[model.left.index].place = sandbox.a
    model.left.mode = mode
    model.left.sortOrder = [EntrySort(.name)]
    model.right.tabs[model.right.index].place = sandbox.b
    model.right.mode = .list
    model.right.rows = try Storage.list(sandbox.b,hidden:false)
    let view = NSHostingView(rootView:MainView().environment(model))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1160,height:670),styleMask:[.titled,.resizable],
                          backing:.buffered,defer:false)
    window.contentView = view
    window.alphaValue = 1
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps:true)
    defer { window.orderOut(nil) }
    waitForKeyWindow(window)
    try #require(window.isKeyWindow)
    view.layoutSubtreeIfNeeded()
    let lists = tables(in:view).filter { $0.numberOfColumns > 1 }.sorted { $0.convert(.zero,to:nil).x < $1.convert(.zero,to:nil).x }
    try #require(lists.count == (mode == .grid ? 1 : 2))
    func position(_ table: NSTableView, _ row: Int, _ offset: CGFloat) -> NSPoint {
        let cell = table.frameOfCell(atColumn:0,row:row)
        return table.convert(NSPoint(x:cell.minX + offset,y:cell.midY),to:nil)
    }
    let selected = sources.prefix(2)
    model.left.selection = Set(selected.map(\.id))
    RunLoop.current.run(until:Date(timeIntervalSinceNow:0.2))
    let start = mode == .grid ? view.convert(NSPoint(x:55,y:110),to:nil) : position(lists[0],0,45)
    let end = position(try #require(lists.last),0,80)
    try drag(window,from:start,to:end)
    #expect(manager.pending.count == selected.count)
    #expect(Set(manager.pending.map(\.source)) == Set(selected))
    if mode == .grid {
        // A subsequent drag outside the selection should only copy the tile under the pointer.
        model.left.selection = Set(sources.dropFirst().map(\.id))
        RunLoop.current.run(until:Date(timeIntervalSinceNow:0.2))
        try drag(window,from:start,to:end)
        #expect(manager.pending.count == selected.count + 1)
        #expect(manager.pending.last?.source == sources[0])
    }
    #expect(manager.pending.allSatisfy { !$0.moving && $0.destination == sandbox.b.child($0.source.title) })
}

@MainActor private func drag(_ window: NSWindow, from start: NSPoint, to end: NSPoint) throws {
    let now = ProcessInfo.processInfo.systemUptime
    func event(_ type: NSEvent.EventType, _ point: NSPoint, _ delay: TimeInterval) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:now + delay,
            windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,
            pressure:type == .leftMouseUp ? 0 : 0.5))
    }
    let steps = 20
    let up = try event(.leftMouseUp,end,0.5)
    var events = [try event(.leftMouseDown,start,0.01)]
    for i in 1...steps {
        let t = CGFloat(i) / CGFloat(steps)
        let p = NSPoint(x:start.x + (end.x - start.x)*t,y:start.y + (end.y - start.y)*t)
        events.append(try event(.leftMouseDragged,p,0.01 + 0.01*Double(i)))
    }
    events.append(up)
    let unblock = { @MainActor in NSApp.postEvent(up,atStart:true) }
    let timeout = Timer(timeInterval:0.5,repeats:false) { _ in MainActor.assumeIsolated { unblock() } }
    RunLoop.current.add(timeout,forMode:.eventTracking)
    RunLoop.current.add(timeout,forMode:.default)
    defer { timeout.invalidate() }
    for e in events.reversed() { NSApp.postEvent(e,atStart:true) }
    while let next = NSApp.nextEvent(matching:[.leftMouseDown,.leftMouseDragged,.leftMouseUp],
                                     until:.distantPast,inMode:.default,dequeue:true) {
        NSApp.sendEvent(next)
        RunLoop.current.run(until:Date(timeIntervalSinceNow:0.005))
    }
}

@MainActor private func key(_ window: NSWindow, _ code: UInt16,_ characters: String) throws {
    let event = try #require(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],
        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
        characters:characters,charactersIgnoringModifiers:characters,isARepeat:false,keyCode:code))
    NSApp.sendEvent(event)
}

@MainActor private func click(_ window: NSWindow, at point: NSPoint, drift: CGFloat = 0,
                              flags: NSEvent.ModifierFlags = [], count: Int = 1, settle: Bool = true) throws {
    let now = ProcessInfo.processInfo.systemUptime
    func event(_ type: NSEvent.EventType, after delay: TimeInterval) throws -> NSEvent {
        let x = point.x + (type == .leftMouseDown ? 0 : drift)
        return try #require(NSEvent.mouseEvent(with:type, location:NSPoint(x:x,y:point.y), modifierFlags:flags,
            timestamp:now + delay, windowNumber:window.windowNumber, context:nil, eventNumber:1,
            clickCount:count, pressure:type == .leftMouseDown ? 1 : 0))
    }
    let up = try event(.leftMouseUp,after:0.02)

    // If a gesture swallows mouseUp, NSTableView waits for another click in its tracking loop.
    let unblock = { @MainActor in
        Issue.record("The table is waiting for a second mouse-up event.")
        NSApp.postEvent(up,atStart:true)
    }
    let timeout = Timer(timeInterval:0.5,repeats:false) { _ in MainActor.assumeIsolated { unblock() } }
    RunLoop.current.add(timeout,forMode:.eventTracking)
    defer { timeout.invalidate() }

    // Queue the complete click before mouseDown starts AppKit's nested event loop.
    NSApp.postEvent(up,atStart:true)
    if drift != 0 { NSApp.postEvent(try event(.leftMouseDragged,after:0.01),atStart:true) }
    NSApp.postEvent(try event(.leftMouseDown,after:0),atStart:true)
    while let next = NSApp.nextEvent(matching:[.leftMouseDown,.leftMouseDragged,.leftMouseUp],
                                      until:.distantPast,inMode:.default,dequeue:true) {
        NSApp.sendEvent(next)
    }
    if settle { RunLoop.current.run(until:Date(timeIntervalSinceNow:0.05)) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_CLICKS"] == "1"))
@MainActor func treeClicks() async throws {
    _ = NSApplication.shared
    let sandbox = try Sandbox()
    defer { sandbox.clean() }
    let model = Browser()
    model.hiddenFavorites = PresetFavorites.all.map(\.id)
    model.favorites = []
    model.spaces = []
    let root = sandbox.a, child = root.child("Projects"), deep = child.child("Cairn")
    try Storage.mkdir(child)
    try Storage.mkdir(deep)
    var nested = [root,child,deep]
    for level in 3...12 {
        let next = nested[level - 1].child("Level \(level)")
        try Storage.mkdir(next)
        nested.append(next)
    }
    for i in 1...40 { try Storage.mkdir(root.child("Sample \(i)")) }
    let last = root.child("Sample 40")
    let original = model.isLeft, sidebar = model.sidebar, showTree = model.showTree
    defer { model.isLeft = original; model.sidebar = sidebar; model.showTree = showTree }
    model.treeVisible = true
    model.active.index = 0
    model.active.tabs = [Tab(place:root)]
    model.active.rows = try Storage.list(root,hidden:false)
    model.other.tabs = [Tab(place:deep),Tab(place:last),Tab(place:nested[12])]
    model.other.index = 1
    model.active.mode = .list
    let pane = model.active
    let volume = MountedVolume(url:root.url!,name:"Test Disk",kind:.fixed,mountID:nil)
    let view = NSHostingView(rootView:HStack {
        Sidebar(locations:{ ([volume],nil) }).frame(width:240)
        PaneView(pane:pane)
    }.environment(model))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:900,height:520),styleMask:[.titled,.resizable],
                          backing:.buffered,defer:false)
    window.contentView = view
    window.alphaValue = 0
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil); pane.stopLoading(); model.tree.pause() }
    func waitForCursor(_ place: Place) async throws {
        for _ in 0..<100 {
            if model.tree.cursor == place { return }
            try await Task.sleep(for:.milliseconds(20))
        }
        try #require(model.tree.cursor == place)
    }
    try await waitForCursor(root)
    model.isLeft.toggle()
    try await waitForCursor(last)
    let table = try #require(tables(in:view).first(where:{ $0.numberOfColumns == 1 }))
    try await Task.sleep(for:.milliseconds(150))
    #expect(table.visibleRect.intersects(table.rect(ofRow:2 + model.tree.rows.count - 1)))
    model.active.index = 0
    try await waitForCursor(deep)
    #expect(model.tree.expanded == [root,child])
    let expandedCount = table.numberOfRows
    model.treeVisible = false
    try await Task.sleep(for:.milliseconds(150))
    #expect(model.sidebar && !model.treeVisible)
    #expect(!Browser().showTree)
    #expect(model.tree.loading.isEmpty && model.left.tree == nil && model.right.tree == nil)
    #expect(table.numberOfRows == expandedCount - model.tree.rows.count + 1)
    #expect(model.active.current == deep && model.active.tabs[0].past.isEmpty)
    model.active.index = 2
    model.sidebar = false
    model.treeVisible = true
    #expect(model.sidebar)
    try await waitForCursor(nested[12])
    #expect(Browser().showTree)
    #expect(model.tree.rows.prefix(13).map(\.depth) == Array(0...12))
    model.active.index = 0
    try await waitForCursor(deep)
    model.isLeft.toggle()
    try await waitForCursor(root)
    let policy = NSApp.activationPolicy()
    NSApp.setActivationPolicy(.accessory)
    defer { NSApp.setActivationPolicy(policy) }
    NSApp.activate(ignoringOtherApps:true)
    waitForKeyWindow(window)
    try #require(window.isKeyWindow)
    view.layoutSubtreeIfNeeded()
    func point(_ row: Int, _ offset: CGFloat) -> NSPoint {
        let rect = table.frameOfCell(atColumn:0,row:row)
        return table.convert(NSPoint(x:rect.minX + offset,y:rect.midY),to:nil)
    }
    let index = 2 // Favorites and Locations headers precede the test disk.
    // At 240 pt wide the tenth disclosure is well past the former 77 pt cap.
    try click(window,at:point(index+10,105))
    #expect(!model.tree.expanded.contains(nested[10]))
    #expect(model.tree.expanded.contains(nested[9]))
    #expect(pane.current == root)
    try click(window,at:point(index+1,60))
    #expect(pane.current == child)
    #expect(model.tree.focused)
    try key(window,124,"\u{F703}")
    #expect(model.tree.cursor == deep && pane.current == child)
    try key(window,126,"\u{F700}")
    #expect(model.tree.cursor == child)
    try key(window,125,"\u{F701}")
    #expect(model.tree.cursor == deep)
    try key(window,123,"\u{F702}")
    #expect(model.tree.cursor == deep && !model.tree.expanded.contains(deep))
    try key(window,123,"\u{F702}")
    #expect(model.tree.cursor == child)
    try key(window,124,"\u{F703}")
    try key(window,36,"\r")
    #expect(pane.current == deep)
    #expect(pane.tabs[0].past == [root,child])
    try click(window,at:point(index+1,60))
    try click(window,at:point(index+1,60),count:2)
    #expect(!model.tree.expanded.contains(child))
    #expect(pane.tabs[0].past == [root,child,deep])
    try click(window,at:point(index,12))
    #expect(!model.tree.expanded.contains(root))
    #expect(pane.current == child)
    #expect(model.other.current == deep)
}

@MainActor private func waitForKeyWindow(_ window: NSWindow) {
    let deadline = Date(timeIntervalSinceNow:2)
    while !window.isKeyWindow && Date() < deadline {
        if let event = NSApp.nextEvent(matching:.any,until:deadline,inMode:.default,dequeue:true) {
            NSApp.sendEvent(event)
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_CLICKS"] == "1"))
@MainActor func terminalWindow() async throws {
    _ = NSApplication.shared
    let sandbox = try Sandbox()
    defer { sandbox.clean() }
    let model = Browser()
    let shell = model.shell
    let original = (model.dual,model.stacked,model.sidebar,model.inspector,shell.follow)
    defer {
        shell.stop()
        (model.dual,model.stacked,model.sidebar,model.inspector,shell.follow) = original
    }
    model.sidebar = false
    model.inspector = false
    model.dual = true
    model.stacked = false
    model.active.tabs = [Tab(place:sandbox.a)]
    model.active.index = 0
    model.other.tabs = [Tab(place:sandbox.b)]
    model.other.index = 0
    shell.follow = .active
    func root(_ scheme: ColorScheme) -> some View {
        MainView().environment(model).environment(\.colorScheme,scheme)
    }
    let view = NSHostingView(rootView:root(.light))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1160,height:670),styleMask:[.titled,.resizable],
                          backing:.buffered,defer:false)
    window.contentView = view
    defer { window.orderOut(nil) }
    view.layoutSubtreeIfNeeded()
    #expect(shell.view == nil)
    shell.start(in:model,environment:["HOME":sandbox.dir.path,"PATH":"/usr/bin:/bin"])
    shell.expanded = true
    let terminal = try #require(shell.view)
    let pid = terminal.process.shellPid
    try await waitForShell { shell.status == .ready && window.firstResponder === terminal }
    #expect(terminal.effectiveAppearance.name == .aqua)
    view.rootView = root(.dark)
    try await waitForShell { terminal.effectiveAppearance.name == .darkAqua }
    #expect(terminal.bounds.height > 80)
    #expect(terminal.bounds.width > 1100)
    terminal.send(txt:"export FOLD_TEST=running\r")
    shell.expanded = false
    try await waitForShell { terminal.window == nil }
    #expect(terminal.process.running)
    shell.follow = .pinned(model.other.tabs[0].id)
    try await Task.sleep(for:.milliseconds(200))
    shell.expanded = true
    try await waitForShell { window.firstResponder === terminal }
    #expect(terminal.process.shellPid == pid)
    terminal.send(txt:"print -r -- \"$FOLD_TEST:$PWD\" > ~/folded\r")
    let log = sandbox.dir.appendingPathComponent("folded")
    try await waitForShell { (try? String(contentsOf:log,encoding:.utf8)) == "running:\(sandbox.b.path)\n" }
    terminal.send(txt:"/usr/bin/vim -Nu NONE -n -i NONE\r")
    try await waitForShell { terminal.terminalInputStateSnapshot()?.isAlternateBuffer == true }
    shell.follow = .active
    try await waitForShell { shell.status == .pending }
    model.stacked = true
    window.setContentSize(NSSize(width:860,height:490))
    try await Task.sleep(for:.milliseconds(250))
    #expect(terminal.bounds.height > 60 && terminal.bounds.height <= 150)
    #expect(shell.status == .pending)
    terminal.send(txt:":q!\r")
    try await waitForShell { terminal.terminalInputStateSnapshot()?.isAlternateBuffer == false && shell.status == .ready }
    terminal.send(txt:"pwd > ~/folded\r")
    try await waitForShell { (try? String(contentsOf:log,encoding:.utf8)) == sandbox.a.path + "\n" }
    model.dual = false
    try await Task.sleep(for:.milliseconds(250))
    #expect(terminal.bounds.height > 80)
    #expect(terminal.process.shellPid == pid)
    terminal.send(txt:"exit\r")
    try await waitForShell { shell.exited }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_CLICKS"] == "1"))
@MainActor func conflictWindow() async throws {
    _ = NSApplication.shared
    let s = try Sandbox(); defer { s.clean() }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let manager = TransferManager(defaults:defaults)
    let model = Browser(manager:manager)
    let layout = (model.sidebar,model.inspector)
    defer { (model.sidebar,model.inspector) = layout }
    model.sidebar = false
    model.inspector = false
    model.active.tabs = [Tab(place:s.a)]
    model.active.index = 0
    model.other.tabs = [Tab(place:s.b)]
    model.other.index = 0
    let file = s.a.child("Notes.txt")
    try s.write(file,"new")
    try s.write(s.b.child("Notes.txt"),"old")
    model.active.rows = try Storage.list(s.a,hidden:false)
    model.active.selection = [file.id]
    let view = NSHostingView(rootView:MainView().environment(model))
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1160,height:670),styleMask:[.titled,.resizable],
                          backing:.buffered,defer:false)
    window.contentView = view
    window.alphaValue = 0
    window.orderFront(nil)
    defer { manager.stopAll {}; window.orderOut(nil) }
    view.layoutSubtreeIfNeeded()
    model.send(false)
    try await waitForShell { manager.conflict != nil && window.attachedSheet != nil }
    let conflict = try #require(manager.conflict)
    manager.resolve(conflict.id,.keepBoth,all:false)
    try await waitForShell { !manager.hasWork && window.attachedSheet == nil }
    #expect(manager.history.first?.outcome == .completed)
    #expect(try Storage.exists(s.b.child("Notes \(tr("duplicate.copy")).txt")))
    let undo = try #require(model.undoManager)
    #expect(window.undoManager === undo)
    #expect(model.renameInline(Entry(place:file,folder:false),to:"Renamed.txt"))
    try await waitForShell { !manager.hasWork && undo.canUndo }
    undo.undo()
    try await waitForShell { !model.busy }
    #expect(try Storage.exists(file))
    #expect(try !Storage.exists(s.a.child("Renamed.txt")))
}

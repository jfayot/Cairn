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
    let deadline = Date(timeIntervalSinceNow:2)
    while !window.isKeyWindow && Date() < deadline {
        if let event = NSApp.nextEvent(matching:.any,until:deadline,inMode:.default,dequeue:true) {
            NSApp.sendEvent(event)
        }
    }
    try #require(window.isKeyWindow)
    view.layoutSubtreeIfNeeded()
    let lists = tables(in:view).sorted { $0.convert(.zero,to:nil).x < $1.convert(.zero,to:nil).x }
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

@MainActor private func tables(in view: NSView) -> [NSTableView] {
    if let table = view as? NSTableView { return [table] }
    return view.subviews.flatMap { tables(in:$0) }
}

@MainActor private func click(_ window: NSWindow, at point: NSPoint, drift: CGFloat = 0,
                              flags: NSEvent.ModifierFlags = [], count: Int = 1) throws {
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
    RunLoop.current.run(until:Date(timeIntervalSinceNow:0.05))
}

import Foundation
import Testing
@testable import Cairn

@Test func removableMediaEligibility() {
    let url = URL(fileURLWithPath:"/Volumes/Camera")
    #expect(MountedVolume.eligible(url,local:true,removable:true,ejectable:false,internalDevice:true))
    #expect(MountedVolume.eligible(url,local:true,removable:false,ejectable:true,internalDevice:nil))
    #expect(MountedVolume.eligible(url,local:true,removable:false,ejectable:false,internalDevice:false))
    #expect(!MountedVolume.eligible(url,local:true,removable:false,ejectable:false,internalDevice:true))
    #expect(!MountedVolume.eligible(url,local:false,removable:true,ejectable:true,internalDevice:false))
    #expect(!MountedVolume.eligible(url,local:nil,removable:nil,ejectable:nil,internalDevice:nil))
    #expect(!MountedVolume.eligible(URL(fileURLWithPath:"/"),local:true,removable:true,ejectable:true,internalDevice:false))
}

@Test @MainActor func unmountTabsAndPreview() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let volume = MountedVolume(url:s.a.url!,name:"Camera",mountID:NSNumber(value:42))
    let app = Browser()
    let sub = s.a.child("photos"), remote = Place(s.a.path,on:"server")
    let sibling = Place(s.a.path + "2")
    app.left.tabs = [Tab(place:sub),Tab(place:sibling),Tab(place:remote)]
    app.right.tabs = [Tab(place:s.b),Tab(place:s.a)]
    app.preview = sub.child("picture.png").url
    app.left.selection = ["picture"]
    app.right.selection = ["unrelated"]
    await app.unmount(volume) { _ in
        #expect(app.unmounting == volume.url)
        #expect(app.preview == nil)
        #expect(app.left.current == sub)
        await app.unmount(volume) { _ in Issue.record("Duplicate request") }
    }
    app.left.stopLoading()
    #expect(app.unmounting == nil)
    #expect(app.left.tabs.map(\.place) == [Place(home.path),sibling,remote])
    #expect(app.left.tabs[0].past.last == sub)
    #expect(app.left.selection.isEmpty)
    #expect(app.right.tabs.map(\.place) == [s.b,Place(home.path)])
    #expect(app.right.selection == ["unrelated"])
    #expect(app.history.first?.contains("✓") == true)
}

@Test @MainActor func unmountRefusalAndFailure() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let volume = MountedVolume(url:s.a.url!,name:"Camera",mountID:NSNumber(value:42))
    let app = Browser()
    app.left.tabs = [Tab(place:s.a)]
    app.right.tabs = [Tab(place:s.b)]
    let transfer = Job(items:[(s.b.child("file"),s.a.child("file"))],moving:false)
    app.pending = [transfer]
    await app.unmount(volume) { _ in Issue.record("Transfer to the volume is queued") }
    #expect(app.error == tr("error.volumeBusy",["name":"Camera"]))
    app.pending = []
    app.running = Job(items:[(s.a.child("other"),s.b.child("other"))],moving:true)
    await app.unmount(volume) { _ in Issue.record("Transfer from the volume is running") }
    app.running = nil
    await app.unmount(volume) { _ in
        app.enqueue(transfer.items)
        #expect(app.pending.isEmpty && app.running == nil)
        #expect(app.error == tr("error.unmounting",["name":s.a.title]))
        throw Problem("Disk in use")
    }
    await app.left.task?.value
    #expect(app.unmounting == nil)
    #expect(app.error?.contains("Disk in use") == true)
    #expect(app.left.current == s.a)
    #expect(app.left.watcher != nil)
    app.left.stopLoading()
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CAIRN_DISK_IMAGE"] == "1"))
@MainActor func unmountTemporaryImage() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let name = "Cairn-" + UUID().uuidString
    let image = s.dir.appendingPathComponent("test.dmg").path
    let tool = "/usr/bin/hdiutil"
    try Tool.run(tool,["create","-size","16m","-fs","HFS+","-volname",name,image])
    let output = try Tool.run(tool,["attach","-plist","-noautoopen",image])
    let plist = try PropertyListSerialization.propertyList(from:output,format:nil) as? [String:Any]
    let entities = try #require(plist?["system-entities"] as? [[String:Any]])
    let device = try #require(entities.first?["dev-entry"] as? String)
    defer { _ = try? Tool.run(tool,["detach",device]) }
    let mount = try #require(entities.compactMap { $0["mount-point"] as? String }.first)
    try #require(mount == "/Volumes/" + name)
    let volume = try #require(MountedVolume.list().first { $0.url.path == mount })
    try #require(volume.canUnmount)
    let app = Browser()
    app.left.tabs = [Tab(place:Place(mount))]
    app.right.tabs = [Tab(place:s.b)]
    app.left.watch(volume.url)
    await app.unmount(volume)
    app.left.stopLoading()
    #expect(app.error == nil)
    #expect(app.left.current == Place(home.path))
    #expect(!MountedVolume.list().contains { $0.url.path == mount })
}

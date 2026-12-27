import Foundation
import Testing
@testable import Cairn

@MainActor private func browserWithBlockedTransfers(_ defaults: UserDefaults) -> Browser {
    Browser(manager:TransferManager(defaults:defaults) { _, control in
        // Hold the worker until the test cancels it. Never touch a live share.
        control.pause(true)
        try control.checkpoint()
    })
}

@Test func mountedLocationKinds() {
    let url = URL(fileURLWithPath:"/Volumes/Camera")
    #expect(MountedVolume.classify(url,local:true,removable:true,ejectable:false,internalDevice:true) == .removable)
    #expect(MountedVolume.classify(url,local:true,removable:false,ejectable:true,internalDevice:nil) == .removable)
    #expect(MountedVolume.classify(url,local:true,removable:false,ejectable:false,internalDevice:false) == .removable)
    #expect(MountedVolume.classify(url,local:true,removable:false,ejectable:false,internalDevice:true) == .fixed)
    #expect(MountedVolume.classify(url,local:false,removable:true,ejectable:true,internalDevice:false) == .network)
    #expect(MountedVolume.classify(url,local:false,removable:nil,ejectable:nil,internalDevice:nil) == .network)
    #expect(MountedVolume.classify(url,local:nil,removable:nil,ejectable:nil,internalDevice:nil) == .fixed)
    let root = URL(fileURLWithPath:"/")
    #expect(MountedVolume.classify(root,local:true,removable:true,ejectable:true,internalDevice:false) == .fixed)
    #expect(MountedVolume.classify(root,local:false,removable:nil,ejectable:nil,internalDevice:nil) == .fixed)
    #expect(!MountedVolume(url:url,name:"Share",kind:.network,mountID:nil).canUnmount)
}

@Test @MainActor func unmountTabsAndPreview() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let volume = MountedVolume(url:s.a.url!,name:"Camera",kind:.removable,mountID:NSNumber(value:42))
    let app = Browser()
    let sub = s.a.child("photos"), remote = Place(s.a.path,on:"server")
    let sibling = Place(s.a.path + "2")
    app.left.tabs = [Tab(place:sub),Tab(place:sibling),Tab(place:remote)]
    app.right.tabs = [Tab(place:s.b),Tab(place:s.a)]
    app.preview = sub.child("picture.png").url
    app.left.selection = ["picture"]
    app.right.selection = ["unrelated"]
    await app.unmount(volume) { _ in
        #expect(app.unmounting?.url == volume.url)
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
    let volume = MountedVolume(url:s.a.url!,name:"Camera",kind:.removable,mountID:NSNumber(value:42))
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let app = browserWithBlockedTransfers(defaults)
    app.left.tabs = [Tab(place:s.a)]
    app.right.tabs = [Tab(place:s.b)]
    let transfer = (s.b.child("file"),s.a.child("file"))
    app.transfers.pauseQueue(true)
    app.enqueue([transfer])
    await app.unmount(volume) { _ in Issue.record("Transfer to the volume is queued") }
    #expect(app.error == tr("error.volumeBusy",["name":"Camera"]))
    app.transfers.cancel(try #require(app.transfers.pending.first?.id))
    app.transfers.pauseQueue(false)
    app.enqueue([(s.a.child("other"),s.b.child("other"))],move:true)
    #expect(app.transfers.running != nil)
    await app.unmount(volume) { _ in Issue.record("Transfer from the volume is running") }
    app.transfers.cancel(try #require(app.transfers.running?.id))
    while app.transfers.running != nil { await Task.yield() }
    await app.unmount(volume) { _ in
        app.enqueue([transfer])
        #expect(!app.transfers.hasWork)
        #expect(app.error == tr("error.unmounting",["name":volume.name]))
        throw Problem("Disk in use")
    }
    await app.left.task?.value
    #expect(app.unmounting == nil)
    #expect(app.error?.contains("Disk in use") == true)
    #expect(app.left.current == s.a)
    #expect(app.left.watcher != nil)
    app.left.stopLoading()
}

@Test @MainActor func disconnectNetworkShare() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let share = MountedVolume(url:s.a.url!,name:"Team",kind:.network,mountID:NSNumber(value:7))
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let app = browserWithBlockedTransfers(defaults)
    let other = Place(s.a.path + "-archive")
    app.left.tabs = [Tab(place:s.a),Tab(place:other)]
    app.right.tabs = [Tab(place:s.b),Tab(place:s.a.child("docs"))]
    app.transfers.pauseQueue(true)
    app.enqueue([(s.a.child("report"),s.b.child("report"))])
    await app.unmount(share) { _ in Issue.record("Queued transfer must prevent disconnect") }
    #expect(app.error == tr("error.volumeBusy",["name":share.name]))
    app.transfers.cancel(try #require(app.transfers.pending.first?.id))
    await app.unmount(share) { _ in throw Problem("Share busy") }
    await app.left.task?.value
    #expect(app.left.current == s.a)
    #expect(app.error?.contains("Share busy") == true)
    await app.unmount(share) { target in
        #expect(target.url == s.a.url)
        #expect(app.left.watcher == nil)
    }
    app.left.stopLoading()
    #expect(app.left.tabs.map(\.place) == [Place(home.path),other])
    #expect(app.right.tabs.map(\.place) == [s.b,Place(home.path)])
    #expect(app.history.first?.contains(tr("sidebar.disconnect",["name":"Team"])) == true)
}

@Test @MainActor func disconnectOpenProfile() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName:suite))
    defer { defaults.removePersistentDomain(forName:suite) }
    let app = browserWithBlockedTransfers(defaults)
    let remote = Place("/docs",on:"lab"), other = Place("/docs",on:"lab2")
    app.left.tabs = [Tab(place:remote),Tab(place:other)]
    app.right.tabs = [Tab(place:Place("/docs")),Tab(place:remote.parent)]
    app.favorites = [remote]
    #expect(app.openRemotes == ["lab","lab2"])
    app.enqueue([(Place("/local"),remote.child("file"))])
    app.disconnect(remote:"lab")
    #expect(app.left.current == remote)
    #expect(app.error == tr("error.volumeBusy",["name":"lab"]))
    app.transfers.cancel(try #require(app.transfers.running?.id))
    while app.transfers.running != nil { await Task.yield() }
    app.disconnect(remote:"lab")
    app.left.stopLoading()
    #expect(app.openRemotes == ["lab2"])
    #expect(app.left.tabs.map(\.place) == [Place(home.path),other])
    #expect(app.right.tabs.map(\.place) == [Place("/docs"),Place(home.path)])
    #expect(app.favorites == [remote])
    #expect(app.left.tabs[0].past.last == remote)
}

@Test @MainActor func disconnectStopsListing() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let app = Browser()
    app.left.tabs = [Tab(place:Place("/",on:"lab"))]
    let marker = s.dir.appendingPathComponent("started").path
    let listing = Task {
        do {
            _ = try await Tool.browse {
                try Tool.run("/bin/sh",["-c",#": > "$1" && exec /bin/sleep 5"#,"listing",marker])
            }
            Issue.record("Listing completed after disconnect")
        } catch is CancellationError {
        } catch { Issue.record(error) }
    }
    app.left.task = listing
    defer { app.left.stopLoading() }
    for _ in 0..<200 {
        if fm.fileExists(atPath:marker) { break }
        try await Task.sleep(for:.milliseconds(10))
    }
    try #require(fm.fileExists(atPath:marker))
    let start = ContinuousClock.now
    app.disconnect(remote:"lab")
    await listing.value
    #expect(start.duration(to:.now) < .seconds(3))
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

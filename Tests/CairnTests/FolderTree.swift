import Foundation
import Testing
@testable import Cairn

@Test @MainActor func treeIndentation() {
    #expect(Sidebar.indentationStep(width:240,deepestLevel:0) == 11)
    #expect(Sidebar.indentationStep(width:420,deepestLevel:20) == 11)
    for width: CGFloat in [178,240,420] {
        let step = Sidebar.indentationStep(width:width,deepestLevel:32)
        #expect(step > 0)
        #expect(32 * step <= width - 124)
    }
}

@Test func treeFoldersOnly() throws {
    let s = try Sandbox(); defer { s.clean() }
    try s.write(s.a.child("file"))
    for name in ["Folder 10","Folder 2",".hidden","Example.app"] { try Storage.mkdir(s.a.child(name)) }
    try fm.createSymbolicLink(at:s.a.child("loop").url!,withDestinationURL:s.dir)
    try fm.createSymbolicLink(at:s.a.child("link").url!,withDestinationURL:s.b.url!)
    try fm.createSymbolicLink(at:s.b.child("back").url!,withDestinationURL:s.a.url!)
    #expect(try Storage.folders(s.a,hidden:false).map(\.title) == ["Folder 2","Folder 10","link"])
    #expect(try Storage.folders(s.a,hidden:true).contains(s.a.child(".hidden")))
    #expect(try Storage.folders(s.a.child("link"),hidden:false).isEmpty)
    #expect(try Storage.list(s.a.child("link"),hidden:false).map(\.id) == [s.a.child("link/back").id])
}

@Test @MainActor func treeRevealAndRefresh() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let tree = FolderTree()
    tree.configure(roots:[s.a,s.b],hidden:false)
    let parent = s.a.child("Parent"), leaf = parent.child("Child")
    try Storage.mkdir(parent); try Storage.mkdir(leaf)
    #expect(await tree.reveal(leaf) == leaf)
    #expect(tree.expanded == [s.a,parent])
    #expect(tree.rows.map(\.id) == [s.a,parent,leaf,s.b])
    #expect(tree.rows.map(\.depth) == [0,1,2,0])
    tree.toggle(s.b)
    await tree.loading[s.b]?.value
    #expect(tree.isLeaf(s.b))
    tree.cursor = leaf
    tree.toggle(parent)
    #expect(tree.cursor == parent)
    #expect(!tree.rows.contains { $0.id == leaf })
    #expect(await tree.reveal(leaf) == leaf)
    #expect(tree.expanded.contains(s.b))
    try fm.removeItem(at:parent.url!)
    tree.refresh()
    await tree.loading[s.a]?.value
    #expect(tree.expanded == [s.a,s.b])
    #expect(tree.rows.map(\.id) == [s.a,s.b])
    #expect(await tree.reveal(Place("/",on:"remote")) == nil)
    tree.pause()
}

@Test @MainActor func treeNestedRootsAndCancellation() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let root = Place(s.dir.path), tree = FolderTree()
    tree.configure(roots:[root,s.a],hidden:false)
    let child = s.a.child("Folder")
    try Storage.mkdir(child)
    #expect(await tree.reveal(child) == child)
    #expect(tree.expanded == [s.a])
    tree.load(root)
    await tree.loading[root]?.value
    #expect(tree.rows.map(\.id) == [root,s.b,s.a,child])
    tree.collapse(root)
    #expect(tree.expanded == [s.a])
    tree.load(child)
    let pending = tree.loading[child]
    tree.configure(roots:[root],hidden:false)
    await pending?.value
    #expect(pending?.isCancelled == true)
    #expect(tree.children.isEmpty && tree.expanded.isEmpty && tree.loading.isEmpty)
}

@Test @MainActor func treeRetryAndHidden() async throws {
    let s = try Sandbox(); defer { s.clean() }
    let tree = FolderTree()
    tree.configure(roots:[s.a],hidden:true)
    let folder = s.a.child(".private")
    tree.load(folder)
    await tree.loading[folder]?.value
    #expect(tree.errors[folder] != nil)
    try Storage.mkdir(folder)
    tree.load(folder)
    await tree.loading[folder]?.value
    #expect(tree.errors[folder] == nil && tree.children[folder] == [])
    #expect(await tree.reveal(folder) == folder)
    tree.configure(roots:[s.a],hidden:false)
    await tree.loading[s.a]?.value
    #expect(tree.rows.map(\.id) == [s.a])
    #expect(!tree.expanded.contains(folder))
}

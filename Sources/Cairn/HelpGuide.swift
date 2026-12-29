import SwiftUI

struct HelpGuide: View {
    @Environment(Browser.self) private var app
    @State private var page: Page = .browse

    private enum Page: Hashable {
        case browse, tabs, search, transfers, sync, connect, git
        case file, navigation, operations

        static let topics: [Page] = [.browse,.tabs,.search,.transfers,.sync,.connect,.git]
        static let reference: [Page] = [.file,.navigation,.operations]

        var label: (title:String, icon:String) {
            switch self {
            case .browse: (tr("guide.browse"),"folder")
            case .tabs: (tr("guide.tabs"),"rectangle.on.rectangle")
            case .search: (tr("guide.search"),"magnifyingglass")
            case .transfers: (tr("guide.transfers"),"arrow.up.arrow.down")
            case .sync: (tr("guide.sync"),"arrow.triangle.2.circlepath")
            case .connect: (tr("guide.connect"),"network")
            case .git: (tr("guide.git"),"terminal")
            case .file: (tr("guide.file"),"doc")
            case .navigation: (tr("menu.navigation"),"location")
            case .operations: (tr("menu.operations"),"doc.on.doc")
            }
        }
    }

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                VStack(alignment:.leading,spacing:0) {
                    HStack(spacing:9) {
                        Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:42,height:42).accessibilityHidden(true)
                        Text(tr("guide.title")).font(.title3.bold())
                    }.padding(.horizontal,16).padding(.top,16)
                    List(selection:$page) {
                        section(tr("guide.topics"),Page.topics)
                        section(tr("guide.shortcuts"),Page.reference)
                    }.listStyle(.inset).scrollContentBackground(.hidden)
                }.frame(width:230).background(.primary.opacity(0.035))
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:20) {
                        HStack(spacing:12) {
                            Image(systemName:page.label.icon).font(.system(size:20,weight:.medium))
                                .foregroundStyle(.white).frame(width:40,height:40)
                                .background(Color.accentColor.gradient,in:RoundedRectangle(cornerRadius:10))
                                .accessibilityHidden(true)
                            Text(page.label.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                        }
                        article
                        shortcuts
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(26)
                }.id(page).background(Color(nsColor:.textBackgroundColor))
            }
            Divider()
            HStack {
                Label(tr("guide.intro"),systemImage:"keyboard").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(tr("action.close")) { app.dialog = nil }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal,20).padding(.vertical,13)
        }.frame(width:756,height:540).background(Color(nsColor:.windowBackgroundColor))
    }

    private func section(_ title:String,_ pages:[Page]) -> some View {
        Section(title) {
            ForEach(pages,id:\.self) { item in
                Label { Text(item.label.title) } icon: {
                    Image(systemName:item.label.icon).font(.system(size:15)).frame(width:20)
                        .foregroundStyle(item == page ? Color.primary : Color.accentColor)
                }.padding(.vertical,5).listRowSeparator(.hidden).tag(item)
            }
        }
    }

    @ViewBuilder private var article: some View {
        switch page {
        case .browse:
            paragraph(tr("guide.active"),tr("guide.browseText"))
            paragraph(tr("guide.tree"),tr("guide.treeText"))
            paragraph(tr("toolbar.view"),tr("guide.viewText"))
            paragraph(tr("toolbar.layout"),tr("guide.layoutText"))
        case .tabs:
            paragraph(tr("guide.tabsHeading"),tr("guide.tabsText"))
            paragraph(tr("sidebar.workspaces"),tr("guide.workspaceText"))
            paragraph(tr("dialog.quick"),tr("guide.quickText"))
        case .search:
            paragraph(tr("pane.filter"),tr("guide.filterText"))
            paragraph(tr("dialog.search"),tr("guide.searchText"))
            paragraph(tr("guide.contents"),tr("guide.contentsText"))
        case .transfers:
            paragraph(tr("toolbar.activity"),tr("guide.transferControls"))
            paragraph(tr("guide.conflicts"),tr("guide.conflictText"))
            paragraph(tr("guide.undo"),tr("guide.undoText"))
            paragraph(tr("transfer.verify"),tr("guide.transferChecks"))
            paragraph(tr("transfer.history"),tr("guide.transferHistory"))
        case .sync:
            paragraph(tr("toolbar.compare"),tr("guide.syncText"))
            paragraph(tr("guide.direction"),tr("guide.directionText"))
            paragraph(tr("guide.backups"),tr("guide.backupsText"))
        case .connect:
            paragraph(tr("guide.ssh"),tr("guide.sshText"))
            paragraph(tr("ssh.password"),tr("guide.sshPassword"))
            paragraph(tr("guide.transfers"),tr("guide.sshTransfers"))
            paragraph(tr("ssh.openTerminal"),tr("guide.sshTerminal"))
            paragraph(tr("ssh.chmod"),tr("guide.sshMode"))
            paragraph(tr("sidebar.locations"),tr("guide.connectText"))
            paragraph(tr("connect.profiles"),tr("guide.profilesText"))
            paragraph(tr("dialog.edit"),tr("guide.remoteText"))
        case .git:
            paragraph(tr("git.title"),tr("guide.gitText"))
            paragraph(tr("dialog.commit"),tr("guide.commitText"))
            paragraph(tr("terminal.title"),tr("guide.integratedTerminal"))
            paragraph(tr("menu.terminal"),tr("guide.terminalText"))
        case .file,.navigation,.operations: EmptyView()
        }
    }

    private func paragraph(_ title:String,_ text:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(text).lineSpacing(3).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
        }
    }

    private typealias Command = (keys:String, title:String)
    private var treeKeys: [Command] {
        [("⇧⌘B",tr("settings.showTree")),("↑↓",tr("guide.treeMove")),("←",tr("guide.treeLeft")),("→",tr("guide.treeRight")),("↩",tr("guide.treeOpen"))]
    }
    private var commands: [Command] {
        let newTab = ("⌘T",tr("menu.newTab")), closeTab = ("⌘W",tr("menu.closeTab"))
        let connect = ("⌘K",tr("menu.connect")), search = ("⌘F",tr("menu.search"))
        let quick = ("⌘P",tr("menu.quickOpen")), parent = ("⌘↑",tr("menu.parent")), open = ("⌘↓",tr("menu.open"))
        let git = ("⌥⌘G",tr("git.status"))
        let integrated = ("⌃`",tr("terminal.toggle"))
        let switchPane = ("⌃P",tr("menu.switchPane")), terminal = ("⇧⌘T",tr("menu.terminal"))
        let files = ("",tr("menu.compareFiles")), folders = ("⇧⌘S",tr("menu.compareFolders"))
        switch page {
        case .browse: return [parent,open,switchPane] + treeKeys
        case .tabs: return [newTab,closeTab,quick]
        case .search: return [search]
        case .transfers: return [("⇧⌘C",tr("menu.copyToOther")),("⇧⌘M",tr("menu.moveToOther")),("⌘Z",tr("guide.undo")),("⌘I",tr("menu.inspector"))]
        case .sync: return [files,folders]
        case .connect: return [connect]
        case .git: return [git,("⌘↩",tr("git.commitButton")),integrated,terminal]
        case .file:
            return [newTab,closeTab,("⇧⌘N",tr("menu.newFolder")),("⌘N",tr("menu.newFile")),connect,search]
        case .navigation:
            return [quick,parent,open,("⇧⌘G",tr("menu.goTo")),("⌘R",tr("menu.refresh")),("⇧⌘.",tr("menu.hidden")),
                    switchPane,("⌘I",tr("menu.inspector")),("⌘D",tr("menu.favorite")),integrated,terminal] + treeKeys
        case .operations:
            return [("⇧⌘C",tr("menu.copyToOther")),("⇧⌘M",tr("menu.moveToOther")),git,files,folders,
                    ("⌥⌘C",tr("menu.copyFiles")),("⌥⌘V",tr("menu.pasteFiles")),("⇧⌘R",tr("menu.rename")),
                    ("⇧⌘D",tr("menu.duplicate")),("⌘⌫",tr("menu.trash")),("⌘Z",tr("guide.undo"))]
        }
    }

    private var shortcuts: some View {
        let rows = commands
        return VStack(alignment:.leading,spacing:8) {
            if Page.topics.contains(page) {
                Text(tr("guide.related")).font(.headline).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing:0) {
                ForEach(rows,id:\.title) { command in
                    if command.title != rows.first?.title { Divider() }
                    HStack {
                        Text(command.title)
                        Spacer()
                        if command.keys.isEmpty {
                            Text(tr("guide.menuOnly")).font(.callout).foregroundStyle(.secondary)
                        } else {
                            keycaps(command.keys)
                        }
                    }.frame(minHeight:34).accessibilityElement(children:.combine)
                }
            }.padding(.horizontal,12).padding(.vertical,2)
                .background(.quaternary.opacity(0.55),in:RoundedRectangle(cornerRadius:10))
                .overlay { RoundedRectangle(cornerRadius:10).strokeBorder(.quaternary) }
        }
    }

    private func keycaps(_ keys:String) -> some View {
        HStack(spacing:3) {
            ForEach(Array(keys),id:\.self) { key in
                Text(String(key)).font(.body.weight(.medium)).frame(width:23,height:22)
                    .background(.background,in:RoundedRectangle(cornerRadius:5))
                    .overlay { RoundedRectangle(cornerRadius:5).strokeBorder(.quaternary) }
            }
        }.accessibilityElement(children:.ignore).accessibilityLabel(keys)
    }
}

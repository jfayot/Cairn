import SwiftUI

extension Entry {
    var canSetPermissions: Bool {
        guard place.isSSH, place.path != "/", !link, let attrs = sshAttributes else { return false }
        return attrs.regular || attrs.directory
    }
}

struct SSHPermissions: View {
    @Environment(Browser.self) private var app
    let item: Entry
    @State private var octal: String
    @State private var saving = false
    @State private var warning = ""

    init(item: Entry) {
        self.item = item
        _octal = State(initialValue:String(format:"%03o",(item.sshAttributes?.mode ?? 0) & 0o777))
    }

    static func parse(_ value: String) -> UInt32? {
        guard value.count == 3 || (value.count == 4 && value.first == "0"),
              value.utf8.allSatisfy({ (48...55).contains($0) }) else { return nil }
        return UInt32(value,radix:8)
    }

    private var bits: UInt32? { Self.parse(octal) }
    private var unchanged: Bool { bits == item.sshAttributes?.mode.map { $0 & 0o777 } }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Label(tr("ssh.chmod"),systemImage:"lock.shield").font(.title3.bold())
            Text(item.id).textSelection(.enabled).lineLimit(2).truncationMode(.middle).help(item.id)
            Grid(alignment:.center,horizontalSpacing:22,verticalSpacing:10) {
                GridRow {
                    Color.clear.frame(width:1,height:1)
                    Text(tr("ssh.read"))
                    Text(tr("ssh.write"))
                    Text(item.folder ? tr("ssh.traverse") : tr("ssh.execute"))
                }.foregroundStyle(.secondary)
                row(tr("ssh.modeOwner"),shift:6)
                row(tr("ssh.modeGroup"),shift:3)
                row(tr("ssh.modeOther"),shift:0)
            }
            .disabled(bits == nil)
            HStack {
                Text(tr("ssh.octal"))
                TextField("644",text:$octal).textFieldStyle(.roundedBorder).font(.body.monospaced())
                    .frame(width:74).accessibilityLabel(tr("ssh.octal"))
                if bits == nil { Text(tr("ssh.badOctal")).foregroundStyle(.orange) }
                else if let attrs = item.sshAttributes {
                    Text(tr("ssh.modeWas",["mode":attrs.permissions])).foregroundStyle(.secondary)
                }
            }
            Text(tr("ssh.modeNote")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if !warning.isEmpty { Text(warning).foregroundStyle(.orange).textSelection(.enabled).lineLimit(4).help(warning) }
            Divider()
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button(tr("action.cancel")) { app.dialog = nil }.keyboardShortcut(.cancelAction)
                Button(tr("action.save")) { apply() }.keyboardShortcut(.defaultAction)
                    .disabled(bits == nil || unchanged || !item.canSetPermissions)
            }
        }
        .padding(22).frame(width:450).disabled(saving).interactiveDismissDisabled(saving)
    }

    private func row(_ title: String, shift: Int) -> some View {
        GridRow {
            Text(title).gridColumnAlignment(.leading)
            check(title,tr("ssh.read"),mask:4 << shift)
            check(title,tr("ssh.write"),mask:2 << shift)
            check(title,item.folder ? tr("ssh.traverse") : tr("ssh.execute"),mask:1 << shift)
        }
    }

    private func check(_ title: String, _ action: String, mask: UInt32) -> some View {
        Toggle(title + " · " + action,isOn:Binding(get:{
            (bits ?? 0) & mask != 0
        },set:{ value in
            guard let bits else { return }
            octal = String(format:"%03o",value ? bits | mask : bits & ~mask)
        })).toggleStyle(.checkbox).labelsHidden()
    }

    private func apply() {
        guard !saving, item.canSetPermissions, let mode = bits, let previous = item.sshAttributes,
              let remote = item.place.remote else { return }
        let file = item.place
        warning = ""
        saving = true
        app.work(tr("ssh.chmod") + " · " + file.id, onFailure:{ message in
            saving = false
            warning = message
        }, {
            try SSHConnections.shared.use(remote,readOnly:false) {
                try $0.changePermissions(mode,at:file,expected:previous)
            }
        }) { app.dialog = nil }
    }
}

import Foundation
import Darwin

/// A private channel to the login shell. Nothing sent here goes through the PTY.
@MainActor final class ShellIntegration {
    enum Status: Equatable { case starting, ready, pending, inaccessible, unavailable }
    private let directory: URL
    private var listener: DispatchSourceRead?
    private var channel: DispatchIO?
    private var ready = false
    private var response = Data()
    private var revision = 0
    private var target: String?
    var changed: (Status) -> Void = { _ in }

    init() throws {
        // Keep the address short enough for sockaddr_un even with a long TMPDIR.
        directory = URL(fileURLWithPath:"/tmp/cairn-\(UUID().uuidString)",isDirectory:true)
        try fm.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            try Self.startup.write(to:directory.appendingPathComponent(".zshenv"),atomically:true,encoding:.utf8)
            try listenForShell()
        } catch {
            try? fm.removeItem(at:directory)
            throw error
        }
    }

    func configure(_ environment: inout [String:String]) {
        environment["CAIRN_ZDOTDIR"] = environment["ZDOTDIR"]
        environment["ZDOTDIR"] = directory.path
    }

    private func listenForShell() throws {
        let fd = socket(AF_UNIX,SOCK_STREAM,0)
        guard fd >= 0 else { throw POSIXError(.ENOTSOCK) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let path = directory.appendingPathComponent("control").path.utf8
        withUnsafeMutableBytes(of:&address.sun_path) { $0.copyBytes(from:path) }
        let bound = withUnsafePointer(to:&address) {
            $0.withMemoryRebound(to:sockaddr.self,capacity:1) { bind(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd,1) == 0, fcntl(fd,F_SETFL,O_NONBLOCK) == 0,
              fcntl(fd,F_SETFD,FD_CLOEXEC) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)
            close(fd)
            throw error
        }
        let source = DispatchSource.makeReadSource(fileDescriptor:fd,queue:.main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            guard let self, self.listener != nil else { return }
            let peer = accept(fd,nil,nil)
            guard peer >= 0 else { return }
            self.listener?.cancel()
            self.listener = nil
            self.connect(peer)
        }
        listener = source
        source.resume()
    }

    private func connect(_ fd: Int32) {
        var flag: Int32 = 1
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&flag,socklen_t(MemoryLayout.size(ofValue:flag)))
        _ = fcntl(fd,F_SETFD,FD_CLOEXEC)
        let io = DispatchIO(type:.stream,fileDescriptor:fd,queue:.main) { _ in close(fd) }
        channel = io
        io.setLimit(lowWater:1)
        io.read(offset:0,length:Int.max,queue:.main) { [weak self] done,data,error in
            guard let self else { return }
            if let data { self.receive(Data(data)) }
            if done || error != 0 {
                self.ready = false
                self.changed(.unavailable)
            }
        }
    }

    func follow(_ path: String?) {
        revision += 1
        target = path
        if ready { send() }
    }

    // A NUL terminator allows every legal path, including embedded newlines.
    // An empty path cancels a previous request while the shell is busy.
    private func send() {
        let message = Data("\(revision):\(target ?? "")\0".utf8)
        let data = message.withUnsafeBytes { DispatchData(bytes:$0) }
        changed(target == nil ? .ready : .pending)
        channel?.write(offset:0,data:data,queue:.main) { [weak self] _,_,error in
            if error != 0 { self?.changed(.unavailable) }
        }
    }

    private func receive(_ data: Data) {
        response.append(data)
        while let end = response.firstIndex(of:10) {
            let line = String(decoding:response[..<end],as:UTF8.self)
            response.removeSubrange(...end)
            if line == "ready" {
                ready = true
                if target == nil { changed(.ready) } else { send() }
            }
            if line == "+\(revision)" { changed(.ready) }
            if line == "-\(revision)" { changed(.inaccessible) }
        }
    }

    deinit {
        listener?.cancel()
        channel?.close(flags:.stop)
        try? FileManager.default.removeItem(at:directory)
    }

    // Restore the user's startup directory before zprofile, zshrc and zlogin.
    // Wait until the first prompt to install widgets alongside the user's hooks.
    private static let startup = #"""
    typeset -g _cairn_socket=$ZDOTDIR/control
    if (( ${+CAIRN_ZDOTDIR} )); then
        export ZDOTDIR=$CAIRN_ZDOTDIR
        unset CAIRN_ZDOTDIR
    else
        unset ZDOTDIR
    fi
    if [[ -r ${ZDOTDIR-$HOME}/.zshenv ]]; then
        source "${ZDOTDIR-$HOME}/.zshenv"
    fi

    _cairn_prompt() {
        emulate -L zsh
        local request folder result
        local -a reply
        while zselect -t 0 -r $_cairn_fd; do
            if ! IFS= read -r -u $_cairn_fd -d '' request; then
                zle -F $_cairn_fd
                add-zle-hook-widget -d line-init _cairn_prompt
                return 0
            fi
            _cairn_pending=$request
        done
        [[ -n $_cairn_pending && $CONTEXT == start && -z $BUFFER && -z $PREBUFFER ]] || return 0
        folder=${_cairn_pending#*:}
        result=+
        if [[ -n $folder && $PWD != "$folder" ]]; then
            if builtin cd -q -- "$folder" 2>/dev/null; then
                zle reset-prompt
            else
                result=-
            fi
        fi
        print -r -u $_cairn_fd -- "$result${_cairn_pending%%:*}"
        _cairn_pending=''
    }
    _cairn_init() {
        emulate -L zsh
        add-zsh-hook -d precmd _cairn_init
        local REPLY
        [[ -o zle ]] || return
        zmodload zsh/net/socket zsh/zselect || return
        zsocket "$_cairn_socket" || return
        typeset -gi _cairn_fd=$REPLY
        typeset -g _cairn_pending=''
        autoload -Uz add-zle-hook-widget
        zle -N _cairn_prompt
        add-zle-hook-widget line-init _cairn_prompt || return
        zle -Fw $_cairn_fd _cairn_prompt || return
        print -u $_cairn_fd ready
    }
    autoload -Uz add-zsh-hook
    add-zsh-hook precmd _cairn_init
    """#
}

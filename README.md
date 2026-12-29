# Cairn 0.10.0

[![CI](https://github.com/jfayot/Cairn/actions/workflows/ci.yml/badge.svg)](https://github.com/jfayot/Cairn/actions/workflows/ci.yml)
[![Release](https://github.com/jfayot/Cairn/actions/workflows/release.yml/badge.svg)](https://github.com/jfayot/Cairn/actions/workflows/release.yml)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)](#)
[![MIT License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

Cairn is a dual-pane file manager for macOS 14 and later, built with SwiftUI and AppKit. The prebuilt app targets Apple Silicon. It is signed locally and has no Apple notarization.

![Cairn showing two file lists with Name, Size, Modified and Kind columns](screenshot.png)

## Features

- **[Browse files](#browsing-files)** in one pane or two, side by side or stacked. Choose List, Grid or Columns for each pane and link navigation across panes.
- **Save your workspace** with tabs and view settings for both panes. Enable session restore to reopen each pane’s active tab and browsing history at launch.
- **Organize files** with Finder tags. Show hidden items and sort by name, size, modification date or kind.
- **Find files** by filtering the current view or searching subfolders by name or tag. Search inside local UTF-8 text files.
- **Create, copy, duplicate and move files and folders** using keyboard shortcuts and context menus. Select multiple items, drag local and SSH files between panes and confirm before moving items to the Trash.
- **Rename files in batches** with find and replace, optional prefixes, automatic numbering and a preview of the new names.
- **Undo local moves and renames** with ⌘Z, including batch renames and moves to the Trash.
- **Resolve copy conflicts** with Skip, Keep Both or Replace. Restore previous versions of replaced local files from Activity.
- **[Manage transfers](#managing-transfers)** in Activity. Track bytes, speed and time remaining, pause or cancel individual items, reorder the queue and retry failures.
- **[Compare and sync folders](#comparing-and-syncing-folders)** in either direction or both. Add missing items and selectively update older local files with automatic backups.
- **Inspect and edit files** with Quick Look, file metadata, a UTF-8 text editor and a text comparison tool.
- **Work with ZIP archives** locally. Create archives, browse and filter their contents, or extract them into a new folder.
- **[Connect to remote storage](#connections)** over SSH using keys, an agent or a password you can save in macOS Keychain. You can also use mounted volumes, SMB, AFP, WebDAV or optional rclone profiles for SFTP, FTP(S) and cloud storage.
- **[Use the integrated terminal](#integrated-terminal)** in a resizable lower pane. Switch between your local shell and SSH sessions. Keep processes running while you browse.
- **Use Git** from the active local folder. Review changes and diffs, stage or unstage files, commit, fetch, pull and push.
- **Customize the interface** in Settings: English or French menus and tooltips, light, dark or system appearance, icon and row density, the default view for new panes, session restore or startup folders, and sidebar favorites — hide the preset folders you don’t use or remove saved ones. The window layout (panes, sidebar, inspector) is remembered between launches.

## Getting started

Download the app ZIP from [Cairn releases](https://github.com/jfayot/Cairn/releases) and unzip it. The app is signed locally without notarization, so macOS may block the first launch. Grant access to folders as needed. Cairn can start without Full Disk Access.

To build from source instead, clone the repository and follow [Development](#development).

Cairn starts in English. To switch to French, open **Cairn → Settings…** (⌘,) and select **Français** under **Language**. Cairn updates its interface immediately and remembers your choice. Restart Cairn to update the standard macOS menus. To switch back, press ⌘, and choose **Langue → English**. Permission prompts, file type descriptions and external tool messages may follow the language of macOS or the tool.

To contribute another language, see [Adding a translation](CONTRIBUTING.md#adding-a-translation).

If you have the source tree and a built `dist/Cairn.app`, `Installer-Cairn.command` copies the app, source, tests, documentation and license without Git history or build caches. The dialog asks for a parent folder and creates a new `Cairn` folder inside it. A command-line path names the new folder directly. The installer refuses to overwrite an existing destination. For example, `./Installer-Cairn.command ~/Apps/Cairn --no-open` installs without launching the app.

## Browsing files

The tinted tab bar marks the active pane. Click a sidebar location to open it in that pane. Click an item to select it, hold ⌘ while clicking to change a multiple selection, or double-click a folder to enter it. Use the arrows and path bar to navigate. Choose List, Grid or Columns in the toolbar. Columns shows sibling folders beside the current list. Use **Layout** to show one pane, stack the panes or link their navigation.

To rename a file or folder, select it, pause, then click its **name**. For files, Cairn selects the name up to the last extension so you can type a new name and keep the extension. Press **Return** or click elsewhere to save. Press **Escape** to cancel.

The **Locations** tree follows the active tab. Use **Settings → Files & Views → Show folder tree** to switch between the tree and a flat list of locations. The same toggle is available in **Layout** and **Navigation** (⇧⌘B). Cairn remembers your choice.

Click a chevron to explore a branch without leaving the current folder. Click a folder name to open it in the active pane, or double-click to open it and toggle the branch. Right-click to open in another tab or pane, change a favorite, or refresh a branch. Local folders, iCloud Drive and mounted shares expand on demand. Rclone profiles remain shortcuts.

Right-click a selection for available actions. The filter at the bottom matches names and tags in the current folder. The sort menu sits to the left of the item count. Click the star to add or remove a favorite. Workspaces save each pane’s paths, active tab and view mode in local preferences. The log lasts for the current session.

Press ⌘P for **Quick Open**. Type part of a name to see up to 60 distinct matches from favorites, open tabs and the active pane’s visible items. Press Return to open the first match. Press ⌘? for the built-in guide and shortcut reference.

Choose **Edit Text…** to edit a UTF-8 file. If the file changed on disk or a save fails, the editor stays open with your draft. Copy your changes before closing the editor to resolve a conflict. Cairn asks before discarding changes and keeps the app open while you have an unsaved draft.

Use **Edit → Undo** (⌘Z) after a local move, rename, batch rename or move to the Trash. One command undoes the successful items in a selection once the operation finishes. Cairn checks each item's identity and requires the original names to be free. Undo lasts for the current window session. Remote operations and copies are excluded.

| Shortcut | Action |
| --- | --- |
| ⌘? | Cairn Help |
| ⌘, | Settings and interface language |
| ⌘T / ⌘W | New tab / close tab |
| ⇧⌘B | Show or hide the folder tree |
| ↑ / ↓ in the tree | Focus the previous or next folder |
| ← / → in the tree | Collapse or go to the parent / expand or go to the first child |
| Return in the tree | Open the focused folder |
| ⌘↑ / ⌘↓ | Enclosing folder / open |
| Tab in a list or ⌃P | Switch panes |
| ⌘⇧G / ⌘P | Go to Folder / Quick Open |
| ⌘K | Connect |
| ⌘N / ⌘⇧N | New file / new folder |
| ⌘⇧C / ⌘⇧M | Copy / move the selection to the other pane |
| ⌘⌥C / ⌘⌥V | Copy / paste local files |
| ⌘⇧R | Rename, with a preview for multiple items |
| ⇧⌘D | Duplicate the selection |
| ⌘Z | Undo a local move, rename, batch rename or move to the Trash |
| ⌘⇧S | Compare folder trees |
| ⌥⌘G / ⌘↩ | Git Status & Changes / commit staged changes in the Git sheet |
| ⌘⇧. | Toggle hidden files |
| ⌘F / ⌘R | Search subfolders / refresh |
| Space in a list / ⌘I | Quick Look / inspector |
| ⌃` | Show or fold the integrated terminal |
| ⌘⇧T | Open Terminal.app locally or an integrated shell in an SSH folder |
| ⌘D | Add or remove a favorite |
| ⌘⌫ | Move to Trash after confirmation |

## Git

Open a local repository or any folder inside it and choose **Git → Status & Changes…** (⌥⌘G). The sheet shows the whole repository, even when **Show Git status** is off in Settings. Right-click a file and choose **Git Diff…** to jump to its changes.

- Select a file to see its unified diff. **Staged** compares the index with the last commit. **Unstaged** compares the working copy with the index. A file edited after staging can appear in both groups. New files appear under **Untracked**.
- Filter by path, then use ⌘-click or Shift-click to select multiple files. **Stage** and **Unstage** act on whole files and keep working copies intact. The **…** menu applies to the whole repository, including files hidden by the filter.
- Enter a commit message and press ⌘↩ to commit **all staged changes**, regardless of selection. Resolve merge conflicts outside the sheet before committing.
- **Fetch** updates remote references and the ahead/behind counts. **Pull** accepts fast-forward updates only. **Push** uses your Git configuration. Use the refresh button after making changes outside Cairn.

## Integrated terminal

Click **Terminal** at the bottom of the window or press **Control + grave accent** to open an interactive zsh login shell. Drag the top edge to resize it. Fold the pane to keep the running process and scrollback while you browse. Cairn remembers the height and starts with the terminal folded. Type `exit` to end the shell, then click **Restart** for a fresh session. Closing the window ends the session.

Use **Follow** in the terminal header to choose a folder source.

- **Off** starts the shell in the active local folder, or Home for a remote tab. Subsequent navigation is independent.
- **Active tab** follows tab and pane switches and remembers this setting across launches.
- **A specific tab** stays pinned even when you browse elsewhere. Closing or replacing that tab turns following off. Pins last for the current session.

Following works with local folders and mounted shares. It pauses on SSH and rclone locations and resumes on return to a local folder. The shell switches to the latest requested folder at an empty prompt, including while folded. An editor, a running command or an unfinished line delays the switch. Using `cd` in the shell leaves your tabs alone and takes effect until the followed tab changes folder or you select another source.

While the terminal has focus, Tab completes commands and Control-P recalls shell history. Use ⌘C and ⌘V to copy and paste, and Control-C to interrupt a command. For local folders, the toolbar’s Terminal icon opens Terminal.app.

### SSH terminals

In an SSH tab, press ⇧⌘T or click the toolbar’s Terminal icon. You can also right-click an SSH folder and choose **Open SSH Terminal**. The first request starts a new interactive session in that directory. Opening the same folder again returns to its running session. Opening a different folder starts a separate session.

Use the terminal header to switch between **Local Mac** and your SSH sessions. The label identifies the server and starting folder. Remote sessions keep their own working directories. Browsing or switching tabs never sends a command to them. To end a session, type `exit` or use the close button and confirm. Closing the window ends all sessions.

SSH terminals require permission to start an interactive shell and a POSIX-compatible login shell. An SFTP-only account can still browse and transfer files. The terminal uses the same OpenSSH host settings and trust checks as the browser.

## Managing transfers

Click **Activity** in the toolbar or open **Inspector → Activity**. Each selected file or folder gets its own entry. Cairn runs one entry at a time in the background. You can continue browsing, hide the inspector or switch apps. The Dock icon shows the active transfer’s progress.

- **Pause an active item** to hold it in place. Resume continues that operation. Cancel stops it at the next opportunity and lets the queue advance.
- **Pause the queue** to finish the current item and wait before starting another. Use the arrows to reorder waiting items. Pause a waiting item to let others go ahead.
- **Resume this transfer** continues an interrupted SFTP file copy when Activity has a saved partial file. Cairn reads the entire partial file and the matching part of the source again to check their SHA-256 digests before continuing. This can take time over a slow connection. To start over, discard the partial copy with the trash icon, then choose **Retry**.
- **Retry** starts a fresh attempt at the original paths. Existing destinations are refused. If an item fails, the rest of the queue continues. Check the destination before retrying a remote transfer because a server may retain a partially copied directory.
- **History** saves the 200 most recent outcomes, dates, byte counts, paths and any SFTP resume information on this Mac. Error details stay in the current session. Use the filter to see failures or the **…** menu to clear history. Clearing history leaves hidden partial files and backups in place. A relaunch restores history and the backup list. The queue starts empty.

Quitting with transfers in the queue prompts you to cancel them. During other operations, including batch renames, sync replacements, saves, undo and unmounts, Cairn stays open. Quit again when the operation finishes.

Local copies, including those on mounted shares, and downloads from SSH or rclone check available destination space when reported. This estimate uses logical file sizes. Cairn stages the copy on the destination volume and publishes the completed item. Local moves use a same-volume rename. Use Copy for moves between volumes.

Choose **… → Verify new local copies (SHA-256)** before queuing a copy to compare regular file contents, folder entries and symbolic link targets before publishing. Verification adds a read of both trees and excludes extended attributes, moves and transfers involving SSH or rclone. The option is off by default.

Progress shows logical bytes for the active item. A rename or an APFS clone can finish immediately. For SFTP, Cairn counts bytes written locally or acknowledged by the server. For rclone, progress depends on the statistics the tool supplies. Cairn requests immutable copies from rclone and cannot roll back files already received by that service. A long pause can cause a network timeout.

### Copy conflicts and backups

When a copy, paste or drop reaches an existing name, **Skip** leaves that item alone and **Keep Both** gives the incoming copy a unique name. **Replace** is available for two distinct regular local files, including those on mounted volumes. It saves the previous version beside the destination. **Apply to all** covers the remaining conflicts in that copy request only. If Replace is unavailable, Cairn asks again. Moves, retries, sync additions and resumed transfers still refuse existing destinations.

Open **Activity → Backups** to see local replacements made by copy or sync since 0.9.0. **Restore** copies the backup to the original path. If that path is occupied, the restored file gets a new name. The magnifying glass reveals the hidden backup in Finder. Removing a record from the list leaves the backup on disk. Keep the backup in its original folder so Cairn can verify and restore it.

## Comparing and syncing folders

Recursive comparison checks names, sizes and modification times with one-second precision. Files with matching metadata can still have different contents. To compare text, select one file in each pane and choose **Operations → Compare Files…**.

Cairn compares the contents of macOS packages, including apps, even though each package appears as one item in the browser. Changes inside existing packages start unchecked. Review them carefully because changing a signed app can invalidate its signature.

By default, sync adds only missing items. Check the direction before confirming. A missing folder is copied in full, including hidden files. Select each newer local file you want to use to replace an older version. Cairn keeps the older version in the destination folder under a hidden name beginning with `.cairn-backup-`. Open **Activity → Backups** to restore it or check **Inspector → Log** for the path.

Sync never deletes items to mirror another folder. If a batch stops on an error, the log still lists backups for completed replacements. New items use the transfer queue. Replacements run separately with their own backup checks.

## Connections

To unmount removable media, click **⏏** beside the volume in **Locations** or right-click it and choose **Unmount**. Finish active operations and clear any queued transfers involving that volume first. After a successful unmount, affected tabs return to Home. Other volumes on the same drive stay mounted.

Mounted drives are available immediately. For a NAS, press ⌘K and try `smb://server/share`. Cairn uses macOS to mount SMB, AFP and WebDAV volumes when the protocol is available on your Mac. macOS requests credentials. Volumes mounted in Finder are also available in Cairn.

To disconnect a network share, click **⏏** beside its name in **Locations** or right-click it and choose **Disconnect**. This unmounts the selected share for all apps on the Mac. Other shares on the same server stay connected. If macOS reports that the share is busy, close open files and try again.

### SFTP over SSH

Cairn uses the OpenSSH client installed with macOS. The server must support SFTP v3. No extra software or filesystem mount is required.

1. For a new host, connect once with `sftp` in Terminal and verify the host fingerprint with the administrator before accepting it. For a direct password connection, use the same host and port, for example `sftp -F none -P 2222 user@server.example.org`. Cairn requires a trusted host key for every login. Verify any change with the administrator before updating your trusted hosts.
2. Press ⌘K and enter a URL without a password or expand **SSH / SFTP connection details**. Use `sftp://lab` to open your remote home folder, `sftp://lab/` for the server root or `sftp://user@server.example.org:2222/opt/data` for a specific directory. **SSH Key / Agent** is the default. It uses OpenSSH settings such as `IdentityFile` and `ProxyJump` without prompting. Choose an alias from `~/.ssh/config` or enter one from an included file by hand. For a direct connection, you can also choose **Password**.
3. Choose **Test Connection** to check access to the folder. Select **Add this folder to Favorites** if desired, then **Connect**. The menu remembers the last ten successful addresses on this Mac. Choose **Clear Recent Connections** to remove them. Favorites and transfer history are managed separately.
4. Open another folder in the opposite pane. Drag files or folders between panes or select them and press ⇧⌘C. **Activity** manages uploads, downloads and copies between SSH folders. Server-to-server copies stream through your Mac. You can keep browsing during a transfer.

Browse in either pane or the folder tree, create folders, rename items or move them within the same connection. The inspector shows Unix permissions and numeric owner and group IDs when available. Quick Look downloads a temporary copy. For a shell, see [SSH terminals](#ssh-terminals). To disconnect, close the server’s SSH terminals and finish or remove its transfers and click **⏏** in **Locations**. Affected tabs return to Home.

#### Password login and Keychain

Choose **Password** for a server that accepts an account password directly. Supply a username and hostname or IP address. The default port is 22. This mode skips SSH configuration files, including aliases and jump hosts. It does not support keyboard-interactive prompts, multiple authentication factors or changing an expired password. Cairn keeps direct connections separate from key-based ones, even for the same address.

Enter the password in the secure field. Leave **Remember password in Keychain** unchecked to use it only for this session. Browsing, transfers and SSH terminals share the login until you disconnect, close the last tab and terminal and finish queued transfers, or quit Cairn.

- **Test Connection** checks the account and starting folder in a separate session. It never saves or replaces a password.
- If you selected **Remember password in Keychain**, **Connect** saves the password on this Mac after verifying access to the folder. The entry belongs to the username, host and port, across all folders. If saving fails, the connection stays open. macOS may ask you to authorize Keychain access again after an app update.
- To reconnect after disconnecting or relaunching, press ⌘K, select the address and choose **Use Saved Password** or enter a password. Restored tabs, favorites and transfer retries never read Keychain automatically. Reconnect before retrying an interrupted transfer.
- To replace a saved password, enter the new one and select **Remember password in Keychain** before connecting. **Forget Saved Password** deletes the saved entry after confirmation. The current session stays open. Clearing recent connections leaves saved passwords intact.

#### SFTP transfers

Copies include hidden entries and empty directories. Use UTF-8 filenames and regular files or directories. A symbolic link or special file stops that copy. File timestamps are preserved when supported. Copies use temporary staging paths and refuse existing destinations. An interrupted copy may leave a hidden `.cairn-transfer-` item at the destination. Check [Activity](#managing-transfers) before retrying. To copy between a native SSH folder and an rclone profile, use a local folder in between.

By default, new files request owner-only permissions and retain the owner's execute bit. In **Activity → …**, choose **Preserve Unix permissions over SFTP** to copy read, write and execute permissions for the owner, group and others. Resuming a copy uses the current permission setting. You can also change the **SFTP speed limit** during a transfer.

### Editing SSH files

Right-click a regular UTF-8 file up to 4 MB and choose **Edit Text…**. Save uploads a private staging file in the same folder, reads it back and compares the original file with the snapshot taken when the editor opened. If another writer changed the contents or metadata, Cairn keeps your draft open. Use **Copy Draft** before closing to resolve a conflict. After a network error, check the server before retrying.

Saving requires permission to create and rename files in that folder and support for the OpenSSH `posix-rename@openssh.com` extension. Cairn preserves Unix permissions and checks the owner and group. Files with special mode bits, symbolic links and binary files are excluded. Replacing a file can break hard links or change ACLs and extended attributes. The final rename is atomic. The preceding conflict check does not lock out other writers. For servers without atomic replacement, download and edit a local copy.

### Changing SSH permissions

Right-click a single remote file or folder and choose **Change Permissions…**, or use the inspector. Set the owner, group and other checkboxes or enter three octal digits, such as `640`. For folders, **Traverse** allows entering the folder. Save applies the new mode to that item only, preserves special bits and checks the result with the server. Removing your own access may prevent you from opening the item again. The server root, symbolic links and special files are excluded.

### Optional rclone profiles

Optional remote profiles require a recent version of rclone in `/opt/homebrew/bin` or `/usr/local/bin`.

```sh
brew install rclone
rclone config
```

Set up an SFTP, FTP(S), WebDAV, Google Drive, OneDrive or Dropbox profile. Press ⌘K and choose it. For an SFTP profile named `lab`, try `lab:/home/user`. Verify the host in `~/.ssh/known_hosts`. The profile must work without interactive prompts. S3 and NFS profiles are excluded. rclone manages its own credentials.

Open rclone profiles appear in **Locations** with a trailing colon, such as `lab:`. **Disconnect** returns all tabs using that profile to Home. The profile, credentials and favorites remain available for reconnecting. Finish active operations and complete or remove queued transfers for the location first.

Opening an rclone file in an external app creates a temporary copy. To save text changes back to the server, choose **Edit Text…** from the context menu. Copies may remain until macOS cleans up temporary files. Moving files across file systems and sending files to the Trash through rclone are disabled.

## Development

Use full Xcode with Swift 6.2 or later. Open `Package.swift` in Xcode or use the included scripts. SwiftPM fetches [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) 1.99.6 and its build dependencies on the first build.

`swift-local` uses the selected Xcode’s macOS SDK. If `xcode-select` points to the standalone Command Line Tools, the wrapper uses `/Applications/Xcode.app` when available. Set `DEVELOPER_DIR` to choose another installation. For example, `DEVELOPER_DIR=/Applications/Xcode-27.3.app/Contents/Developer ./swift-local test` runs the tests with that copy of Xcode.

```sh
./swift-local test
./build.command
open dist/Cairn.app
```

CI skips changes confined to Markdown files and `.vscode/`. CI and releases start on Apple Silicon. Re-runs, including manual ones, use Intel and run the tests natively. If GitHub fails to assign a Mac after about 15 minutes, a separate workflow retries the current revision up to twice. Build and test failures require investigation.

Local builds target the host architecture by default. Use `CAIRN_ARCH=arm64 ./build.command` to build for Apple Silicon on an Intel Mac. Releases always target Apple Silicon.

The release workflow runs the test suite and `./build.command` for tags beginning with `v`. The script copies and checks every language catalog, generates the icon and verifies the signed bundle. The tag must match the app version. The workflow checks the Apple Silicon executable and ZIP before publishing. A nonempty `releases/v<version>.md` supplies the release description when present. Otherwise GitHub generates the notes.

The standard suite runs a temporary OpenSSH SFTP subsystem over pipes to test transfers, atomic editing and permission changes. It needs no network listener, SSH credentials or changes to your configuration.

The optional Keychain test creates, reads, replaces and removes a randomly named test password on this Mac. Run `CAIRN_TEST_KEYCHAIN=1 ./swift-local test --filter sshKeychainRoundTrip`.

To test password login with the signed app, run `./build.command` first. The optional test uses Node.js and the `ssh2` package to start a loopback server with a disposable password and host key. It checks host verification, login failures, parallel SFTP sessions and an interactive terminal without modifying your SSH configuration.

```sh
fixture=$(mktemp -d)
npm install --prefix "$fixture" --ignore-scripts --omit=optional ssh2@1.17.0
NODE_PATH="$fixture/node_modules" CAIRN_SSH_TEST_NODE="$(command -v node)" ./swift-local test --filter sshLoginIntegration
```

Optional interface tests require a graphical macOS session. The snapshot test renders a window offscreen. The click tests briefly activate test windows and use temporary folders to check selection, grid context menus, inline renaming, tree navigation and dragging between panes. The drag test uses local files and simulated SSH entries with the transfer queue paused.

```sh
CAIRN_SNAPSHOT="$PWD/.build/window.png" ./swift-local test --filter windowSnapshot
CAIRN_GIT_SNAPSHOT="$PWD/.build/git-sheet.png" ./swift-local test --filter gitSheetSnapshot
CAIRN_CLICKS=1 ./swift-local test --filter selectionClicks
CAIRN_CLICKS=1 ./swift-local test --filter gridMenuClicks
CAIRN_CLICKS=1 ./swift-local test --filter dragClicks
CAIRN_CLICKS=1 ./swift-local test --filter renameClicks
CAIRN_CLICKS=1 ./swift-local test --filter folderDoubleClick
CAIRN_CLICKS=1 ./swift-local test --filter treeClicks
CAIRN_CLICKS=1 ./swift-local test --filter terminalWindow
CAIRN_CLICKS=1 ./swift-local test --filter conflictWindow
```

The optional Trash test moves one temporary file to the macOS Trash and restores it using Undo. Run it with `CAIRN_TRASH=1 ./swift-local test --filter undoTemporaryTrash`.

The optional unmount test creates a temporary 16 MB disk image, mounts it, unmounts it through Cairn and detaches the image. Run it with `CAIRN_DISK_IMAGE=1 ./swift-local test --filter unmountTemporaryImage`.

- `Storage.swift` handles paths, local files and system tools.
- `Connections.swift` handles connection setup. `SSH.swift` manages OpenSSH processes. `SSHCredentials.swift` handles Keychain access and `SSHAskPass.swift` supplies passwords to OpenSSH.
- `SFTP.swift` implements the protocol and remote editing, `SSHPermissions.swift` handles Unix modes and `SFTPTransfer.swift` streams files and folders.
- `Git.swift` reads repository status and diffs and runs Git actions for `GitSheet.swift`.
- `Browser.swift` manages panes and tabs. `FolderTree.swift` manages the sidebar tree.
- `TransferManager.swift` schedules transfers and saves history. `TransferEngine.swift` performs the work and `TransferInspector.swift` provides Activity and Dock progress.
- `CopyConflict.swift` handles choices for existing destinations. `Recovery.swift` manages local backups, restoration and Undo.
- `Terminal.swift` hosts SwiftTerm. `ShellIntegration.swift` connects the browser to the zsh line editor over a private Unix socket without editing user startup files.
- `Sync.swift` implements search and synchronization.
- `CairnApp.swift`, `PaneView.swift`, `Accessories.swift`, `Dialogs.swift`, `Inspection.swift` and `HelpGuide.swift` define the interface.
- `Localization.swift` loads the language catalogs in `Sources/Cairn/Localization`.
- `Tests/CairnTests` covers file operations, navigation, translations and optional interface tests.

## Current limitations

ZIP tools list, filter, compress and extract local archives. Content search and editing support UTF-8 text up to 4 MB. Text comparison is limited to 2 MB per file. Paused transfers resume within the current session. Only individual SFTP file copies can resume from a saved partial file after an interruption. Git uses the local system executable. Git previews show up to 2 MB of patch output. Repository changes and network actions run only when requested. Configure credentials for noninteractive use.

Custom themes, iCloud sync for favorites, user scripts, app removal, customizable shortcuts, default file browser integration and automatic upload of remote edits made in external editors are not yet available.

## License

Cairn is released under the [MIT License](LICENSE). The release ZIP includes a copy at the top level and inside `Cairn.app/Contents/Resources/LICENSE`.

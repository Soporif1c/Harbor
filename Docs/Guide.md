# Harbor for macOS

[Home](../README.md) · **English** · [Русский](Guide.ru.md)

Harbor combines a local zsh shell, OpenSSH, SFTP and a server library. The release build targets Apple Silicon and macOS 14 or later. Open **Settings → Language** (⌘,) to follow the primary macOS language or choose English or Russian. This preference is local to your Mac. System dialogs and remote command output may use their own language.

## First connection

1. Open Harbor from Applications. For local builds, see [Development](#development).
2. Press ⇧⌘N and enter `Atlas/Production`. Harbor creates both folders. Drag a server or a folder to change its parent. Drop it on **All Servers** to move it to the top level.
3. Press ⌘N. Enter the hostname and user. New profiles and quick connections default to `root`. Choose an appropriate account for your server. To use the OpenSSH username, clear the user field in the profile.
4. Choose a key or use automatic authentication. Set a jump host with ProxyJump if required. Local, remote and dynamic SOCKS5 forwarding are available. Forward your SSH agent only to hosts you fully trust.
5. Click **Save and Connect**. Verify the host fingerprint with the administrator before accepting it. If prompted, type the server password in the terminal.

For a one-off session use ⌘L. Quick Connect understands `user@host:2222`, `user@[2001:db8::1]:22`, `ssh://user@host:2222/`, `ssh -p 2222 -l user host` and config aliases. **Import from SSH Config** lists individual aliases in `~/.ssh/config`. The list skips patterns and Include directives. OpenSSH reads its own configuration when connecting.

## Server and folder icons

Right-click a server or folder and choose **Change Icon…**. When creating or editing a profile, click the pencil on its icon. Choose a symbol and color, enter a single emoji or letter, or select a PNG, JPEG or HEIC image up to 10 MB and 24 megapixels. **Use Default** restores the original icon. Click **Done** and save the profile if its editor is open.

Harbor keeps a 48 × 48 thumbnail without the original path or photo metadata. Icons follow moved folders and appear in encrypted backups and plain JSON exports. Anyone with the JSON file can see the thumbnails.

## SSH keys and passphrases

Open **SSH Keys** with ⌘K. Choose or drop a private key, generate Ed25519 or use **Paste Private Key → Paste from Clipboard**. Copy one complete OpenSSH or PEM key including its BEGIN and END lines. Pick a new filename. Harbor creates the key under `~/.ssh` with mode `0600`. It can clear the unchanged clipboard after saving. Clipboard managers may retain their own copies.

The key remains available to other profiles. Removing it from the list leaves the file on disk. Selecting a .pub file looks for a matching private filename next to it. When copying a public key Harbor verifies the pair with ssh-keygen and omits the comment. Only send the public key to the server.

To reuse an encrypted key, choose **Remember Passphrase** when adding it, or use the shield next to a saved key. OpenSSH verifies the passphrase and stores it in macOS Keychain. Use the same key in the profile. A server password or second factor may still be required. Confirm the key again after moving or replacing the file.

By default Harbor uses a temporary agent to verify the key. Adding the key to your shared ssh-agent is optional. **Forget Passphrase** removes the OpenSSH Keychain entry used by other apps too. You can also unload the key from the shared agent. Existing sessions stay open.

## Terminals and files

Use ⌘D or ⇧⌘D to open a local terminal beside or below the active one. The split menu also pairs existing tabs. ⇧⌘Return maximizes the selected pane and keeps the other session in its tab.

Click a saved host to select it or double-click to connect. Right-click for **Update Ubuntu**, **Reboot Server** or **My Commands → Add or Edit…**. Root runs `apt update && apt upgrade -y` or `reboot`. Other accounts use `sudo`. Check the destination and full command, especially after importing snippets. This menu always asks for confirmation, even for auto-run snippets. Each action starts a separate SSH tab in the default remote directory without Multi-Exec or retries. Rebooting can disconnect sessions.

Save a command with ⇧⌘J. New and edited snippets accept up to 256 UTF-8 bytes for the name and 65,536 bytes for the command. A snippet can insert text or send Return immediately. **Multi-Exec** sends keyboard input to selected sessions. New tabs are excluded while it is active. Turn it off before typing secrets.

After sign-in, type `cd /opt` to see the path in the status bar and the files on the right. Harbor uses OSC 7 or a window title such as `user@host: ~/folder`, common with Ubuntu Bash. If the shell or tmux omits this information, browse manually. Harbor leaves your shell configuration untouched. Disable tracking with the link icon inside nested SSH sessions, where the path may belong to another machine while SFTP stays on the original server.

Use the sidebar icon to hide or restore files in this tab. The browser hides temporarily in split mode. **Settings** (⌘,) has independent switches for **Show remote files on the right** and **Follow the terminal directory**.

Click a remote file once to select it. Double-click or choose **Download…** in the sidebar to save it. In dual-pane mode, double-click or choose **To Mac** to copy it to the folder on the left. Folders still open with one click.

For transfers, select **SFTP**. The dual-pane view shows your Mac on the left and the server on the right. **Show Terminal** keeps the remote browser next to the shell. Use the context menu to rename, edit text, change permissions or copy a path. You can also drag files from Finder.

SFTP v3 requires a second channel over the existing SSH connection. Uploads require verified private file permissions. Overwriting relies on `posix-rename@openssh.com`. If unavailable, use a different name. Downloads require a reported file size. Transfers run one file at a time, with a 30-second idle timeout and no resume after disconnect. The text editor accepts UTF-8 files up to 1 MB.

## Workspace features

Open **Settings → Features** or use the tools menu in an SSH tab. Each of the ten switches works independently. **Disable All** keeps bookmarks and colors. Feature preferences, colors, favorites and the layout stay on this Mac and are excluded from profile exports.

- Right-click a saved server to choose **Server Color**. Click the star next to the remote path to save or open a directory. Harbor remembers up to 64 per profile.
- Use the checklist next to the filter to select files and folders. In the Mac pane, select a folder by name or open it with its icon. Folder transfers include hidden files, skip nested symbolic links and never merge existing directories. Each job is limited to 20,000 items and 48 levels. Click the count to see the queue. Pause takes effect between blocks in the current session. Canceling or losing the connection may leave completed files behind. Basic transfers remain available with the queue off.
- Drop files from Finder into the remote list. Drag a remote file by the three lines to Finder, the Mac pane or another connected SSH tab. Check the destination before confirming. Server-to-server copies stream one file through your Mac without an intermediate file or overwriting an existing file.
- Select a file and press **Space** to preview UTF-8 text up to 1 MiB or common images up to 8 MiB and 40 MP in memory.
- Choose **Edit Text…** from the file menu for highlighting, line numbers and ⌘F. Harbor checks for changes before saving. By default the enhanced editor saves an unencrypted original in `~/Library/Application Support/Harbor Editor Backups`. Uncheck the backup option for secrets. Use **Backups** to manage these copies. Turning off the enhanced editor keeps basic text editing without local backups.
- Open **Charts and processes** in the tools menu for CPU, RAM, network rates and the top 20 processes. The next request runs 10 seconds after the last response. Charts retain up to 60 samples in memory and temporarily pause the basic monitoring strip.
- **Docker** and **System services** use your account permissions. They fetch lists on open or refresh and logs on demand (up to 150 lines and 128 KiB). Start, stop and restart require confirmation. Service changes use `sudo` for non-root accounts.
- **Restore tabs and splits on launch** starts off. Normal quit saves local tabs, references to saved profiles and split panes. Visible tabs can reconnect after unlock. One-shot commands, input, scrollback and transfers are never restored. Disabling restoration deletes the saved layout.

## Monitoring and reconnection

Both options start enabled. Harbor reads CPU, memory, root disk usage and uptime every ten seconds over the SSH connection. The server needs a shell and standard Linux or macOS utilities.

If an established connection exits with SSH status 255, Harbor can retry after 3, 10 and 30 seconds. A minute of stable connectivity resets the retry counter. Reconnecting requires a known host key and noninteractive authentication. It opens a new shell without replaying commands. Use a remote session manager such as tmux to keep long-running processes alive.

## Backups and local data

- **Lock with Touch ID or Mac password** hides the workspace and turns off Multi-Exec. Sessions may keep running. Local preferences hold the library without additional encryption.
- **Encrypted Backups → Create** saves profiles, folders, favorites, history, snippets and key paths in a `.harbor` file. Choose a separate password of at least 12 characters. Keep it safe. Private key files and Keychain entries are excluded. Add the keys separately on a new Mac.
- **Restore** previews the contents before replacing the current library. Back up your current library first. Only restore trusted files. Long legacy snippets are restored in full. Editor limits apply to subsequent changes.
- **Unencrypted JSON** merges profiles and snippets into your library. If two versions of a snippet share an ID, Harbor keeps both commands. Do not put secrets in snippets. Both formats contain the full command text. The library limit is 8 MiB before encryption and the JSON file limit is 5 MiB.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘L / ⌘N / ⇧⌘N | Quick Connect / new server / new folder |
| ⌘T / ⌘W | Open a local shell / close a tab |
| ⌘D / ⇧⌘D / ⇧⌘Return | Split right / split below / maximize pane |
| ⌘K / ⇧⌘J | Keys / snippets |
| ⌘S / ⌘F / ⌥⌘K | Sidebar / find / clear scrollback |
| ⇧⌘[ / ⇧⌘] | Previous / next tab |
| ⌘= / ⌘- / ⌘0 | Increase / decrease / reset font size |
| ⌘, / ⌃⌘L | Settings / lock workspace if enabled |

## Development

Run `./build.sh` with Xcode and Swift 5.10 or later installed. The app builds locally using bundled dependencies. The script writes `Harbor-macOS.zip` and `Harbor-Source.zip` to `dist`. Use `./build.sh debug` for `Harbor-Debug.zip`. Packaging uses temporary app bundles and leaves your installed copy in place. If an earlier build left a signed Harbor app in `dist/Harbor.app`, the script moves it to the Trash. Close that copy before building. For installation, [build the DMG](#packaging), drag Harbor to Applications, replace the previous copy and eject the disk image. Run `./swift-local test` for the offline suite.

The full SSH suite additionally needs Node.js and the ssh2 test fixture. It uses disposable keys and a local process with no listening port.

```sh
npm install --prefix .build/fixture --ignore-scripts ssh2@1.17.0
zsh Tests/Integration/local-ssh.sh -c release
```

The terminal is based on [SwiftTerm 1.21.0](https://github.com/migueldeicaza/SwiftTerm/tree/v1.21.0) under the [MIT license](../Resources/SwiftTerm-LICENSE.txt). Local changes include OSC 52 clipboard restrictions, paste snapshots, process cleanup and file descriptor isolation. Harbor does not include RDP, VNC, an X server, PPK conversion or cloud sync.

## Updates

**Upgrading from 0.1.1 or 0.1.2?** Enable **Update on quit** and wait for the update to be ready. Click **Done**, press ⌘Q and reopen Harbor. In these releases, **Quit and Install** may have no effect while Settings is open.

As of 0.2.0, Harbor fetches stable release metadata, the signature and the archive directly from GitHub over HTTPS. No GitHub account or GitHub CLI is required. Profiles, SSH keys and terminal data stay on your Mac. Keep Harbor in a writable `/Applications` or `~/Applications` folder.

For 0.1.0 or any 0.1.x installation without a configured GitHub CLI, quit Harbor, open the DMG and replace your existing copy. If you already configured GitHub CLI with 0.1.3 or 0.1.4, choose **Harbor → Check for Updates**, select **Quit and Install** and reopen Harbor.

Harbor checks after launch or unlock and once a day while open. Use **Harbor → Check for Updates** for a manual check. The app verifies the ZIP with a pinned Ed25519 public key, then checks the bundle ID, version, minimum system and local code signature before an atomic swap. Choose **Install and Restart** to reopen Harbor after a successful update. If your current version shows **Quit and Install**, reopen Harbor manually. Canceling a quit keeps your sessions running. To turn off automatic checks and installation, clear **Settings → Update on quit**. Manual checks and installation remain available. A normal quit never requests a restart. If automatic installation is unavailable, download the DMG from Releases.

## Packaging

Run `./build.sh` and then `./Packaging/dmg.sh` with Python 3.11+ and network access for the pinned packaging tools. Run `HARBOR_TEST_DIST="$PWD/dist" ./swift-local test -c release --filter testPackagedUpgrade` to test a swap on a disposable copy.

For a new release, increment both version fields in Resources/Info.plist and update the documentation. As the repository owner, run the Harbor release workflow from main with Publish enabled, or push a matching vX.Y.Z tag. A manual run without Publish only tests and packages. Only trusted maintainers should have write access. Keep the signing key in the HARBOR_UPDATE_KEY repository secret. Loss of that key requires a manual installation to establish a new trust anchor. The update signature is independent of Apple notarization.

If Apple Silicon runners are unavailable, dispatch the same workflow from main with `intel_builder` enabled. Tests run on Intel and Harbor is cross-compiled for Apple Silicon. The workflow verifies the binary architecture inside the ZIP before signing. Enable `publish` to release.

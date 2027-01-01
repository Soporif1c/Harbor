<p align="center"><img src="Docs/Media/icon.png" width="92" alt="Harbor"></p>
<h1 align="center">Harbor</h1>
<p align="center"><strong>SSH, SFTP and a local terminal for macOS</strong><br>
Follow your shell’s working directory in SFTP, edit configuration files and check server health without leaving the terminal.</p>
<p align="center"><b>English</b> · <a href="README.ru.md">Русский</a></p>
<p align="center"><a href="https://github.com/Soporif1c/Harbor/releases/tag/v0.2.1"><b>Download 0.2.1</b></a> &nbsp; · &nbsp; <a href="Docs/Guide.md">User guide</a> &nbsp; · &nbsp; <a href="#build-from-source">Build from source</a> &nbsp; · &nbsp; <a href="#support-harbor">♥ Support</a></p>

![SSH session with container status, API logs, CPU and RAM usage, and nginx.conf selected in /opt/atlas](Docs/Media/workspace.png)

## From a saved host to a live session

Double-click a saved server or press **⌘L** for Quick Connect. Remote files appear beside the terminal. In a supported shell, type `cd /opt` to open the same folder in the sidebar. Select **SFTP** to transfer files between your Mac and the server.

<p align="center"><img src="Docs/Media/session.gif" width="860" alt="Typing a command to follow API logs, then opening the SFTP side panel"></p>

## Your server library

Use folders like `Atlas/Production` and `Atlas/Staging` to separate environments. Pin frequent connections and search across collapsed folders. Import aliases from `~/.ssh/config` or create a profile with **⌘N**.

![Quick Connect, favorite servers and nested folders in Harbor](Docs/Media/overview.png)

*Screenshots and animation use fictional servers, files and metrics.*

| Task | In Harbor |
| --- | --- |
| Connect with a key | Choose a file, paste a private key or generate Ed25519. Reuse it across profiles and optionally save its passphrase in macOS Keychain. |
| Work on two hosts | Split tabs side by side or vertically. Use Multi-Exec to type into selected sessions together. |
| Run a command | Right-click a host to update Ubuntu, reboot or run a saved snippet. Review the target and command before running. |
| Check a server | View CPU, memory, disk usage and uptime. After a dropped connection, Harbor can reconnect without replaying commands. |
| Reach an internal service | Set a jump host, local or remote port forwarding, or a SOCKS5 proxy. |
| Protect a workspace | Lock the interface with Touch ID or your Mac password. Create a password-encrypted library backup. |

## New in 0.2.1

Right-click a server or folder and choose **Change Icon…**. Pick a colored symbol, an emoji or your own image. Harbor keeps a thumbnail with the profile, so you can move or delete the original.

<p align="center"><img src="Docs/Media/icons.png" width="714" alt="Server icon picker with a blue shipping box selected next to an example server tree"></p>

**Install and Restart** reopens Harbor after a successful update. When upgrading from 0.2.0, use **Quit and Install** and reopen Harbor once. The new button is available for subsequent updates.

## Make the workspace yours

**Settings → Features** controls ten tools. Color-code servers, star remote folders and optionally restore tabs and split panes at launch.

- **Files** · Queue files and folders, pause a transfer or drag a file between Finder and SSH tabs. Select a file and press Space to preview it. Edit configurations with highlighting, line numbers, search and an optional local backup.
- **Server** · Open the tools menu to see charts and processes, read logs or manage Docker containers and systemd services.

[Controls and local storage](Docs/Guide.md#workspace-features)

## Install

**Apple Silicon · macOS 14 or later · English and Russian**

1. Download **Harbor.dmg** from [Releases](https://github.com/Soporif1c/Harbor/releases/tag/v0.2.1). Compare its SHA-256 digest with `SHA256SUMS.txt`.
2. Open the disk image and drag **Harbor.app** to Applications. This build is ad hoc signed and has not been notarized by Apple. macOS may block its first launch.
3. Open **Settings → Language** with **⌘,**. Harbor follows macOS by default, using Russian for a Russian primary language and English otherwise. You can override it at any time.

**Upgrading from 0.1.x** · If the old updater is unavailable, install the DMG over your existing copy. Starting with 0.2.0, Harbor checks GitHub daily and verifies the update signature before installing on quit. [Update guide](Docs/Guide.md#updates).

Before accepting a new host, verify its fingerprint with the server administrator. Profiles store key paths. Private key files and Keychain entries stay on your Mac. JSON exports are unencrypted and include full snippet text. [Read about backups and keys](Docs/Guide.md#backups-and-local-data).

## Build from source

With Xcode and Swift 5.10 or later installed, run the following in the project directory.

```sh
./build.sh
./Packaging/dmg.sh
open dist/Harbor.dmg
```

The first command produces ZIP archives. Building the DMG also requires Python 3.11+ and network access. Drag Harbor from the disk image to Applications. Choose **Replace** if it is already installed. Eject the image and launch Harbor from Applications.

The build uses the bundled [SwiftTerm](Resources/SwiftTerm-LICENSE.txt) sources and macOS OpenSSH. Run `./swift-local test` for local tests or follow the [SSH integration test instructions](Docs/Guide.md#development).

## Support Harbor

If Harbor makes your work easier, you can thank the developer with a voluntary donation. All features are available without donating.

[![Donate via DonationAlerts](Docs/Media/support.svg)](https://www.donationalerts.com/r/taptishka)

## Development

Harbor was built with help from OpenAI Codex and Google Gemini. Both tools contributed to implementation, code review and bug fixes.

## License

© 2026 Soporif1c · [Original Harbor repository](https://github.com/Soporif1c/Harbor)

The [Harbor license](LICENSE) permits personal, non-commercial use. Keep the license, copyright notice and source URL in every copy and identify your changes. Distribution, publication, organizational or commercial use requires prior written permission from the copyright holder. SwiftTerm retains its [MIT license](Resources/SwiftTerm-LICENSE.txt).

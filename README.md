<img src="docs/icon.png" width="96" align="right" alt="">

# SplitTunnel

[![CI](https://github.com/seliem-attia/SplitTunnel/actions/workflows/ci.yml/badge.svg)](https://github.com/seliem-attia/SplitTunnel/actions/workflows/ci.yml) [![License: GPL v3](https://img.shields.io/badge/license-GPL--3.0-blue.svg)](LICENSE) ![macOS 15+](https://img.shields.io/badge/macOS-15%2B-lightgrey.svg)

**Per-app split tunneling for macOS**, with a real kill switch, for any WireGuard VPN. Pick the apps in the menu bar:

- **Only these apps use the VPN** – everything else keeps your normal connection, or
- **Everything uses the VPN except these apps.**

It works with any VPN that gives you WireGuard files (Proton VPN, Mullvad, IVPN, AirVPN, your own server …). If the tunnel drops, the selected apps are cut off instead of falling back to your own IP. Safari and other WebKit apps work too.

![Protected, with leak test](docs/screenshots/1-protected.png)

> **Status: early version (0.7).** Runs on macOS 15 or later; built and tested on macOS 27 on Apple Silicon with Proton VPN servers in both modes: selected apps leave through the VPN, the others with your own IP, and a direct connection past the tunnel is refused. The design (mihomo with process rules, the pf rule, the WebKit patch) comes from a private single-app setup in daily use since December 2026. Read [How it works](#how-it-works) and [Limitations](#limitations) before you rely on it.

## Why

On macOS most VPN apps either tunnel everything or offer split tunneling that can only *exclude* apps, without a kill switch for the apps that stay inside. SplitTunnel does both directions, keeps a hard firewall rule behind the selected apps, and routes the web traffic of WebKit apps correctly, which per-app tools usually cannot (see [WebKit apps](#webkit-apps)).

## Features

- Menu bar app plus a settings window, no Terminal needed. Drag apps and WireGuard files straight into it.
- Two modes: only selected apps through the VPN, or all apps except the selected ones.
- Kill switch per app: a pf firewall rule lets programs reach the internet only through the tunnel interface. The tunnel engine decides per app what goes through the VPN and what goes out normally. If the engine dies, nothing slips past.
- Apps can be added while they are running; there is no special launcher. Adding or removing one ends only the connections of that app and of those inside the VPN; the rest of the Mac is not interrupted ("only selected" mode). Switching protection on or off, changing the mode, importing a server and updates do interrupt all connections for a second.
- Several WireGuard servers: the fastest reachable one is picked automatically, or you pin one. The VPN group never falls back to your own connection.
- DNS inside the tunnel (optional, on by default): names are resolved through the VPN for tunneled apps, not by your provider's resolver. If that ever stops working, the menu says so.
- Notices when a selected app would slip through: started from another folder, renamed while running, or run by macOS from a temporary place. It is quit and the menu tells you why.
- Sleeps when unused ("only selected" mode): two minutes after the last selected app is closed, the connection to the VPN server goes quiet. Background transfers of macOS can wake it for about half a minute, see [SECURITY.md](SECURITY.md). It wakes with the first packet when you start one. Rules and firewall stay active all the time, so waking up opens no gap.
- Self-healing: reconnects after sleep, restarts the engine if the tunnel stays dead while your own line works.
- Fails closed: if the tunnel engine dies, the firewall stays shut until it is back. Optionally ("only selected" mode) the rest of the Mac can get its connection back after a set time, with the selected apps quit and kept closed. When you switch protection off yourself, apps are left alone.
- "All except selected" mode: fails closed. A 10-minute pause helps with hotel and train login pages.
- Leak test from the point of view of a protected app: web IP, WebRTC/STUN IP, IPv6, DNS, and TCP/UDP/ping that try to go around the tunnel over Wi-Fi/Ethernet (must be refused), plus the IP of the other apps and whether your selected apps are recognised. A check without an answer counts as "not checked", never as passed. See [SECURITY.md](SECURITY.md#checking-it-yourself).
- Live traffic per app, notifications when a protected app starts, is quit or loses the VPN (each optional).
- No accounts, no telemetry, no update checks. Nothing leaves your Mac except your own traffic.

| Tunnel down | All except selected | Off |
| --- | --- | --- |
| ![](docs/screenshots/2-degraded.png) | ![](docs/screenshots/3-all-except.png) | ![](docs/screenshots/4-off.png) |

| Settings | Apps |
| --- | --- |
| ![](docs/screenshots/settings-1-general.png) | ![](docs/screenshots/settings-2-apps.png) |
| **Servers** | **Protection** |
| ![](docs/screenshots/settings-3-servers.png) | ![](docs/screenshots/settings-4-protection.png) |

## Install

**Download** (Apple Silicon, macOS 15 or later): get the zip from the [latest release](https://github.com/seliem-attia/SplitTunnel/releases/latest), unzip it and move `SplitTunnel.app` to `/Applications`. The app is not notarized by Apple yet, so macOS refuses it the first time: open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. GitHub builds the zip from the tagged source; the release page shows how to verify that.

**Or build it yourself** (needs the Xcode Command Line Tools and Go; Xcode itself is not required):

```sh
brew install go
git clone https://github.com/seliem-attia/SplitTunnel.git
cd SplitTunnel
bash scripts/build-app.sh
rm -rf /Applications/SplitTunnel.app      # an older version, if there is one (quit it first)
ditto dist/SplitTunnel.app /Applications/SplitTunnel.app
open /Applications/SplitTunnel.app
```

Then, in the menu bar:

1. **Install helper …** (asks for your admin password once). App and helper are one unit: when you update the app, it updates its helper on the next start (one password prompt).
2. **VPN servers → +** (or drop the files on **Settings → Servers**): import one or more WireGuard `.conf` files from your provider. Create separate configurations for this Mac; do not reuse the ones of your router or phone, WireGuard keys cannot be used twice at the same time.
3. **Apps → +**: choose the apps.
4. Switch protection on and press **Run leak test**.

The app opens at login by default (**Settings → General**). Protection itself does not need it: the helper starts with the Mac.

### Let an AI assistant set it up

The repository carries instructions for AI coding assistants ([CLAUDE.md](CLAUDE.md), [AGENTS.md](AGENTS.md) and the skill in [.claude/skills/install-splittunnel](.claude/skills/install-splittunnel/SKILL.md)). With Claude Code, for example:

```sh
git clone https://github.com/seliem-attia/SplitTunnel.git ~/SplitTunnel && cd ~/SplitTunnel && claude
```

Then say what you want, e.g. *"Set up SplitTunnel so only Safari uses my Proton VPN. My WireGuard files are in ~/Downloads/wireguard."* The assistant builds and installs the app, opens the macOS password dialog for the background service (you type the password there, not in the chat), applies your setup and runs the leak test.

### Use it from your AI assistant

After the installation an assistant can do everything the app can: choose apps and servers, switch modes, run the leak test, find problems. SplitTunnel brings its own [MCP](https://modelcontextprotocol.io) server, which runs only on your Mac and only while the assistant uses it. For Claude Code:

```sh
claude mcp add splittunnel -- /usr/local/bin/splittunnelctl mcp
```

For other assistants that read a JSON configuration (Claude Desktop, Cursor and others):

```json
{ "mcpServers": { "splittunnel": { "command": "/usr/local/bin/splittunnelctl", "args": ["mcp"] } } }
```

Then ask things like *"Let only Safari use the VPN and prove that nothing leaks."* Tools that could show your real IP or delete something are marked as destructive, so your assistant can ask you first. It never sees WireGuard keys or your password.

### Command line

The helper installs `splittunnelctl` to `/usr/local/bin`. Everything the app does is available there (most answers also as `--json`), plus a setup file that describes the whole configuration in one place:

```sh
splittunnelctl apply setup.json      # servers, apps, mode, options; waits until protected
splittunnelctl leaktest              # exit code 0 when all checks pass
splittunnelctl status | doctor | help
splittunnelctl apps --all             # installed and running apps, * = selected
```

See [docs/setup.example.json](docs/setup.example.json).

Do not connect your provider's own app at the same time. Two VPNs at once break each other; the menu warns you if it sees another tunnel.

## How it works

```
App ──► utun233 (TUN) ──► mihomo (root) ──┬─ app selected? ──► WireGuard ──► VPN server
                                          └─ otherwise     ──► normal connection
          pf: non-root traffic may only leave through utun233
```

Three parts, all in this repository:

1. **Helper** (`splittunnel-helper`, Swift, LaunchDaemon, root). Owns the firewall rule and the tunnel engine, checks health every second, answers the menu bar app on a local socket (`/var/run/splittunnel.sock`, only root and the user at the screen may use it).
2. **Tunnel engine**: [mihomo](https://github.com/MetaCubeX/mihomo) with two small patches (`mihomo/patches/`). mihomo opens a TUN interface, matches every connection to the executable that opened it (`PROCESS-PATH-REGEX` rules) and sends it either through a WireGuard server or out of the normal connection. Built from a pinned upstream commit by `mihomo/build.sh`.
3. **Firewall rules** (generated by [`PFRules.swift`](Sources/SplitTunnelCore/PFRules.swift)), loaded into their own anchor below `com.apple/*`, which macOS already evaluates. `/etc/pf.conf` is never touched. While protection is on, no program except root may reach the internet past `utun233`: if mihomo crashes, or an app binds directly to Wi-Fi to get around the routing table, its TCP, UDP and pings are refused. IPv6 beyond the local network is blocked for non-root programs (the tunnel is IPv4). DNS queries of non-root programs, also those to the router, are sent into the tunnel and answered by mihomo, so the names protected apps look up stay inside the VPN.

Rules are evaluated in order: local network → selected apps → background downloads and connections whose owner is unknown (go through the VPN, the safe side) → everything else.

### UDP and background downloads

Two things make a per-app VPN leak easily, so the engine is patched for them:

- **UDP sockets talk to many addresses.** WebRTC and torrent programs often send their first packet to an address in the local network. Upstream mihomo decides once per socket, so everything after that packet would take the normal connection. SplitTunnel treats local and internet destinations separately and looks up the owner of the port again after a pause.
- **Background downloads** are made by a macOS service (`nsurlsessiond`), not by the app. SplitTunnel asks macOS which app the download belongs to; if there is no answer, it takes the VPN as long as an app is selected in "only selected" mode. In practice that means background downloads of your other apps use the VPN as well.

### WebKit apps

Safari, Mail and every app with a web view do not open their own connections: macOS hands them to the XPC service `com.apple.WebKit.Networking`, which is not a child of the app. Tools that route by process or process group therefore cannot route WebKit apps (Mullvad documents this for its own split tunneling). A patch in `mihomo/patches/` asks macOS which app is *responsible* for such a service (the same attribution Activity Monitor uses) and reports that app instead. A rule for Safari then also covers Safari's web traffic.

### Files

| Where | What |
| --- | --- |
| `/Applications/SplitTunnel.app` | menu bar app; carries the helper files under `Contents/Resources/helper/` |
| `/Library/Application Support/SplitTunnel/bin/` | helper, mihomo, firewall rule (root-owned copies, so nothing that runs as root can be swapped without an admin password) |
| `/Library/Application Support/SplitTunnel/servers/` | imported WireGuard files (root only, mode 600) |
| `/Library/Application Support/SplitTunnel/settings.json` | apps and options |
| `/Library/Logs/SplitTunnel/` | `helper.log`, `mihomo.log` |
| `/usr/local/bin/splittunnelctl` | command line tool (link into the helper's `bin/`) |
| `/Library/LaunchDaemons/io.github.seliem-attia.splittunnel.helper.plist` | starts the helper |

## Emergency off

If the menu bar app does not respond and the Mac has no internet:

```sh
sudo launchctl bootout system/io.github.seliem-attia.splittunnel.helper; sudo /sbin/pfctl -a com.apple/260.SplitTunnel -F all
```

This stops the helper (it would put the rules back within a second) and removes the firewall rules. **Nothing is protected afterwards.** The helper starts again with the next restart of the Mac, or with **Install helper …**.

Remove everything (helper, rules, settings, server files):

```sh
sudo bash "/Library/Application Support/SplitTunnel/bin/uninstall.sh"
```

## Limitations

- **Another app started by a selected app is a different app.** If a selected app opens a link in your browser or hands a video to an external player, that program follows its own rule.
- **Apps are matched by their location.** An app moved to another folder must be added again. Until then a copy running from elsewhere is quit ("only selected" mode).
- **System services acting for an app.** macOS checks certificates, syncs iCloud and looks up Safari's fraud warnings in its own services. These follow the rule for "everything else", also when a selected app is the reason.
- **Proxies and your router.** Traffic an app hands to a proxy in your local network leaves from there, not through the VPN (the leak test warns about a proxy in System Settings). An app can also ask the router for your public address (UPnP, NAT-PMP), as torrent programs do; switch that off in the app.
- **DNS without the DNS option:** apps resolve names through the system resolver over the normal connection; only the connections themselves are tunneled. With the option (default) every lookup is answered by the engine; in "only selected" mode the other apps' names are then resolved by the engine through your normal DNS server. Names of the local network and a few system names (time, login page check) always use the normal DNS server. Less common questions (TXT, SRV, MX, reverse lookups) go to the VPN's DNS server for all apps, because macOS does not say which app asked.
- **Not a defence against malware on your Mac.** Any program running as you can talk to the helper and change the settings, exactly like you can. The protection is against tunnel drops, crashes and apps that route around the VPN.
- **IPv6** to the internet is blocked while protection is on, not tunneled.
- The engine is matched by process for each new connection; connections opened before an app was added keep their route until they close.
- **Intel Macs:** the build script builds for the machine it runs on. Universal release builds are not set up yet.
- **Not notarized by Apple yet.** That needs a paid Developer ID. Until then macOS warns when you first open the download.

## Development

```sh
swift build                    # app, helper, splittunnelctl
swift test                     # core tests (config builder, WireGuard parser, rules)
bash mihomo/build.sh           # patched mihomo → build/mihomo
bash scripts/build-app.sh      # dist/SplitTunnel.app
dist/SplitTunnel.app/Contents/MacOS/SplitTunnel --snapshot docs/screenshots   # README images
.build/debug/splittunnel-helper --render-config settings.json server.conf   # print the mihomo config, no root
```

`Sources/SplitTunnelCore` holds everything both sides share (settings, protocol, WireGuard parser, mihomo config). The helper is in `Sources/splittunnel-helper`, the menu bar app in `Sources/SplitTunnel`.

## Related projects

Not affiliated with the commercial app of the same name at splittunnel.app (Boundary Labs Inc.).

- [TunnelGuard](https://github.com/amirhp-com/tunnelguard) splits by domain instead of by app: it adds routes so chosen domains bypass the VPN of another app.
- [VPNonly](https://github.com/kanishkdan/vpnonly) routes chosen apps through WireGuard by launching them in a dedicated Unix group (pf `group` rules). Different approach: apps are launched through it, WebKit apps cannot be routed, DNS is not tunneled.
- [mihomo](https://github.com/MetaCubeX/mihomo) and its GUIs (Clash Verge Rev and others) can do process rules too, but are general proxy tools without a kill switch for selected apps.
- PIA, Mullvad, Proton VPN and Windscribe offer split tunneling in their own apps, tied to their service.

## License

Copyright © 2026 Seliem Attia.

SplitTunnel is free software under the [GNU General Public License v3.0 or later](LICENSE). Free means:

- Anyone may use it, at home or at work, without paying.
- Anyone may read, change and share the code.
- Whoever passes it on, changed or not, for money or for free, must hand over the complete source code under the same license. A closed, paid copy of SplitTunnel is not allowed.

The bundled tunnel engine [mihomo](https://github.com/MetaCubeX/mihomo) is GPL-3.0 as well; SplitTunnel builds it from the upstream release plus the small patches in `mihomo/patches/`. Not affiliated with any VPN provider or with the mihomo project.

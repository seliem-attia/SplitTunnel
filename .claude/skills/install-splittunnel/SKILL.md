---
name: install-splittunnel
description: Install, set up, check or remove SplitTunnel (per-app split tunneling with a kill switch for macOS) on the user's Mac. Use when the user wants some apps to go through their VPN (or everything except some apps), wants SplitTunnel installed or configured, asks for a leak test, or reports that SplitTunnel does not work.
---

# Install and set up SplitTunnel

You set SplitTunnel up for the user on their own Mac, from this repository. Everything after the build goes through
the command line tool `splittunnelctl`; the menu bar app is for the user afterwards.

Talk to the user in plain words. Ask only for what you cannot find out yourself: which apps, which VPN provider,
and where their WireGuard files are. The admin password is entered by the user in a macOS dialog. Never ask them
to type it into the chat, and never handle it yourself.

## 1. Check the Mac

```sh
sw_vers -productVersion          # needs 15 or later
uname -m                         # arm64 or x86_64
xcode-select -p                  # Command Line Tools installed?
command -v go || command -v brew
```

- macOS older than 15: stop and tell the user SplitTunnel needs macOS 15 or later.
- No Command Line Tools: run `xcode-select --install`. A macOS dialog asks the user to install them. Wait until they
  confirm it finished.
- No Go: `brew install go` if Homebrew exists. Otherwise ask the user whether to install Homebrew
  (https://brew.sh) or Go from https://go.dev/dl/.
- Another VPN app connected (Proton VPN, Mullvad, NordVPN …): ask the user to disconnect it. Two VPNs at once break each
  other. SplitTunnel replaces the provider's app for this Mac; the provider's app can stay installed.

## 2. Build and install the app

```sh
git clone https://github.com/seliem-attia/SplitTunnel.git ~/SplitTunnel   # skip if already cloned
cd ~/SplitTunnel
bash scripts/build-app.sh          # builds mihomo (first run: a few minutes), the app, helper and splittunnelctl
osascript -e 'quit app "SplitTunnel"' 2>/dev/null; sleep 1
rm -rf /Applications/SplitTunnel.app    # an older copy; mixing two versions breaks the signature
ditto dist/SplitTunnel.app /Applications/SplitTunnel.app
open /Applications/SplitTunnel.app
```

Never replace `/Applications/SplitTunnel.app` while the app is running: quit it first (macOS then refuses the
password dialog of the running copy).

## 3. Install the background service

```sh
/Applications/SplitTunnel.app/Contents/Resources/helper/splittunnelctl install-helper
```

Tell the user before you run it: "A macOS window asks for your Mac password. That installs the background service.
It is the only time SplitTunnel needs it." After it, `splittunnelctl` is on the PATH as `/usr/local/bin/splittunnelctl`.
If macOS later asks whether `mihomo` may accept incoming connections, the answer is Allow (the installer normally
allows it already).

Check: `splittunnelctl version` shows the same version for tool and helper.

## 4. Get WireGuard files from the VPN provider

SplitTunnel needs one or more WireGuard configuration files (`.conf`) created for this Mac. Ask the user which provider
they use and guide them. Do not create accounts or sign in for them.

- **Proton VPN**: account.protonvpn.com → Downloads → WireGuard configuration. Give it a name, pick a server or
  country, create, download the `.conf` (guide: https://protonvpn.com/support/wireguard-configurations). Two or three
  servers in nearby countries give automatic failover.
- **Mullvad**: the WireGuard configuration generator on mullvad.net (sign in with the account number, platform macOS,
  generate a key, download one file per server; guide: https://mullvad.net/help/wireguard-macos-app).
- Menus change: if a path above does not match what the user sees, read the provider's current guide.
- **IVPN, AirVPN, Windscribe, own server**: their WireGuard config generator, or the server's client config.

Rules worth telling them: one configuration per device (do not reuse the one of the router or phone, a WireGuard key
cannot be used twice at the same time). The files contain a private key: keep them out of cloud folders and chats.
Never print a file's contents; only pass the path to `splittunnelctl`.

## 5. Describe the setup and apply it

Ask which apps and which direction:

- `"only"`: only these apps use the VPN, everything else keeps the normal connection (typical: a browser, a
  download or streaming app).
- `"except"`: everything uses the VPN except these apps (typical: banking, video calls, local streaming).

Write a setup file next to the user's WireGuard files, then apply it:

```json
{
  "mode": "only",
  "apps": ["Safari", "/Applications/Some App.app", "org.videolan.vlc"],
  "servers": ["~/Downloads/wireguard/*.conf"],
  "server": "auto",
  "dns": true,
  "quitApps": true,
  "enabled": true
}
```

```sh
splittunnelctl apply ~/Downloads/wireguard/splittunnel.json
```

Apps can be names (as in /Applications), paths, or bundle ids. `apply` imports the servers, sets mode and apps,
switches protection on and waits until the tunnel is up. Single steps are possible too: `splittunnelctl help`.

## 6. Prove it works

```sh
splittunnelctl leaktest
```

`protected, VPN connection asleep` in the status (JSON: `"sleeping": true`) is normal: no selected app is running. It wakes by
itself, and the leak test wakes it too.

Every check must say PASS: VPN exit, what a protected app reveals (web, WebRTC/UDP, IPv6, DNS), the firewall, the IP of
the other apps, and whether the selected apps are recognised. `FAIL` is a problem to solve before the user relies on it.
`????` means a check got no answer: wait a moment and run the test again, and do not report it as passed. Show the user the result in one
or two sentences. Then point them to the shield in the menu bar: it shows the state, and Settings holds everything
you configured.

## 7. Offer to stay in control

Offer to connect SplitTunnel to the user's assistant, and do it if they agree. For Claude Code:

```sh
claude mcp add --scope user splittunnel -- /usr/local/bin/splittunnelctl mcp
```

After a restart of the assistant the tools `status`, `add_apps`, `use_server`, `leak_test` and so on work in every project.
Without it, `splittunnelctl` does the same. `splittunnelctl apps --all --json` finds the right app. The app opens at
login by default; `splittunnelctl set open-at-login off` changes that, protection runs without the app.

Before you do anything that can show the real IP (protection off, removing apps in "only" mode, changing the mode, pause,
`fail-open`, uninstall), make sure the user asked for exactly that.

## Problems

- `splittunnelctl doctor` explains the state and lists fixes. Logs: `splittunnelctl logs` and
  `splittunnelctl logs 50 engine`.
- "No VPN server answers": wrong or expired WireGuard file, the same key in use on another device, or the provider
  blocks the network. Try another server file.
- Another VPN reported as conflict: disconnect it.
- No internet at all and the tool does not answer: `sudo launchctl bootout system/io.github.seliem-attia.splittunnel.helper; sudo /sbin/pfctl -a com.apple/260.SplitTunnel -F all`
  (the user runs it, it asks for their password). Nothing is protected afterwards, until the next restart or `install-helper`.
- A selected app is quit right after it starts: it runs from another place than the one in the list. `splittunnelctl status`
  says from where; move it to /Applications and add it again.
- Uninstall: `splittunnelctl uninstall` (macOS asks for the password), then move the app to the Trash.

## Updating

`git pull`, build and copy the app as in step 2, then open it: the app sees that its background service is older and
asks once for the password to update it. Or run `splittunnelctl install-helper` from the new app bundle.

# Security

## What SplitTunnel protects against

- The VPN connection drops or a server stops answering: tunneled apps are blocked, they do not fall back to your own connection.
- The tunnel engine crashes or is stopped: a firewall rule refuses all non-root internet traffic that does not go through the tunnel interface.
- An app binds directly to Wi-Fi/Ethernet to get around the routing table: refused by the same rule.
- The tunnel engine stays down and the firewall is lifted so the rest of the Mac can work ("only selected" mode): the selected apps are quit and quit again within a fraction of a second if restarted (option on by default).
- Protection switched off by you is not a protected state: selected apps then use the normal connection.

## What it does not protect against

- Malware running under your user account. It can talk to the helper like the menu bar app does and change the settings.
- Programs running as root. The firewall rule applies to non-root programs only (the tunnel engine itself runs as root).
- Traffic of other programs a selected app starts (browser links, external players).

## What runs as root

Everything that runs as root is in this repository: `splittunnel-helper` (Swift), `mihomo` (built from the pinned upstream tag in `mihomo/VERSION` plus the patches in `mihomo/patches/`), `scripts/install-helper.sh`, `scripts/uninstall.sh`, `scripts/pf.anchor`. The installer copies them to a root-owned folder (`/Library/Application Support/SplitTunnel/bin`); the copies inside the app bundle are never executed as root. `SHA256SUMS` in `Contents/Resources/helper/` lists the checksums of a build.

WireGuard private keys are stored in `/Library/Application Support/SplitTunnel/servers/` (root only, mode 600) and in the generated mihomo configuration (root only, mode 600). They are never sent to the menu bar app after import.

The installer adds the root-owned mihomo to the allow list of the macOS application firewall (`socketfilterfw`), because it accepts the connections the tunnel interface hands it; the uninstaller removes the entry. The mihomo controller listens on `127.0.0.1:9097` with a random secret that changes on every engine start. A SOCKS listener on `127.0.0.1:17990` exits through the VPN and is used for the exit IP check.

## Reporting a problem

Please open a GitHub issue, or for anything sensitive use GitHub's private vulnerability reporting on this repository.

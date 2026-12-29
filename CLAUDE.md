# SplitTunnel

Per-app split tunneling for macOS with a kill switch. Menu bar app (Swift/SwiftUI), root helper (LaunchDaemon),
patched mihomo as tunnel engine, pf anchor as firewall. Read README.md for the design.

## Setting it up for someone

Use the skill `.claude/skills/install-splittunnel/SKILL.md`. In short: build with `scripts/build-app.sh`, copy the app to
/Applications, `splittunnelctl install-helper` (the user enters the admin password in a macOS dialog), then
`splittunnelctl apply setup.json` (see `docs/setup.example.json`) and `splittunnelctl leaktest`.

Afterwards offer to connect the MCP server, so the user's assistant can control SplitTunnel from any project:
`claude mcp add --scope user splittunnel -- /usr/local/bin/splittunnelctl mcp`.

`splittunnelctl help` lists every command. Exit codes: 0 ok, 1 error, 2 not protected or a check failed, 3 helper not running.

## Working on the code

- Assistants come first: whatever the app can do must also work in `splittunnelctl` and as a tool in
  `Sources/SplitTunnelCore/MCP.swift`. Mark tools that can show the real IP or delete data as `.weakens`.
- Look: colors and own controls live in `Sources/SplitTunnel/Style.swift` and `Shield.swift`; switches, menus, tables and
  dialogs stay standard macOS controls.
- `swift build`, `swift test`. If it says that the plugin for `TestingMacros` was not found: `swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`.
- `bash scripts/build-app.sh` builds `dist/SplitTunnel.app` (first run builds mihomo with Go).
- Never replace the installed app while it runs: quit it, then copy.
- App and helper share one version (`Sources/SplitTunnelCore/Paths.swift`). A newer app updates its helper on start.
- README screenshots: `dist/SplitTunnel.app/Contents/MacOS/SplitTunnel --snapshot docs/screenshots` (example data only).
- No personal data, app names of the maintainer's own setup or real IPs in examples, tests or screenshots.

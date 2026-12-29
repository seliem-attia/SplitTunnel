# SplitTunnel (notes for AI assistants; same as CLAUDE.md)

Per-app split tunneling for macOS with a kill switch. Menu bar app (Swift/SwiftUI), root helper (LaunchDaemon),
patched mihomo as tunnel engine, pf anchor as firewall. Read README.md for the design.

## Setting it up for someone

Use the skill `.claude/skills/install-splittunnel/SKILL.md`. In short: build with `scripts/build-app.sh`, copy the app to
/Applications, `splittunnelctl install-helper` (the user enters the admin password in a macOS dialog), then
`splittunnelctl apply setup.json` (see `docs/setup.example.json`) and `splittunnelctl leaktest`.

`splittunnelctl help` lists every command. Exit codes: 0 ok, 1 error, 2 not protected or a check failed, 3 helper not running.

## Working on the code

- `swift build`, `swift test` (if a macro plugin fails right after a clean build, run it again).
- `bash scripts/build-app.sh` builds `dist/SplitTunnel.app` (first run builds mihomo with Go).
- Never replace the installed app while it runs: quit it, then copy.
- App and helper share one version (`Sources/SplitTunnelCore/Paths.swift`). A newer app updates its helper on start.
- README screenshots: `dist/SplitTunnel.app/Contents/MacOS/SplitTunnel --snapshot docs/screenshots` (example data only).
- No personal data, app names of the maintainer's own setup or real IPs in examples, tests or screenshots.

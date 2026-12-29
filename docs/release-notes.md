Built by GitHub Actions from the tagged source. Apple Silicon (arm64), macOS 15 or later.

**Verify the download**

```sh
shasum -a 256 -c SHA256SUMS.txt
gh attestation verify SplitTunnel-*-arm64.zip --repo seliem-attia/SplitTunnel
```

**Install**

1. Unzip and move `SplitTunnel.app` to `/Applications`.
2. The app is not notarized by Apple yet. On first open macOS refuses it: open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to SplitTunnel. Or build it yourself from source (see README).
3. In the menu bar: **Install helper …**, import your WireGuard files, choose apps, switch on, run the leak test.

AI assistants: see `CLAUDE.md` in the repository. `splittunnelctl` is installed with the helper and contains an MCP server (`splittunnelctl mcp`).

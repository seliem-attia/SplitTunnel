# Privacy

SplitTunnel has no accounts, no analytics, no telemetry and no update checks. It does not contact any server of its own.

Network requests made by SplitTunnel itself:

- Tunnel health checks to `https://cp.cloudflare.com/generate_204`, through the VPN (and, only when the tunnel seems dead, once over your normal connection to decide whether a restart helps).
- The leak test, only when you press it: `https://api.ipify.org` (fallback `https://ipv4.icanhazip.com`) through the VPN and through the path other apps use, and a TCP connection attempt to `1.1.1.1:443` that the firewall is expected to refuse.
- With "Resolve names inside the tunnel" on: DNS lookups of tunneled apps go to the DNS server of your WireGuard configuration (or `1.1.1.1`/`9.9.9.9` if it has none), inside the tunnel.

Settings, server files and logs stay on your Mac (see README, "Files").

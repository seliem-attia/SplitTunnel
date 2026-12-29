#!/bin/bash
# Installs or updates the SplitTunnel helper. Run as root, normally from the app
# ("Install helper"), which passes the folder with the bundled files:
#   sudo bash install-helper.sh /Applications/SplitTunnel.app/Contents/Resources/helper
# Copies the helper, the mihomo engine and the firewall rules to a root-owned folder,
# so nothing that runs as root can be replaced without an admin password.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "Please run with sudo."; exit 1; }

SRC="${1:-$(cd "$(dirname "$0")" && pwd)}"
SUPPORT="/Library/Application Support/SplitTunnel"
BIN="$SUPPORT/bin"
LABEL="io.github.seliem-attia.splittunnel.helper"
PLIST="/Library/LaunchDaemons/$LABEL.plist"

for f in splittunnel-helper mihomo pf.anchor; do
  [ -f "$SRC/$f" ] || { echo "Missing $SRC/$f"; exit 1; }
done

launchctl bootout "system/$LABEL" 2>/dev/null || true

install -d -o root -g wheel -m 755 "$SUPPORT" "$BIN"
install -d -o root -g wheel -m 700 "$SUPPORT/servers" "$SUPPORT/mihomo"

# Versions before 0.3 were called PerAppVPN: take over settings and servers, remove the rest.
OLD_LABEL="io.github.seliem-attia.perappvpn.helper"
OLD_SUPPORT="/Library/Application Support/PerAppVPN"
if [ -f "/Library/LaunchDaemons/$OLD_LABEL.plist" ] || [ -d "$OLD_SUPPORT" ]; then
  launchctl bootout "system/$OLD_LABEL" 2>/dev/null || true
  pkill -f "$OLD_SUPPORT/bin/mihomo" 2>/dev/null || true
  /sbin/pfctl -a com.apple/260.PerAppVPN -F all 2>/dev/null || true
  /usr/libexec/ApplicationFirewall/socketfilterfw --remove "$OLD_SUPPORT/bin/mihomo" >/dev/null 2>&1 || true
  [ -f "$SUPPORT/settings.json" ] || { [ -f "$OLD_SUPPORT/settings.json" ] && cp -p "$OLD_SUPPORT/settings.json" "$SUPPORT/settings.json"; } || true
  if [ -d "$OLD_SUPPORT/servers" ] && [ -z "$(ls -A "$SUPPORT/servers")" ]; then
    cp -p "$OLD_SUPPORT/servers/"* "$SUPPORT/servers/" 2>/dev/null || true
  fi
  rm -rf "$OLD_SUPPORT" /Library/Logs/PerAppVPN "/Library/LaunchDaemons/$OLD_LABEL.plist" /var/run/perappvpn.sock
  echo "Moved settings from PerAppVPN."
fi
install -d -o root -g wheel -m 755 /Library/Logs/SplitTunnel
install -o root -g wheel -m 755 "$SRC/splittunnel-helper" "$BIN/splittunnel-helper"
install -o root -g wheel -m 755 "$SRC/mihomo" "$BIN/mihomo"
install -o root -g wheel -m 644 "$SRC/pf.anchor" "$BIN/pf.anchor"
[ -f "$SRC/uninstall.sh" ] && install -o root -g wheel -m 755 "$SRC/uninstall.sh" "$BIN/uninstall.sh"
# Command line tool for scripts and assistants: /usr/local/bin/splittunnelctl
if [ -f "$SRC/splittunnelctl" ]; then
  install -o root -g wheel -m 755 "$SRC/splittunnelctl" "$BIN/splittunnelctl"
  install -d -o root -g wheel -m 755 /usr/local/bin
  ln -sf "$BIN/splittunnelctl" /usr/local/bin/splittunnelctl
fi

# The tunnel engine accepts connections only from this Mac (tunnel interface, localhost).
# Allow it in the macOS application firewall, so nobody gets an "accept incoming
# connections?" prompt, again after every update.
FW=/usr/libexec/ApplicationFirewall/socketfilterfw
if [ -x "$FW" ]; then
  "$FW" --add "$BIN/mihomo" >/dev/null 2>&1 || true
  "$FW" --unblockapp "$BIN/mihomo" >/dev/null 2>&1 || true
fi

cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$BIN/splittunnel-helper</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>2</integer>
  <key>StandardOutPath</key><string>/Library/Logs/SplitTunnel/helper.out.log</string>
  <key>StandardErrorPath</key><string>/Library/Logs/SplitTunnel/helper.out.log</string>
</dict>
</plist>
PL
chown root:wheel "$PLIST"
chmod 644 "$PLIST"
plutil -lint "$PLIST" >/dev/null

launchctl enable "system/$LABEL"
launchctl bootstrap system "$PLIST"
for _ in $(seq 1 20); do [ -S /var/run/splittunnel.sock ] && break; sleep 0.25; done
[ -S /var/run/splittunnel.sock ] && echo "SplitTunnel helper installed." || { echo "Helper did not start, see /Library/Logs/SplitTunnel/"; exit 1; }

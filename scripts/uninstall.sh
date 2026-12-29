#!/bin/bash
# Removes the SplitTunnel helper, the firewall rules and all settings and server files.
#   sudo bash uninstall.sh
set -uo pipefail
[ "$(id -u)" = 0 ] || { echo "Please run with sudo."; exit 1; }
LABEL="io.github.seliem-attia.splittunnel.helper"
launchctl bootout "system/$LABEL" 2>/dev/null
pkill -f '^/Library/Application Support/SplitTunnel/bin/mihomo' 2>/dev/null
/sbin/pfctl -a 'com.apple/260.SplitTunnel' -F all 2>/dev/null
/usr/libexec/ApplicationFirewall/socketfilterfw --remove "/Library/Application Support/SplitTunnel/bin/mihomo" >/dev/null 2>&1
rm -f "/Library/LaunchDaemons/$LABEL.plist" /var/run/splittunnel.sock
[ -L /usr/local/bin/splittunnelctl ] && rm -f /usr/local/bin/splittunnelctl
rm -rf "/Library/Application Support/SplitTunnel" /Library/Logs/SplitTunnel
echo "SplitTunnel helper removed. The app itself can be moved to the Trash."

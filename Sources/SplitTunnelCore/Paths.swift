import Foundation

/// Fixed names and locations shared by the menu bar app, the helper and the scripts.
/// Keep in sync with scripts/install-helper.sh.
public enum Paths {
    public static let version = "0.7.2"

    /// Root-owned home of the helper: binaries, settings, WireGuard files, mihomo config.
    public static let supportDir = "/Library/Application Support/SplitTunnel"
    public static let binDir = supportDir + "/bin"
    public static let helperBinary = binDir + "/splittunnel-helper"
    public static let mihomoBinary = binDir + "/mihomo"
    public static let probeBinary = binDir + "/splittunnel-probe"
    /// Generated firewall rules (see PFRules), root only.
    public static let pfRulesFile = supportDir + "/pf.rules"
    public static let settingsFile = supportDir + "/settings.json"
    /// Copy of the last good settings, used if settings.json is damaged.
    public static let settingsBackup = supportDir + "/settings.backup.json"
    public static let serversDir = supportDir + "/servers"
    public static let mihomoDir = supportDir + "/mihomo"
    public static let mihomoConfig = mihomoDir + "/config.yaml"
    public static let logDir = "/Library/Logs/SplitTunnel"
    public static let helperLog = logDir + "/helper.log"
    public static let mihomoLog = logDir + "/mihomo.log"

    /// Local control socket of the helper (only root and the console user may talk to it).
    public static let socket = "/var/run/splittunnel.sock"

    public static let daemonLabel = "io.github.seliem-attia.splittunnel.helper"
    public static let daemonPlist = "/Library/LaunchDaemons/\(daemonLabel).plist"

    /// Gets the Mac back online without the app: stops the helper (it would put the rules back)
    /// and removes the rules. The helper starts again with the next restart of the Mac.
    public static let emergencyCommand = "sudo launchctl bootout system/\(daemonLabel); sudo /sbin/pfctl -a \(pfAnchor) -F all"

    /// pf anchor below com.apple/*, which macOS evaluates without touching /etc/pf.conf.
    public static let pfAnchor = "com.apple/260.SplitTunnel"
    /// Fixed tunnel interface name the pf anchor refers to.
    public static let tunDevice = "utun233"

    /// mihomo controller, only on loopback, protected by a random secret.
    public static let apiHost = "127.0.0.1"
    public static let apiPort = 9097
    /// Local SOCKS port that always exits through the VPN group (exit IP check, leak test).
    public static let checkPort = 17990
}

import AppKit
import SplitTunnelCore
import SwiftUI
import UniformTypeIdentifiers

/// Local view state. (The SwiftUI @State macro needs Xcode's macro plugins; the Command Line
/// Tools do not ship them, so plain ObservableObjects keep the project buildable without Xcode.)
final class Box<T>: ObservableObject {
    @Published var value: T
    init(_ value: T) { self.value = value }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, apps, servers, protection, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .apps: return "Apps"
        case .servers: return "Servers"
        case .protection: return "Protection"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .apps: return "square.grid.2x2"
        case .servers: return "server.rack"
        case .protection: return "lock.shield"
        case .about: return "info.circle"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @StateObject private var tab: Box<SettingsTab>

    init(model: AppModel, tab: SettingsTab = .general) {
        self.model = model
        _tab = StateObject(wrappedValue: Box(tab))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(SettingsTab.allCases) { t in
                    Button { tab.value = t } label: {
                        VStack(spacing: 4) {
                            Image(systemName: t.symbol).font(.system(size: 18)).frame(height: 22)
                            Text(t.title).font(.system(size: 11, weight: .medium))
                        }
                    }
                    .buttonStyle(TabButton(selected: tab.value == t))
                    .accessibilityAddTraits(tab.value == t ? .isSelected : [])
                }
            }
            .padding(.top, 2).padding(.bottom, 10)
            .frame(maxWidth: .infinity)
            Divider()
            SettingsPane(tab: tab.value, model: model)
        }
        .frame(width: 560, height: 600)
        .tint(Brand.accent)
        .disabled(model.busy)
    }
}

/// One pane, also rendered on its own for the README screenshots.
struct SettingsPane: View {
    let tab: SettingsTab
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            if !model.helperReachable && tab != .about {
                HelperMissingPane(model: model)
            } else {
                switch tab {
                case .general: GeneralPane(model: model)
                case .apps: AppsPane(model: model)
                case .servers: ServersPane(model: model)
                case .protection: ProtectionPane(model: model)
                case .about: AboutPane(model: model)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Helper missing

private struct HelperMissingPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "shield.slash")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.secondary)
            Text("Helper not installed").font(.title3.bold())
            Text("SplitTunnel needs a small helper that runs in the background with administrator rights. It sets up the tunnel and the firewall rule that keeps the selected apps from leaking.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)
            Button("Install helper …") { model.installHelper() }
                .buttonStyle(BrandButton())
            ErrorLine(model: model)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ErrorLine: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let err = model.lastError {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(err).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if model.needsRelaunch {
                    Button("Relaunch") { model.relaunch() }
                }
                Button { model.lastError = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
            }
            .font(.callout)
            .padding(10)
            .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

// MARK: - General

private struct GeneralPane: View {
    @ObservedObject var model: AppModel
    @AppStorage("notifications") private var notifications = true
    @AppStorage("startNotice") private var startNotice = true

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ShieldView(look: model.shieldLook, scanning: model.leakTestRunning, asleep: model.status?.sleeping == true, frozenAt: model.frozenAnimation)
                        .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.stateText).font(.headline)
                        Text(model.stateDetail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("Protection", isOn: Binding(get: { model.settings.enabled }, set: { model.setEnabled($0) }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                .padding(.vertical, 4)
            }
            Section("Which apps use the VPN") {
                ModePicker(model: model, details: true).padding(.vertical, 4)
            }
            Section {
                Toggle("Open at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                Toggle(isOn: $notifications) {
                    Text("Notifications")
                    Text("When an app is quit or not protected, when the tunnel fails or comes back, and leak test results.")
                }
                Toggle(isOn: $startNotice) {
                    Text("Confirm protection when a selected app starts")
                    Text("Only in \"only these apps\" mode.")
                }
                .disabled(!notifications || model.settings.mode != .onlySelected)
                if notifications && model.notificationsBlocked {
                    LabeledContent {
                        Button("Open System Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                        }
                    } label: {
                        Label("macOS blocks notifications of SplitTunnel", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            } footer: {
                Text("Protection keeps running while this app is closed. Notifications need the app to be open.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ErrorLine(model: model)
        }
        .formStyle(.grouped)
    }
}

// MARK: - Apps

private struct AppsPane: View {
    @ObservedObject var model: AppModel
    @StateObject private var selection = Box(Set<String>())
    @StateObject private var dropTargeted = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.settings.mode == .onlySelected
                 ? "These apps can only go online through the VPN."
                 : "These apps bypass the VPN and use your normal connection.")
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 10)
            List(selection: $selection.value) {
                ForEach(model.settings.apps) { app in
                    AppSettingsRow(app: app, model: model).tag(app.path)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .overlay {
                if model.settings.apps.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "square.dashed").font(.system(size: 30, weight: .light))
                        Text("Drop apps here or press +")
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Brand.accent, lineWidth: dropTargeted.value ? 2 : 0))
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted.value) { providers in
                loadURLs(providers) { urls in model.addApps(urls.filter { $0.pathExtension == "app" }) }
                return true
            }
            .onDeleteCommand { removeSelected() }
            .padding(.horizontal, 20)
            HStack(spacing: 0) {
                Menu {
                    Button("Choose from Applications …") { model.chooseApps() }
                    let running = model.runningApps
                    if !running.isEmpty {
                        Section("Running") {
                            ForEach(running, id: \.processIdentifier) { app in
                                Button(app.localizedName ?? app.bundleURL!.lastPathComponent) { model.addApps([app.bundleURL!]) }
                            }
                        }
                    }
                } label: { Image(systemName: "plus").frame(width: 22, height: 18) }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Add app")
                Divider().frame(height: 16).padding(.horizontal, 6)
                Button { removeSelected() } label: { Image(systemName: "minus").frame(width: 22, height: 18) }
                    .buttonStyle(.borderless)
                    .disabled(selection.value.isEmpty)
                    .help("Remove selected apps")
                Spacer()
                ErrorLine(model: model)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
        }
    }

    private func removeSelected() {
        model.removeApps(paths: selection.value)
        selection.value = []
    }
}

private struct AppSettingsRow: View {
    let app: AppEntry
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                .resizable()
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                Text(app.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if !FileManager.default.fileExists(atPath: app.path) {
                Label("Not found", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            } else if model.isRunning(app) {
                let n = model.connections(for: app)
                Text(n > 0 ? "\(n) via VPN" : "Running")
                    .font(.caption)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Brand.accent.opacity(0.13), in: Capsule())
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Servers

private struct ServersPane: View {
    @ObservedObject var model: AppModel
    @StateObject private var selection = Box(Set<String>())
    @StateObject private var dropTargeted = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Server")
                Picker("Server", selection: Binding(get: { model.settings.fixedServer ?? "" },
                                                    set: { model.selectServer($0.isEmpty ? nil : $0) })) {
                    Text("Automatic (fastest reachable)").tag("")
                    if !model.servers.isEmpty { Divider() }
                    ForEach(model.servers) { s in Text(s.name).tag(s.name) }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
                Spacer()
                Button { model.testServers() } label: { Label("Measure", systemImage: "speedometer") }
                    .disabled(model.servers.isEmpty || !model.settings.enabled)
                    .help("Measure the response time of every server through the tunnel")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 10)
            Table(model.servers, selection: $selection.value) {
                TableColumn("") { s in
                    if model.status?.currentServer == s.name && model.status?.state == .protected && model.status?.sleeping != true {
                        Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.green)
                            .help("In use")
                    }
                }
                .width(14)
                TableColumn("Name", value: \.name)
                TableColumn("Endpoint", value: \.endpoint)
                TableColumn("Response") { s in
                    if let d = model.delays[s.name] {
                        Latency(ms: d)
                    } else {
                        Text("–").foregroundStyle(.tertiary)
                    }
                }
                .width(80)
            }
            .overlay {
                if model.servers.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "doc.badge.plus").font(.system(size: 30, weight: .light))
                        Text("Drop WireGuard files (.conf) here or press +")
                        Text("Proton VPN, Mullvad, IVPN, AirVPN, your own server …").font(.caption)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Brand.accent, lineWidth: dropTargeted.value ? 2 : 0))
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted.value) { providers in
                loadURLs(providers) { urls in model.importServers(urls: urls) }
                return true
            }
            .onDeleteCommand { removeSelected() }
            .padding(.horizontal, 20)
            HStack(spacing: 0) {
                Button { model.importServers() } label: { Image(systemName: "plus").frame(width: 22, height: 18) }
                    .buttonStyle(.borderless)
                    .help("Import WireGuard configuration")
                Divider().frame(height: 16).padding(.horizontal, 6)
                Button { removeSelected() } label: { Image(systemName: "minus").frame(width: 22, height: 18) }
                    .buttonStyle(.borderless)
                    .disabled(selection.value.isEmpty)
                    .help("Remove selected servers")
                Spacer()
                Text("Use configurations made for this Mac only. WireGuard keys cannot be shared between devices.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
            ErrorLine(model: model).padding(.horizontal, 20).padding(.bottom, 8)
        }
    }

    private func removeSelected() {
        for s in model.servers where selection.value.contains(s.name) { model.removeServer(s) }
        selection.value = []
    }
}

// MARK: - Protection

private struct ProtectionPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: binding(\.tunnelDNS)) {
                    Text("Resolve names inside the tunnel")
                    Text("DNS lookups of tunneled apps go to the VPN provider, not to your network's resolver.")
                }
                Toggle(isOn: binding(\.quitAppsWhenUnprotected)) {
                    Text("Keep selected apps closed when they would not be protected")
                    Text("Only in \"only the selected apps\" mode: when the firewall is lifted or cannot be enabled, or when a copy runs from another folder.")
                }
                .disabled(model.settings.mode != .onlySelected)
                Toggle(isOn: Binding(get: { model.settings.failOpenAfterSeconds > 0 },
                                     set: { on in var s = model.settings; s.failOpenAfterSeconds = on ? 60 : 0; model.save(s) })) {
                    Text("Give the rest of the Mac its connection back if the tunnel engine fails")
                    Text("Off (recommended): the firewall stays closed until the engine is back, nothing can leak. On: after the time below, the selected apps are quit and the rest of the Mac goes online normally.")
                }
                .disabled(model.settings.mode != .onlySelected)
                if model.settings.failOpenAfterSeconds > 0 {
                    Stepper(value: Binding(get: { model.settings.failOpenAfterSeconds },
                                           set: { v in var s = model.settings; s.failOpenAfterSeconds = v; model.save(s) }),
                            in: 10...600, step: 10) {
                        Text("After \(model.settings.failOpenAfterSeconds) s")
                    }
                    .disabled(model.settings.mode != .onlySelected)
                }
            }
            Section("Leak test") {
                HStack {
                    Text("Checks the VPN exit, the IP of the other apps, and that nothing can go around the tunnel.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(model.leakTestRunning ? "Testing …" : "Run leak test") { model.runLeakTest() }
                        .buttonStyle(SoftButton())
                        .disabled(model.leakTestRunning)
                }
                if let r = model.leakTest {
                    ForEach(r.checks) { c in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: c.outcome == .passed ? "checkmark.circle.fill" : c.outcome == .failed ? "xmark.octagon.fill" : "questionmark.circle.fill")
                                .foregroundStyle(c.outcome == .passed ? .green : c.outcome == .failed ? .red : .orange)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.title)
                                Text(c.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Section("Troubleshooting") {
                LabeledContent("Logs") {
                    Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: Paths.logDir)) }
                }
                LabeledContent {
                    Button("Copy command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Paths.emergencyCommand, forType: .string)
                    }
                } label: {
                    Text("Emergency off")
                    Text("If the Mac has no internet and this app does not respond, run it in Terminal.")
                }
                LabeledContent {
                    Button("Uninstall …", role: .destructive) { model.uninstallHelper() }
                } label: {
                    Text("Uninstall helper")
                    Text("Removes the helper, firewall rule, settings and imported servers.")
                }
            }
            ErrorLine(model: model)
        }
        .formStyle(.grouped)
    }

    private func binding(_ kp: WritableKeyPath<SplitTunnelCore.Settings, Bool>) -> Binding<Bool> {
        Binding(get: { model.settings[keyPath: kp] }, set: { v in
            var s = model.settings
            s[keyPath: kp] = v
            model.save(s)
        })
    }
}

// MARK: - About

private struct AboutPane: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
                .padding(.top, 24)
            Text("SplitTunnel").font(.title.bold())
            Text("Split tunneling with a kill switch, per app.").foregroundStyle(.secondary)
            // App and helper are one product: one version. The helper is only mentioned
            // while it still has to catch up with the app.
            Text(String(format: L("Version %@"), model.bundledHelperVersion))
                .font(.callout)
                .padding(.top, 6)
            if model.helperOutdated {
                UpdateBanner(model: model).frame(maxWidth: 320)
            }
            Spacer()
            HStack(spacing: 16) {
                Link("Source code", destination: URL(string: "https://github.com/seliem-attia/SplitTunnel")!)
                Link("Report a problem", destination: URL(string: "https://github.com/seliem-attia/SplitTunnel/issues")!)
            }
            Text("GPL-3.0 · Tunnel engine: mihomo · Not affiliated with any VPN provider")
                .font(.caption).foregroundStyle(.tertiary)
                .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Drag and drop

private func loadURLs(_ providers: [NSItemProvider], _ done: @escaping @MainActor ([URL]) -> Void) {
    let group = DispatchGroup()
    let lock = NSLock()
    var urls: [URL] = []
    for p in providers {
        group.enter()
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            if let url { lock.lock(); urls.append(url); lock.unlock() }
            group.leave()
        }
    }
    group.notify(queue: .main) { MainActor.assumeIsolated { done(urls) } }
}

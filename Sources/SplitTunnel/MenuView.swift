import AppKit
import SplitTunnelCore
import SwiftUI

struct MenuView: View {
    @ObservedObject var model: AppModel
    var openSettings: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let err = model.lastError {
                HStack(alignment: .top) {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .onTapGesture { model.lastError = nil }
                    if model.needsRelaunch {
                        Spacer()
                        Button(L("Relaunch")) { model.relaunch() }.font(.caption)
                    }
                }
            }
            if !model.helperReachable {
                installSection
            } else {
                if model.helperOutdated {
                    UpdateBanner(model: model)
                }
                modeSection
                Divider()
                appsSection
                Divider()
                serversSection
                Divider()
                toolsSection
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 360)
        .disabled(model.busy)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            ShieldView(look: model.shieldLook,
                       traffic: (model.status?.vpnRateDown ?? 0) + (model.status?.vpnRateUp ?? 0) > 20_000,
                       scanning: model.leakTestRunning, frozenAt: model.frozenAnimation)
                .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.stateText).font(.title3.weight(.semibold))
                if let st = model.status {
                    if let server = st.currentServer, st.state != .off {
                        Text(String(format: L("Server: %@"), server)).font(.caption).foregroundStyle(.secondary)
                    }
                    if st.state == .protected || st.vpnRateDown > 0 {
                        HStack(spacing: 8) {
                            Label(formatBytes(st.vpnRateDown) + "/s", systemImage: "arrow.down")
                            Label(formatBytes(st.vpnRateUp) + "/s", systemImage: "arrow.up")
                        }
                        .labelStyle(TightLabel())
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .help(String(format: L("%@ through the VPN since the helper started"), formatBytes(st.vpnBytes)))
                    }
                    if let until = st.pausedUntil {
                        Text(String(format: L("Paused until %@"), until.formatted(date: .omitted, time: .shortened)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let vpn = st.foreignVPN {
                        Text(String(format: L("Another VPN (%@) is connected. Disconnect it, two VPNs at once do not work."), vpn))
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    if let msg = st.message {
                        Text(L(msg)).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(st.appProblems ?? [], id: \.self) { p in
                        Text(L(p)).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    if model.settings.enabled, model.settings.tunnelDNS, st.dnsThroughTunnel == false {
                        Text(AppModel.dnsWarning).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
            if model.helperReachable {
                Toggle("", isOn: Binding(get: { model.settings.enabled }, set: { model.setEnabled($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .help(L("Protection on or off"))
            }
        }
        .padding(10)
        .background(model.stateColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: Install

    private var installSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("SplitTunnel needs a small helper that runs in the background with administrator rights. It sets up the tunnel and the firewall rule that keeps the selected apps from leaking."))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Button(L("Install helper …")) { model.installHelper() }
                .buttonStyle(.borderedProminent)
        }
    }

    // MARK: Mode

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("", selection: Binding(get: { model.settings.mode }, set: { model.setMode($0) })) {
                Text(L("Only these apps use the VPN")).tag(RoutingMode.onlySelected)
                Text(L("Everything uses the VPN except these apps")).tag(RoutingMode.allExceptSelected)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
        }
    }

    // MARK: Apps

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("Apps")).font(.subheadline.bold())
                Spacer()
                Menu {
                    Button(L("Choose from Applications …")) { model.chooseApps() }
                    let running = model.runningApps
                    if !running.isEmpty {
                        Divider()
                        ForEach(running, id: \.processIdentifier) { app in
                            Button(app.localizedName ?? app.bundleURL!.lastPathComponent) {
                                model.addApps([app.bundleURL!])
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L("Add app"))
            }
            if model.settings.apps.isEmpty {
                Text(model.settings.mode == .onlySelected
                     ? L("No apps yet. Add the apps that may only go online through the VPN.")
                     : L("No apps yet. Add the apps that should bypass the VPN."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(model.settings.apps) { app in
                    AppRow(app: app, model: model)
                }
            }
        }
    }

    // MARK: Servers

    private var serversSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("VPN servers")).font(.subheadline.bold())
                Spacer()
                if !model.servers.isEmpty {
                    Button { model.testServers() } label: { Image(systemName: "speedometer") }
                        .buttonStyle(.borderless)
                        .help(L("Measure response times"))
                }
                Button { model.importServers() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help(L("Import WireGuard configuration"))
            }
            if model.servers.isEmpty {
                Text(L("Import one or more WireGuard files from your VPN provider (Proton VPN, Mullvad, IVPN, AirVPN, your own server …)."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker(L("Server"), selection: Binding(get: { model.settings.fixedServer ?? "" },
                                                       set: { model.selectServer($0.isEmpty ? nil : $0) })) {
                    Text(L("Automatic (fastest)")).tag("")
                    ForEach(model.servers) { s in Text(s.name).tag(s.name) }
                }
                ForEach(model.servers) { s in
                    HStack {
                        Text(s.name).font(.caption)
                        if let d = model.delays[s.name] {
                            Text(d > 0 ? "\(d) ms" : L("no answer"))
                                .font(.caption2).foregroundStyle(d > 0 ? Color.secondary : Color.red)
                        }
                        Spacer()
                        if model.status?.currentServer == s.name {
                            Image(systemName: "checkmark").font(.caption)
                        }
                        Button { model.removeServer(s) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help(L("Remove server"))
                    }
                }
            }
        }
    }

    // MARK: Tools

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(model.leakTestRunning ? L("Testing …") : L("Run leak test")) { model.runLeakTest() }
                    .disabled(model.leakTestRunning)
                if model.settings.mode == .allExceptSelected && model.settings.enabled {
                    if model.status?.pausedUntil != nil {
                        Button(L("Resume")) { model.resume() }
                    } else {
                        Button(L("Pause 10 min")) { model.pause(minutes: 10) }
                            .help(L("For 10 minutes everything uses the normal connection, e.g. for a hotel login page."))
                    }
                }
            }
            if let r = model.leakTest { LeakResults(result: r) }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Button {
                openSettings()
            } label: {
                Label(L("Settings …"), systemImage: "gearshape")
            }
            .buttonStyle(.borderless)
            .font(.caption)
            Spacer()
            Button(L("Quit")) { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
                .font(.caption)
        }
    }
}

private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// One line when everything passed (click for the list); failures are always spelled out.
struct LeakResults: View {
    let result: LeakTest.Result
    @StateObject private var open = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if result.passed {
                Button { open.value.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(String(format: L("All %d checks passed"), result.checks.count)).font(.caption.bold())
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open.value ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            ForEach(result.checks.filter { open.value || $0.outcome != .passed }) { c in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: c.outcome == .passed ? "checkmark" : c.outcome == .failed ? "xmark.octagon.fill" : "questionmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(c.outcome == .passed ? .green : c.outcome == .failed ? .red : .orange)
                        .frame(width: 14)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.title).font(.caption.bold())
                        Text(c.detail).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((result.passed ? Color.green : result.failed ? Color.red : Color.orange).opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct AppRow: View {
    let app: AppEntry
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                .resizable()
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 0) {
                Text(app.name).font(.callout)
                let n = model.connections(for: app)
                if model.isRunning(app) {
                    Text(n > 0 ? String(format: L("running · %d connections via VPN"), n) : L("running"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if !FileManager.default.fileExists(atPath: app.path) {
                    Text(L("App not found at this path")).font(.caption2).foregroundStyle(.orange)
                }
            }
            Spacer()
            Button { model.removeApp(app) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help(L("Remove from list"))
        }
    }
}

/// Shown only when the app was updated but its helper not yet (the password prompt was cancelled).
struct UpdateBanner: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text("SplitTunnel was updated. Enter your password once to finish the update.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Finish update …") { model.installHelper() }
                    .controlSize(.small)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}

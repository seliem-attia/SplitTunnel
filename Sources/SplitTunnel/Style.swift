import SplitTunnelCore
import SwiftUI

/// The SplitTunnel look: the colors of the shield plus a few parts of our own. Switches, menus,
/// tables and dialogs stay the standard macOS ones (keyboard, VoiceOver and future macOS
/// versions keep working) and only take the color.
enum Brand {
    /// Shield green, dark enough for white text; lighter in dark mode.
    static let accent = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.20, green: 0.72, blue: 0.55, alpha: 1)
            : NSColor(srgbRed: 0.03, green: 0.49, blue: 0.43, alpha: 1)
    })
    /// Gray for side actions. (.secondary would become a pale tint inside a button.)
    static let quiet = Color(nsColor: .secondaryLabelColor)
    static let fill = LinearGradient(colors: [Color(red: 0.07, green: 0.55, blue: 0.44), Color(red: 0.02, green: 0.44, blue: 0.40)],
                                     startPoint: .top, endPoint: .bottom)
}

/// Main action of a view.
struct BrandButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Brand.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .contentShape(Rectangle())
    }
}

/// Everything else that is worth a button.
struct SoftButton: ButtonStyle {
    var wide = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .foregroundStyle(Brand.accent)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: wide ? .infinity : nil)
            .background(Brand.accent.opacity(configuration.isPressed ? 0.22 : 0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(enabled ? 1 : 0.5)
            .contentShape(Rectangle())
    }
}

/// Icon and name in the bar on top of the settings window.
struct TabButton: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? Brand.accent : Brand.quiet)
            .frame(width: 84, height: 50)
            .background(Brand.accent.opacity(selected ? 0.13 : (configuration.isPressed ? 0.07 : 0)),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
    }
}

/// The two modes as cards. The picture says it all: which of the four apps go through the VPN.
struct ModePicker: View {
    @ObservedObject var model: AppModel
    var details = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            card(.onlySelected, L("Only these apps"), L("use the VPN"),
                 L("Everything else keeps your normal connection. If the tunnel is down, the selected apps are blocked."))
            card(.allExceptSelected, L("All except these"), L("use the VPN"),
                 L("The selected apps keep your normal connection. If the tunnel is down, everything else is blocked."))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Which apps use the VPN"))
    }

    private func card(_ mode: RoutingMode, _ title: String, _ line: String, _ detail: String) -> some View {
        let on = model.settings.mode == mode
        return Button { if !on { model.setMode(mode) } } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 9) {
                    ModeGlyph(mode: mode, on: on).frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).font(.callout.weight(.semibold))
                        Text(line).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                if details {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(on ? Brand.accent.opacity(0.11) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(on ? Brand.accent : Color.primary.opacity(0.10), lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(detail)
        .accessibilityLabel(title + " " + line)
        .accessibilityHint(detail)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Four apps: the filled ones use the VPN.
private struct ModeGlyph: View {
    let mode: RoutingMode
    let on: Bool

    var body: some View {
        Canvas { ctx, size in
            let gap = size.width * 0.14, side = (size.width - gap) / 2
            for i in 0..<4 {
                let r = CGRect(x: CGFloat(i % 2) * (side + gap), y: CGFloat(i / 2) * (side + gap), width: side, height: side)
                let special = i == 0
                let filled = (mode == .onlySelected) == special
                let path = Path(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), cornerRadius: side * 0.3, style: .continuous)
                let color: Color = on ? Brand.accent : .secondary
                if filled { ctx.fill(path, with: .color(color)) } else { ctx.stroke(path, with: .color(color.opacity(0.55)), lineWidth: 1.3) }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Choose a server and see how it does, in one list.
struct ServerList: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 2) {
            row(nil, L("Fastest server"))
            if model.servers.count > 6 {
                ScrollView { rows }.frame(height: 186)
            } else {
                rows
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 2) { ForEach(model.servers) { s in row(s, s.name) } }
    }

    private func row(_ server: ServerInfo?, _ title: String) -> some View {
        let chosen = model.settings.fixedServer == server?.name
        let inUse = server != nil && model.status?.currentServer == server?.name && model.settings.enabled && model.status?.sleeping != true
        return HStack(spacing: 8) {
            Button { if !chosen { model.selectServer(server?.name) } } label: {
                HStack(spacing: 8) {
                    ZStack {
                        Circle().strokeBorder(chosen ? Brand.accent : Color.secondary.opacity(0.5), lineWidth: chosen ? 4 : 1.2)
                    }
                    .frame(width: 13, height: 13)
                    Text(title).font(.callout).lineLimit(1)
                    if inUse {
                        Text(L("in use")).font(.caption2.weight(.medium)).foregroundStyle(Brand.accent)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Brand.accent.opacity(0.13), in: Capsule())
                    }
                    Spacer(minLength: 4)
                    if let s = server, let d = model.delays[s.name] { Latency(ms: d) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title + (inUse ? ", " + L("in use") : ""))
            .accessibilityAddTraits(chosen ? .isSelected : [])
            if let s = server {
                Button { model.removeServer(s) } label: { Image(systemName: "minus.circle").foregroundStyle(Brand.quiet) }
                    .buttonStyle(.borderless)
                    .help(L("Remove server"))
                    .accessibilityLabel(L("Remove server") + " " + s.name)
            }
        }
        .padding(.vertical, 3)
    }
}

/// Response time as three bars plus the number, so it does not depend on color.
struct Latency: View {
    let ms: Int

    var body: some View {
        HStack(spacing: 5) {
            if ms > 0 {
                let level = ms < 60 ? 3 : ms < 150 ? 2 : 1
                HStack(alignment: .bottom, spacing: 1.5) {
                    ForEach(1..<4, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 1).fill(i <= level ? Brand.accent : Color.secondary.opacity(0.3))
                            .frame(width: 3, height: CGFloat(3 + i * 2))
                    }
                }
                Text("\(ms) ms").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                Text(L("no answer")).font(.caption).foregroundStyle(.red)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

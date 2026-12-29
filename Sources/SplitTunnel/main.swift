import AppKit
import Combine
import ServiceManagement
import SwiftUI

// Plain AppKit lifecycle: a status item with an NSPopover and a regular settings window.
// (SwiftUI's MenuBarExtra window leaves a white frame behind when its content changes height.)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private var model: AppModel!
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var observation: AnyCancellable?
    private var lastLook: ShieldArt.Look?
    private var iconTimer: Timer?

    func applicationDidFinishLaunching(_ note: Notification) {
        LoginItem.applyDefault()
        model = AppModel()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        updateIcon()

        let hosting = NSHostingController(rootView: MenuView(model: model, openSettings: { [weak self] in
            self?.popover.performClose(nil)
            self?.showSettings()
        }))
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self

        observation = model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateIcon() }

        // First start without the helper: open the window that explains it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.model.helperReachable else { return }
            self.showSettings()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return true
    }

    private func updateIcon() {
        let look = model.shieldLook
        guard look != lastLook, let button = statusItem.button else { return }
        lastLook = look
        button.image = ShieldArt.menuBarImage(look)
        button.toolTip = "SplitTunnel: " + model.stateText
        button.setAccessibilityLabel("SplitTunnel: " + model.stateText)
        // The menu bar icon only moves while it connects.
        iconTimer?.invalidate()
        iconTimer = nil
        guard look == .connecting, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let start = Date()
        let timer = Timer(timeInterval: 1.0 / 12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                let phase = (Date().timeIntervalSince(start) / 1.5).truncatingRemainder(dividingBy: 1)
                self?.statusItem.button?.image = ShieldArt.menuBarImage(.connecting, phase: phase)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        iconTimer = timer
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            model.refresh()
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    /// Drop the closed window, so nothing keeps drawing in the background.
    func windowWillClose(_ note: Notification) {
        settingsWindow?.delegate = nil
        settingsWindow = nil
    }

    func showSettings() {
        model.checkNotificationPermission()
        model.refreshLoginItem()   // may have been changed with splittunnelctl
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: SettingsView(model: model))
            let window = NSWindow(contentViewController: hosting)
            window.title = "SplitTunnel Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("SplitTunnelSettings")
            if !window.setFrameUsingName("SplitTunnelSettings") { window.center() }
            window.delegate = self
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

/// `SplitTunnel --login-item on|off|status` for splittunnelctl: macOS lets only the app itself
/// change its login item.
enum LoginItem {
    /// Set once somebody decided (or the default was applied), so a later "off" stays off.
    static let decidedKey = "loginItemDecided"

    /// Open at login is on unless the user switches it off. Only for the installed app, not for
    /// a copy started from the build folder or the Downloads folder.
    static func applyDefault() {
        let path = Bundle.main.bundlePath
        guard !UserDefaults.standard.bool(forKey: decidedKey),
              path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/") else { return }
        if SMAppService.mainApp.status != .enabled {
            do { try SMAppService.mainApp.register() } catch { return }   // next start tries again
        }
        UserDefaults.standard.set(true, forKey: decidedKey)
    }

    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--login-item"), i + 1 < args.count else { return }
        do {
            if args[i + 1] == "on" { try SMAppService.mainApp.register() }
            if args[i + 1] == "off", SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
        } catch {
            print("error")
            exit(1)
        }
        if args[i + 1] != "status" {
            UserDefaults.standard.set(true, forKey: decidedKey)
            UserDefaults.standard.synchronize()
        }
        print(SMAppService.mainApp.status == .enabled ? "on" : "off")
        exit(0)
    }
}

MainActor.assumeIsolated {
    Snapshot.runIfRequested()
    LoginItem.runIfRequested()
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}

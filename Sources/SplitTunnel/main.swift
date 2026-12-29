import AppKit
import Combine
import SwiftUI

// Plain AppKit lifecycle: a status item with an NSPopover and a regular settings window.
// (SwiftUI's MenuBarExtra window leaves a white frame behind when its content changes height.)

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var model: AppModel!
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var settingsWindow: NSWindow?
    private var observation: AnyCancellable?
    private var lastSymbol = ""

    func applicationDidFinishLaunching(_ note: Notification) {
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
        let symbol = model.menuBarSymbol
        guard symbol != lastSymbol, let button = statusItem.button else { return }
        lastSymbol = symbol
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "SplitTunnel")
        image?.isTemplate = true
        button.image = image
        button.toolTip = "SplitTunnel: " + model.stateText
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

    func showSettings() {
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: SettingsView(model: model))
            let window = NSWindow(contentViewController: hosting)
            window.title = "SplitTunnel Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("SplitTunnelSettings")
            if !window.setFrameUsingName("SplitTunnelSettings") { window.center() }
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

MainActor.assumeIsolated {
    Snapshot.runIfRequested()
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}

import AppKit
import SwiftUI
import PresenceCore

@main
enum Main {
    @MainActor static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = AppModel()
    private var window: NSWindow?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var keyMonitor: Any?
    private let connectionItem = NSMenuItem(title: "Offline", action: nil, keyEquivalent: "")
    private let deviceItem = NSMenuItem(title: "No device selected", action: nil, keyEquivalent: "")
    private let toggleItem = NSMenuItem(title: "Connect", action: #selector(toggleConnection), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.applicationIconImage = NSImage(systemSymbolName: "house.fill", accessibilityDescription: "ESPresense Dashboard")
        configureMenus()
        model.onUpdate = { [weak self] in self?.updateStatus() }
        updateStatus()
        showDashboard()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, NSApp.keyWindow === self.window,
                  !(self.window?.firstResponder is NSTextView),
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  event.charactersIgnoringModifiers?.lowercased() == "f" else { return event }
            self.model.floorOnly.toggle()
            return nil
        }
        if model.settings.validationError == nil {
            if model.settings.autoConnect { model.connect() }
        } else { showSettings() }
        if ProcessInfo.processInfo.arguments.contains("--ui-smoke-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.settingsWindow?.close()
                self?.window?.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self else { return }
                    let pass = self.window?.isVisible == false && self.statusItem?.button != nil
                    print(pass ? "UI: closing windows preserves the menu bar app PASS" : "UI lifecycle FAIL")
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private func configureMenus() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About ESPresense Dashboard", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings…", action: #selector(showSettings), key: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit ESPresense Dashboard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        let viewMenu = NSMenu(title: "View")
        let focus = item("Focus on Rooms", action: #selector(toggleFocus), key: "f")
        focus.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(focus)
        viewItem.submenu = viewMenu
        main.addItem(viewItem)
        let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(item("Show Dashboard", action: #selector(showDashboard), key: "0"))
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.mainMenu = main

        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "house", accessibilityDescription: "Current room")
        status.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.addItem(connectionItem)
        menu.addItem(deviceItem)
        menu.addItem(.separator())
        menu.addItem(item("Open Dashboard", action: #selector(showDashboard)))
        menu.addItem(item("Settings…", action: #selector(showSettings)))
        toggleItem.target = self
        menu.addItem(toggleItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit ESPresense Dashboard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
        statusItem = status
    }

    private func item(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }
    private func updateStatus() {
        statusItem?.button?.title = " " + model.menuTitle
        statusItem?.button?.toolTip = "ESPresense · " + model.status
        connectionItem.title = model.status
        deviceItem.title = "Following: " + (model.selected?.label ?? (model.settings.trackedDevice.isEmpty ? "no device" : DisplaySafety.identifier(model.settings.trackedDevice)))
        toggleItem.title = model.connected ? "Disconnect" : "Connect"
        window?.title = model.floorOnly ? "ESPresense · Floor Plan" : "ESPresense Dashboard"
    }

    @objc func showDashboard() {
        if window == nil {
            let view = DashboardView(model: model, settingsAction: { [weak self] in self?.showSettings() })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 800),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "ESPresense Dashboard"
            window.contentViewController = NSHostingController(rootView: view)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.backgroundColor = NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(srgbRed: 0.075, green: 0.105, blue: 0.12, alpha: 1)
                    : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.94, alpha: 1)
            }
            window.minSize = NSSize(width: 980, height: 700)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setFrameAutosaveName("Dashboard")
            window.center()
            self.window = window
            updateStatus()
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 590, height: 520),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "ESPresense Settings"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        settingsWindow?.contentView = NSHostingView(rootView: SettingsView(model: model, dismiss: { [weak self] in self?.settingsWindow?.close() }))
        NSApp.setActivationPolicy(.regular)
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc private func toggleConnection() {
        if model.connected { model.disconnect() }
        else if model.settings.validationError != nil { showSettings() }
        else { model.connect() }
    }
    @objc private func toggleFocus() { model.floorOnly.toggle() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard(); return true
    }
    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.window?.isVisible != true && self.settingsWindow?.isVisible != true { NSApp.setActivationPolicy(.accessory) }
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        model.shutdown()
    }
}

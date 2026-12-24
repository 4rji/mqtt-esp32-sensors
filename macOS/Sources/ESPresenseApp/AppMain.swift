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
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate {
    private let model = AppModel()
    private var window: NSWindow?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var splitController: NSSplitViewController?
    private var keyMonitor: Any?
    private var previousFocus = false
    private var sidebarWasCollapsed = false
    private let sidebarID = NSToolbarItem.Identifier("Sidebar")
    private let separatorID = NSToolbarItem.Identifier("SidebarSeparator")
    private let focusID = NSToolbarItem.Identifier("FocusRooms")
    private let settingsID = NSToolbarItem.Identifier("ConnectionSettings")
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
        let sidebar = item("Toggle Sidebar", action: #selector(toggleSidebar), key: "s")
        sidebar.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(sidebar)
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
        window?.subtitle = model.floorOnly ? "Floor plan" : (model.section ?? .home).title
        if previousFocus != model.floorOnly, let sidebar = splitController?.splitViewItems.first {
            if model.floorOnly { sidebarWasCollapsed = sidebar.isCollapsed; sidebar.isCollapsed = true }
            else { sidebar.isCollapsed = sidebarWasCollapsed }
            previousFocus = model.floorOnly
        }
        if let focus = window?.toolbar?.items.first(where: { $0.itemIdentifier == focusID }) {
            focus.label = model.floorOnly ? "Show Dashboard" : "Focus on Rooms"
            focus.toolTip = model.floorOnly ? "Show dashboard (F)" : "Focus on rooms (F)"
            focus.image = NSImage(systemSymbolName: model.floorOnly ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right", accessibilityDescription: focus.label)
        }
    }

    @objc func showDashboard() {
        if window == nil {
            let view = DashboardView(model: model, settingsAction: { [weak self] in self?.showSettings() })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 780),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "ESPresense Dashboard"
            let split = NSSplitViewController()
            let sidebar = NSSplitViewItem(sidebarWithViewController: NSHostingController(rootView: SidebarView(model: model, settingsAction: { [weak self] in self?.showSettings() })))
            sidebar.minimumThickness = 180
            sidebar.maximumThickness = 260
            sidebar.canCollapse = true
            let detail = NSSplitViewItem(viewController: NSHostingController(rootView: view))
            detail.minimumThickness = 640
            split.addSplitViewItem(sidebar)
            split.addSplitViewItem(detail)
            splitController = split
            window.contentViewController = split
            let toolbar = NSToolbar(identifier: "DashboardToolbar")
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            toolbar.allowsUserCustomization = true
            toolbar.autosavesConfiguration = true
            window.toolbar = toolbar
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .automatic
            window.minSize = NSSize(width: 880, height: 620)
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
    @objc private func toggleSidebar() { splitController?.toggleSidebar(nil) }
    @objc private func toggleFocus() { model.floorOnly.toggle() }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [sidebarID, separatorID, .flexibleSpace, focusID, settingsID]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [sidebarID, separatorID, .flexibleSpace, .space, focusID, settingsID]
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if identifier == separatorID, let split = splitController {
            return NSTrackingSeparatorToolbarItem(identifier: identifier, splitView: split.splitView, dividerIndex: 0)
        }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.target = self
        switch identifier {
        case sidebarID:
            item.label = "Sidebar"
            item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Toggle Sidebar")
            item.action = #selector(toggleSidebar)
        case focusID:
            item.label = "Focus on Rooms"
            item.image = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: "Focus on Rooms")
            item.action = #selector(toggleFocus)
        case settingsID:
            item.label = "Settings"
            item.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Connection Settings")
            item.action = #selector(showSettings)
        default: return nil
        }
        item.toolTip = item.label
        return item
    }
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

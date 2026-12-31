import AppKit
import SwiftUI
import RelayBoxKit

@main
struct RelayBoxMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var hotKey: GlobalHotKey?
    let client = RelayBoxClient(deviceName: Host.current().localizedName ?? "Mac")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "tray.and.arrow.up.fill", accessibilityDescription: "RelayBox")
            button.action = #selector(togglePopover)
            button.target = self
        }

        let contentView = MacPopoverView(client: client, onClose: { [weak self] in
            self?.popover.performClose(nil)
        })
        popover = NSPopover()
        popover.contentSize = NSSize(width: 420, height: 580)
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: contentView)

        hotKey = GlobalHotKey { [weak self] in
            self?.togglePopover()
        }

        client.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        client.stop()
    }

    @objc func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            client.refreshConnection()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

import AppKit
import Observation
import SwiftUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: AppController!
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var fallbackPanel: NSPanel?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        controller = AppController()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover(_:))
        }

        let hostingController = NSHostingController(rootView: MenuBarPopoverView(controller: controller))
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = hostingController

        updateStatusItem()
        observeStatusItemChanges()

        // Open the popover shortly after launch so double-clicking the app gives immediate feedback
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.showUI()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showUI()
        return true
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        if let panel = fallbackPanel, panel.isVisible {
            panel.orderOut(sender)
            return
        }
        showUI()
    }

    private func showUI() {
        NSApp.activate(ignoringOtherApps: true)

        if let button = statusItem.button,
           let buttonWindow = button.window,
           buttonWindow.occlusionState.contains(.visible),
           button.bounds.width > 0
        {
            fallbackPanel?.orderOut(nil)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        } else {
            showFallbackPanel()
        }
    }

    private func showFallbackPanel() {
        if fallbackPanel == nil {
            let hosting = NSHostingController(rootView: MenuBarPopoverView(controller: controller))
            let panel = NSPanel(contentViewController: hosting)
            panel.title = "80Percent"
            panel.styleMask = [.titled, .closable, .nonactivatingPanel, .hudWindow]
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            fallbackPanel = panel
        }

        guard let panel = fallbackPanel else { return }
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            let size = panel.frame.size
            let origin = NSPoint(
                x: visible.maxX - size.width - 16,
                y: visible.maxY - size.height - 12
            )
            panel.setFrameOrigin(origin)
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        if let image = NSImage(
            systemSymbolName: controller.menuBarSymbolName,
            accessibilityDescription: "80Percent Battery"
        )?.withSymbolConfiguration(symbolConfig) {
            image.isTemplate = true
            button.image = image
        }
        button.title = " \(controller.menuBarTitle)"
    }

    private func observeStatusItemChanges() {
        withObservationTracking {
            _ = controller.menuBarSymbolName
            _ = controller.menuBarTitle
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateStatusItem()
                self.observeStatusItemChanges()
            }
        }
    }
}

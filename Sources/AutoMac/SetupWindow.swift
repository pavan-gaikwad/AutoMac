import AppKit
import AutoMacCore
import SwiftUI

@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    private let controller: AppController
    private var window: NSWindow?
    private var setup: Onboarding?

    init(controller: AppController) { self.controller = controller }

    func show() {
        if window == nil {
            let review = !controller.settingUp
            if review { controller.beginReview() }
            let model = Onboarding(settings: controller.settings, review: review)
            setup = model
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 870, height: 630),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = review ? "Review AutoMac setup" : "Set up AutoMac"
            window.isReleasedWhenClosed = false
            window.delegate = self
            let view = SetupView(model: model, permissions: controller.permissions,
                                 shortcut: controller.settings.hotkeyPreset.displayName,
                                 activate: { [weak self] in self?.controller.endSetup() },
                                 dismiss: { [weak self] in self?.window?.performClose(nil) })
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            window.contentView = host
            window.contentMinSize = NSSize(width: 650, height: 425)
            if let screen = NSScreen.main {
                window.setContentSize(NSSize(width: min(870, screen.visibleFrame.width - 20),
                                             height: min(630, screen.visibleFrame.height - 50)))
            }
            window.center()
            self.window = window
            model.resume()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let model = setup else { return }
        model.close()
        window = nil
        setup = nil
        if model.step != .exercise {
            if model.review { controller.endSetup(cancelled: true) }
            else { NSApp.terminate(nil) }
        }
    }
}

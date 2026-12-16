import AppKit
import AutoMacCore
import SwiftUI

@main
struct AutoMacApp: App {
    @StateObject private var controller: AppController
    private let setup: SetupWindow
    private let settingsWindow: SettingsWindowController

    init() {
        let appController = AppController()
        let settingsController = SettingsWindowController {
            SettingsView(controller: appController)
        }
        let hudController = FloatingHUDController {
            FloatingHUDView(
                controller: appController,
                onOpenSettings: { settingsController.show() }
            )
        }
        appController.attachHUDController(hudController)

        _controller = StateObject(wrappedValue: appController)
        self.settingsWindow = settingsController
        let setup = SetupWindow(controller: appController)
        self.setup = setup
        if appController.settingUp {
            DispatchQueue.main.async { setup.show() }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            if controller.settingUp {
                VStack(alignment: .leading, spacing: 14) {
                    Button("Resume AutoMac setup") { setup.show() }
                    Button("Privacy & Security…") { controller.permissions.openSystemSettings(pane: .accessibility) }
                    Button("Quit AutoMac") { NSApp.terminate(nil) }
                }.padding()
            } else {
                MenuBarView(
                    controller: controller,
                    onReviewSetup: { settingsWindow.hide(); setup.show() },
                    onOpenSettings: { settingsWindow.show() }
                )
            }
        } label: {
            Image(systemName: controller.menuBarSymbolName)
        }
        .menuBarExtraStyle(.window)
    }
}

import AppKit
import AutoMacCore
import SwiftUI

@main
struct AutoMacApp: App {
    @StateObject private var controller: AppController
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
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(
                controller: controller,
                onOpenSettings: { settingsWindow.show() }
            )
        } label: {
            Image(systemName: controller.menuBarSymbolName)
        }
        .menuBarExtraStyle(.window)
    }
}

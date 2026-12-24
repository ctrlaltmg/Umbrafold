import SwiftUI
import UmbrafoldCore

@main
struct UmbrafoldApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: delegate.model)
        } label: {
            Image(systemName: delegate.model.status.symbol)
                .accessibilityLabel("Umbrafold: \(delegate.model.status.title)")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
            if Screenshots.takeIfAsked() { return }
        #endif
        guard isOnlyInstance else { return NSApp.terminate(nil) }
        if Bundle.main.bundlePath.hasPrefix("/Volumes/") {
            Dialogs.show("Move Umbrafold to Applications", "Drag it to the Applications folder, then open it there.")
            return NSApp.terminate(nil)
        }

        model.start()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.didMountNotification] {
            center.addObserver(self, selector: #selector(catchUp), name: name, object: nil)
        }
        // Without a folder there's nothing to see in the menu bar yet.
        if model.engines.isEmpty { SettingsWindow.show(model) }
    }

    /// Opening the app again shows its window, which also helps when the menu bar is too full for the icon.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        SettingsWindow.show(model)
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { model.stop() }

    /// Two running copies would sync the same folders.
    private var isOnlyInstance: Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return true }
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).count == 1
    }

    @objc private func catchUp() { model.syncEverything(after: 3) }
}

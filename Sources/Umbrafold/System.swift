import AppKit
import ServiceManagement
import UmbrafoldCore
import UserNotifications

/// Questions and messages in the system's own windows.
@MainActor
enum Dialogs {
    static func show(_ title: String, _ text: String) {
        _ = run(title, text, buttons: ["OK"])
    }

    static func confirm(_ title: String, _ text: String, button: String, isDestructive: Bool = false) -> Bool {
        run(title, text, buttons: [button, "Cancel"], isDestructive: isDestructive) == .alertFirstButtonReturn
    }

    static func chooseFolder(_ message: String, button: String) -> String? {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = message
        panel.prompt = button
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    static func showInFinder(_ folder: String) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
    }

    private static func run(
        _ title: String,
        _ text: String,
        buttons: [String],
        isDestructive: Bool = false
    ) -> NSApplication.ModalResponse {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        for title in buttons { alert.addButton(withTitle: title) }
        if isDestructive {
            // Return must not delete by accident.
            alert.buttons[0].hasDestructiveAction = true
            alert.buttons[0].keyEquivalent = ""
            alert.buttons[1].keyEquivalent = "\r"
        }
        return alert.runModal()
    }
}

/// Opens the app at login, and again if it ever crashes. Its definition is inside the app, so it goes when the
/// app goes.
@MainActor
enum LoginItem {
    private static let service = SMAppService.agent(plistName: "\(AppFiles.identifier).plist")

    static var isOn: Bool { service.status == .enabled }

    static func set(_ isOn: Bool) {
        do {
            if isOn { try service.register() } else { try service.unregister() }
        } catch {
            Log.write("Open at login couldn't be changed: \(error.localizedDescription)")
        }
        if isOn, service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }
}

enum Notifier {
    static func askForPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    static func post(title: String, text: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: title, content: content, trigger: nil))
    }
}

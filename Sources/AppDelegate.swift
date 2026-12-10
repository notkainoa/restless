import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panelController: PanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
#if DEBUG
        if let output = SettingsSnapshot.output {
            Task { await SettingsSnapshot.capture(to: output) { Self.openSettings() } }
            return
        }
#endif
        panelController = PanelController(controller: SleepController.shared)
#if DEBUG
        if let output = UserDefaults.standard.string(forKey: "panelSnapshot").map({ URL(filePath: $0) }) {
            // No helper adoption: it can re-register the helper, which belongs to the installed app.
            let screen: PanelScreen = UserDefaults.standard.string(forKey: "panelSnapshotScreen") == "settings" ? .settings : .dashboard
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.panelController?.snapshot(to: output, screen: screen) }
            return
        }
#endif
        guard !HelperClient.isStandalone else { return }
        Task { await SleepController.shared.prepareHelperForThisBuild() }
        Updater.shared.start()
    }

    // A lid change in flight could set `disablesleep` after cleanup resets it, so let it finish first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard SleepController.shared.isChangingLid else { return .terminateNow }
        Task {
            await SleepController.shared.finishLidChange()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        SleepController.shared.cleanup()
    }

    // Opening Restless again shows its settings: in the panel, or in a window while the menu bar item is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let panelController, panelController.canShowPanel {
            panelController.showSettings()
        } else {
            Self.openSettings()
        }
        return true
    }

    // SwiftUI rejects showSettingsWindow: sent from code ("use SettingsLink") but honours its own app-menu item.
    static func openSettings() {
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," })
        else { return }
#if DEBUG
        // A snapshot is taken off-screen and must not take the keyboard from whoever is using the Mac.
        if SettingsSnapshot.output == nil { NSApp.activate() }
#else
        NSApp.activate()
#endif
        menu.performActionForItem(at: index)
    }
}

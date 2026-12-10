import Foundation

enum Privileged {
    @discardableResult
    static func setDisableSleep(_ enabled: Bool, allowPrompt: Bool = true) async -> Bool {
        if HelperClient.shared.isEnabled, await HelperClient.shared.setDisableSleep(enabled) {
            return true
        }
        guard allowPrompt else { return false }
        return await runAdmin(command(enabled))
    }

    /// For quitting, which has to finish before the process exits.
    @MainActor
    @discardableResult
    static func setDisableSleepBlocking(_ enabled: Bool) -> Bool {
        if HelperClient.shared.isEnabled, HelperClient.shared.setDisableSleepBlocking(enabled) {
            return true
        }
        return runAdmin(command(enabled))
    }

    /// The power adapter's Energy Mode: High Power when on, Automatic when off.
    @discardableResult
    static func setHighPowerMode(_ enabled: Bool, allowPrompt: Bool = true) async -> Bool {
        if HelperClient.shared.isEnabled, await HelperClient.shared.setHighPowerMode(enabled) {
            return true
        }
        guard allowPrompt else { return false }
        return await runAdmin("/usr/bin/pmset " + PowerMode.adapterArguments(highPower: enabled).joined(separator: " "))
    }

    private static func command(_ enabled: Bool) -> String {
        "/usr/bin/pmset -a disablesleep \(enabled ? "1" : "0")"
    }

    @MainActor
    private static func runAdmin(_ command: String) -> Bool {
        let source = "do shell script \"\(command)\" with administrator privileges"
        guard let script = NSAppleScript(source: source) else { return false }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        return error == nil
    }
}

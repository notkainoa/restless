import AppKit
import Foundation
import Combine
import CoreGraphics
import IOKit.pwr_mgt
import WidgetKit

@MainActor
final class SleepController: ObservableObject {
    static let shared = SleepController()

    @Published private(set) var keepAwake = false {
        didSet { mirrorControlState() }
    }

    @Published private(set) var lidClosed = false {
        didSet { mirrorControlState() }
    }

    @Published private(set) var lidSleepDisplay: Bool
    @Published private(set) var lidLockScreen: Bool
    @Published private(set) var lidMuteAudio: Bool

    @Published private(set) var autoOff: Bool {
        didSet { mirrorControlState() }
    }

    @Published private(set) var helperEnabled: Bool = HelperClient.shared.isEnabled
    @Published private(set) var helperNeedsApproval = HelperClient.shared.status == .requiresApproval

    @Published private(set) var launchAtLogin: Bool = LoginItem.isEnabled

    /// The Mac has High Power Mode, and its power adapter setting could be read.
    @Published private(set) var highPowerSupported = false
    /// The power adapter's Energy Mode is High Power, as macOS reports it.
    @Published private(set) var highPowerMode = false

    @Published private(set) var batteryPercent: Int?
    @Published private(set) var onBattery = false

    private let systemAssertion = PowerAssertion(type: kIOPMAssertionTypePreventUserIdleSystemSleep)
    private let displayAssertion = PowerAssertion(type: kIOPMAssertionTypePreventUserIdleDisplaySleep)
    private let backlight = Backlight()
    private let audioMuter = AudioMuter()
    private let lidMonitor = LidMonitor()
    private var batteryTimer: Timer?
    private var lidIsShut = false
    private var displayObserver: NSObjectProtocol?
    private var lidChange: Task<Bool, Never>?
    private var isChangingHighPower = false
    /// Bumped by each change and each reading, so only the latest one shows; an older reading that
    /// finishes late can't overwrite it.
    private var highPowerGeneration = 0

    private static let autoOffKey = "autoOffEnabled"
    private static let helperPromptedKey = "helperPrompted"
    private static let lastKeepAwakeKey = "lastActiveKeepAwake"
    private static let lastLidClosedKey = "lastActiveLidClosed"
    private static let legacyLidCloseActionKey = "lidCloseAction"
    private static let lidSleepDisplayKey = "lidSleepDisplay"
    private static let lidLockScreenKey = "lidLockScreen"
    private static let lidMuteAudioKey = "lidMuteAudio"
    private let autoOffThreshold = 20

    private var helperPrompted: Bool {
        get { UserDefaults.standard.bool(forKey: Self.helperPromptedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.helperPromptedKey) }
    }

    private init() {
        Self.importAmpedSettings()
        Self.migrateLegacyLidCloseAction()
        UserDefaults.standard.register(defaults: [
            Self.lastKeepAwakeKey: true,
            Self.lidSleepDisplayKey: true,
            Self.lidLockScreenKey: true,
            Self.lidMuteAudioKey: true,
        ])
        autoOff = UserDefaults.standard.bool(forKey: Self.autoOffKey)
        lidSleepDisplay = UserDefaults.standard.bool(forKey: Self.lidSleepDisplayKey)
        lidLockScreen = UserDefaults.standard.bool(forKey: Self.lidLockScreenKey)
        lidMuteAudio = UserDefaults.standard.bool(forKey: Self.lidMuteAudioKey)
        lidIsShut = LidMonitor.isClosed()
        refreshBattery()
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        lidMonitor.start { [weak self] closed in
            MainActor.assumeIsolated {
                guard let self, self.lidIsShut != closed else { return }
                self.lidIsShut = closed
                self.syncAssertion()
                self.applyLidPresentation()
            }
        }
        // Plugging a monitor in or out with the lid shut changes whether the lid settings apply.
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.lidClosed, self.lidIsShut else { return }
                self.syncAssertion()
                self.applyLidPresentation()
            }
        }
        mirrorControlState()
        Task { await refreshHighPowerMode() }
    }

    func setKeepAwake(_ on: Bool) {
        keepAwake = on
        syncAssertion()
        if on { rememberActiveCombination() }
    }

    func setActive(_ on: Bool) {
        guard on else {
            keepAwake = false
            if lidClosed { Task { await self.setLidClosed(false) } } else { syncAssertion() }
            return
        }
        let restoreKeepAwake = UserDefaults.standard.bool(forKey: Self.lastKeepAwakeKey)
        let restoreLidClosed = UserDefaults.standard.bool(forKey: Self.lastLidClosedKey)
        keepAwake = restoreKeepAwake
        syncAssertion()
        if restoreLidClosed { Task { await self.setLidClosed(true) } }
    }

    /// Adopts this build's helper without asking. A later lid toggle explains any new approval.
    func prepareHelperForThisBuild() async {
        _ = await HelperClient.shared.adoptCurrentBuild()
        refreshHelper()
    }

    private func rememberActiveCombination() {
        UserDefaults.standard.set(keepAwake, forKey: Self.lastKeepAwakeKey)
        UserDefaults.standard.set(lidClosed, forKey: Self.lastLidClosedKey)
    }

#if DEBUG
    /// Shows a state in snapshots without holding any assertion or touching pmset.
    func debugShowState(keepAwake: Bool, lidClosed: Bool) {
        self.keepAwake = keepAwake
        self.lidClosed = lidClosed
    }

    func debugShowHighPowerMode(supported: Bool, on: Bool) {
        debugPinsHighPower = true
        highPowerSupported = supported
        highPowerMode = on
    }

    /// A snapshot shows the state it was asked for, not this Mac's.
    private var debugPinsHighPower = false
#endif

    private func mirrorControlState() {
#if DEBUG
        // The app-group container prompts in unsigned builds, which would block a layout snapshot.
        if UserDefaults.standard.string(forKey: "panelSnapshot") != nil || SettingsSnapshot.output != nil { return }
        // A standalone dev build would overwrite what the installed app tells Control Center.
        if HelperClient.isStandalone { return }
#endif
        let group = UserDefaults(suiteName: RestlessDefaults.suiteName)
        group?.set(keepAwake || lidClosed, forKey: RestlessDefaults.isActiveKey)
        group?.set(lidClosed, forKey: RestlessDefaults.lidClosedKey)
        group?.set(autoOff, forKey: RestlessDefaults.autoOffKey)
        ControlCenter.shared.reloadAllControls()
    }

    // 1.0.1 stored one lid choice; it maps onto the two switches.
    /// Restless started as a fork of Amped; carry over its settings the first time Restless runs.
    private static func importAmpedSettings() {
        let defaults = UserDefaults.standard
        let importedKey = "importedAmpedSettings"
        guard !defaults.bool(forKey: importedKey) else { return }
        defaults.set(true, forKey: importedKey)
        guard let amped = UserDefaults(suiteName: "dev.gustaf.Amped") else { return }
        let keys = [autoOffKey, lidSleepDisplayKey, lidLockScreenKey, legacyLidCloseActionKey,
                    lastKeepAwakeKey, lastLidClosedKey, SettingsView.showMenuBarItemKey]
        for key in keys where defaults.object(forKey: key) == nil {
            if let value = amped.object(forKey: key) { defaults.set(value, forKey: key) }
        }
        if let checks = amped.object(forKey: "ChecksForUpdatesAutomatically") as? Bool,
           defaults.object(forKey: "SUEnableAutomaticChecks") == nil {
            defaults.set(checks, forKey: "SUEnableAutomaticChecks")
        }
    }

    private static func migrateLegacyLidCloseAction() {
        let defaults = UserDefaults.standard
        guard let legacy = defaults.string(forKey: legacyLidCloseActionKey) else { return }
        let keepUnlocked = legacy == "keepUnlocked"
        defaults.set(!keepUnlocked, forKey: lidSleepDisplayKey)
        defaults.set(!keepUnlocked, forKey: lidLockScreenKey)
        defaults.removeObject(forKey: legacyLidCloseActionKey)
    }

    func setLidSleepDisplay(_ on: Bool) {
        guard on != lidSleepDisplay else { return }
        lidSleepDisplay = on
        UserDefaults.standard.set(on, forKey: Self.lidSleepDisplayKey)
        lidIsShut = LidMonitor.isClosed()
        syncAssertion()
        applyLidPresentation()
    }

    func setLidLockScreen(_ on: Bool) {
        guard on != lidLockScreen else { return }
        lidLockScreen = on
        UserDefaults.standard.set(on, forKey: Self.lidLockScreenKey)
        lidIsShut = LidMonitor.isClosed()
        applyLidPresentation()
    }

    func setLidMuteAudio(_ on: Bool) {
        guard on != lidMuteAudio else { return }
        lidMuteAudio = on
        UserDefaults.standard.set(on, forKey: Self.lidMuteAudioKey)
        lidIsShut = LidMonitor.isClosed()
        applyLidPresentation()
    }

    func setLidClosed(_ on: Bool) async {
        _ = await changeLidClosed(on, prompt: true)
    }

    /// Applies the change when the helper can do it without an alert or a password prompt.
    func setLidClosedQuietly(_ on: Bool) async -> Bool {
        await changeLidClosed(on, prompt: false)
    }

    /// Lid changes run one at a time, so a second click can't interleave with a helper call or a prompt.
    @discardableResult
    private func changeLidClosed(_ on: Bool, prompt: Bool) async -> Bool {
        let previous = lidChange
        let change = Task {
            _ = await previous?.value
            return await applyLidClosed(on, prompt: prompt)
        }
        lidChange = change
        let result = await change.value
        if lidChange == change { lidChange = nil }
        return result
    }

    var isChangingLid: Bool { lidChange != nil }

    /// Waits for a lid change still talking to the helper, so quitting can't race it.
    func finishLidChange() async {
        _ = await lidChange?.value
    }

    private func applyLidClosed(_ on: Bool, prompt: Bool) async -> Bool {
        guard on != lidClosed else { return true }
        let adoption = await HelperClient.shared.adoptCurrentBuild()
        refreshHelper()
        guard on else {
            // A failure leaves lid mode on rather than claiming the Mac can sleep while `disablesleep` is set.
            guard await Privileged.setDisableSleep(false, allowPrompt: prompt) else { return false }
            backlight.restore()
            audioMuter.restore()
            lidClosed = false
            syncAssertion()
            return true
        }

        if adoption != .ready {
            guard prompt, confirmPasswordPath(for: .lidClosed, adoption: adoption) else { return false }
        }

        guard await Privileged.setDisableSleep(true, allowPrompt: prompt) else { return false }
        startLidMode()
        return true
    }

    /// Without a working helper the change takes a password. The first time, offers the helper instead.
    /// False when the change shouldn't go ahead now.
    private func confirmPasswordPath(for feature: HelperFeature, adoption: HelperAdoption) -> Bool {
        // An enabled helper that won't start can't be fixed by setting it up again, so skip the offer.
        // A standalone dev build can't set the helper up at all.
        guard !helperPrompted, !helperEnabled, !HelperClient.isStandalone else { return true }
        switch Prompts.offerHelperSetup(for: feature, needsApproval: adoption == .needsApproval) {
        case .cancel:
            return false
        case .setUpHelper:
            setUpHelper(for: feature)
            // Not marked prompted, so the offer reappears until the daemon is approved.
            return false
        case .justThisTime:
            helperPrompted = true
            return true
        }
    }

    private func startLidMode() {
        lidClosed = true
        lidIsShut = LidMonitor.isClosed()
        syncAssertion()
        rememberActiveCombination()
        applyLidPresentation()
    }

    // Lid-closed needs the system assertion too: a shut lid under disablesleep still idle-sleeps without it.
    // With Sleep Display off, a shut lid also holds the display assertion so idle display-off cannot lock the session.
    private func syncAssertion() {
        if keepAwake || lidClosed {
            systemAssertion.enable()
        } else {
            systemAssertion.disable()
        }
        // Sleep Display only concerns the built-in screen; with a monitor connected, macOS handles the lid as usual.
        if keepAwake || (lidClosed && lidIsShut && !lidSleepDisplay && onlyBuiltinDisplay()) {
            displayAssertion.enable()
        } else {
            displayAssertion.disable()
        }
    }

    private func applyLidPresentation() {
        guard lidClosed, lidIsShut else {
            backlight.restore()
            audioMuter.restore()
            return
        }
        guard onlyBuiltinDisplay() else {
            backlight.restore()
            audioMuter.restore()
            return
        }
        if lidLockScreen { ScreenLock.lock() }
        if lidSleepDisplay {
            backlight.restore()
            sleepDisplay()
        } else {
            backlight.dimBuiltin()
        }
        if lidMuteAudio {
            audioMuter.mute()
        } else {
            audioMuter.restore()
        }
    }

    private func onlyBuiltinDisplay() -> Bool {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        guard count > 0 else { return true }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &displays, &count)
        return displays.prefix(Int(count)).allSatisfy { CGDisplayIsBuiltin($0) != 0 }
    }

    private func sleepDisplay() {
        _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["displaysleepnow"])
    }

    func setAutoOff(_ on: Bool) {
        autoOff = on
        UserDefaults.standard.set(on, forKey: Self.autoOffKey)
        if on { tick() }
    }

    func setUpHelper(for feature: HelperFeature = .lidClosed) {
        _ = HelperClient.shared.register()
        HelperClient.shared.noteCurrentBuildRegistered()
        refreshHelper()
        if !helperEnabled {
            HelperClient.shared.openSettings()
            Prompts.explainHelperApproval(for: feature)
        }
    }

    // High Power Mode is an ordinary system setting: it isn't tied to Keep Awake and stays as it is when Restless quits.

    /// Changes it through the helper. False when that didn't work and it needs a password prompt instead.
    func setHighPowerModeQuietly(_ on: Bool) async -> Bool {
        await applyHighPowerMode(on, prompt: false)
    }

    /// Changes it through the helper, else offers the helper or asks for a password, as the lid switch does.
    func setHighPowerMode(_ on: Bool) async {
        _ = await applyHighPowerMode(on, prompt: true)
    }

    private func applyHighPowerMode(_ on: Bool, prompt: Bool) async -> Bool {
        // A second click while a change or its password prompt is in flight does nothing.
        guard !isChangingHighPower else { return true }
        isChangingHighPower = true
        highPowerGeneration += 1
        let applied = await changeHighPowerMode(on, prompt: prompt)
        isChangingHighPower = false
        // Show what macOS reports, whether or not the change went through.
        let reading = await refreshHighPowerMode()
        return applied || reading?.isOn == on
    }

    private func changeHighPowerMode(_ on: Bool, prompt: Bool) async -> Bool {
        let adoption = await HelperClient.shared.adoptCurrentBuild()
        refreshHelper()
        if adoption == .ready {
            // The helper answers in a moment, so the switch moves at once. The reading afterwards corrects a failure.
            highPowerMode = on
        } else {
            // A password prompt can still be cancelled, so the switch waits for the result.
            guard prompt, confirmPasswordPath(for: .highPowerMode, adoption: adoption) else { return false }
        }
        return await Privileged.setHighPowerMode(on, allowPrompt: prompt)
    }

    /// Re-reads the setting, so a change made in System Settings shows up.
    @discardableResult
    func refreshHighPowerMode() async -> HighPowerMode.Reading? {
#if DEBUG
        if debugPinsHighPower { return nil }
#endif
        guard !isChangingHighPower else { return nil }
        highPowerGeneration += 1
        let generation = highPowerGeneration
        let reading = await HighPowerMode.read()
#if DEBUG
        if debugPinsHighPower { return nil }
#endif
        guard !isChangingHighPower, generation == highPowerGeneration else { return nil }
        highPowerSupported = reading.supported && reading.isOn != nil
        highPowerMode = reading.isOn ?? false
        return reading
    }

    func setLaunchAtLogin(_ on: Bool) {
        if LoginItem.setEnabled(on) {
            launchAtLogin = on
        } else {
            launchAtLogin = LoginItem.isEnabled
        }
    }

    private func tick() {
        refreshBattery()
        refreshHelper()
        guard autoOff, onBattery, let percent = batteryPercent, percent <= autoOffThreshold else { return }
        guard keepAwake || lidClosed else { return }

        backlight.restore()
        keepAwake = false
        // Without the helper, lid mode can't be turned off unattended (that needs a password), so it stays
        // on and shown as on rather than claiming the Mac can sleep while `disablesleep` is still set.
        syncAssertion()
        if lidClosed { Task { await self.changeLidClosed(false, prompt: false) } }
    }

    func refreshStatus() {
        refreshBattery()
        refreshHelper()
        Task { await refreshHighPowerMode() }
    }

    private func refreshBattery() {
        if let info = Battery.read() {
            batteryPercent = info.percent
            onBattery = info.isOnBattery
        } else {
            batteryPercent = nil
            onBattery = false
        }
    }

    private func refreshHelper() {
        let status = HelperClient.shared.status
        helperEnabled = status == .enabled
        helperNeedsApproval = status == .requiresApproval
        // "Just This Time" stops applying once the helper is on, so a later re-approval is offered again.
        if helperEnabled, helperPrompted { helperPrompted = false }
    }

    func cleanup() {
        lidMonitor.stop()
        backlight.restore()
        audioMuter.restore()
        systemAssertion.disable()
        displayAssertion.disable()
        if lidClosed { Privileged.setDisableSleepBlocking(false) }
        keepAwake = false
        lidClosed = false
    }

    var menuBarSymbolName: String {
        if lidClosed { return "eye.fill" }
        if keepAwake { return "eye" }
        return "eye.slash"
    }

    // Dimmed while the lid-closed mode will turn the screen off and nothing keeps it on with the lid open.
    var menuBarSymbolDimmed: Bool {
        lidClosed && !keepAwake && lidSleepDisplay
    }
}

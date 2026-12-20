import Foundation

/// Defaults and legacy migrations for lid-closed behavior switches.
enum LidSettings {
    static let keepDisplayAwakeKey = "lidKeepDisplayAwake"
    static let dimScreenKey = "lidDimScreen"
    static let keepScreenUnlockedKey = "lidKeepScreenUnlocked"
    static let muteAudioKey = "lidMuteAudio"

    static let legacyCloseActionKey = "lidCloseAction"
    static let legacySleepDisplayKey = "lidSleepDisplay"
    static let legacyLockScreenKey = "lidLockScreen"
    static let importedAmpedKey = "importedAmpedSettings"

    static let legacyAmpedKeys = [legacySleepDisplayKey, legacyLockScreenKey, legacyCloseActionKey]

    /// Non-false defaults to register with `UserDefaults`.
    /// `keepDisplayAwakeKey` and `keepScreenUnlockedKey` default to `false` (what `bool(forKey:)` returns when unset)
    /// and are intentionally omitted here so migration can distinguish persisted values from unset keys.
    static let defaults: [String: Any] = [
        dimScreenKey: true,
        muteAudioKey: true,
    ]

    /// Restless started as a fork of Amped; carry over its settings the first time Restless runs.
    static func importAmpedSettings(
        from amped: UserDefaults?,
        into defaults: UserDefaults = .standard,
        additionalKeys: [String] = []
    ) {
        guard !defaults.bool(forKey: importedAmpedKey) else { return }
        defaults.set(true, forKey: importedAmpedKey)
        guard let amped else { return }
        for key in legacyAmpedKeys + additionalKeys where defaults.object(forKey: key) == nil {
            if let value = amped.object(forKey: key) { defaults.set(value, forKey: key) }
        }
        if let checks = amped.object(forKey: "ChecksForUpdatesAutomatically") as? Bool,
           defaults.object(forKey: "SUEnableAutomaticChecks") == nil {
            defaults.set(checks, forKey: "SUEnableAutomaticChecks")
        }
    }

    /// Migrates pre-rename lid settings into the current keys. Must run before `register(defaults:)`,
    /// because `object(forKey:)` returns registered defaults too.
    static func migrateLegacy(in defaults: UserDefaults = .standard) {
        // Process the 1.0.1 single-action key before the two legacy booleans to preserve previous precedence.
        if let legacy = defaults.string(forKey: legacyCloseActionKey) {
            let keepUnlocked = legacy == "keepUnlocked"
            if defaults.object(forKey: keepDisplayAwakeKey) == nil {
                defaults.set(keepUnlocked, forKey: keepDisplayAwakeKey)
            }
            if defaults.object(forKey: keepScreenUnlockedKey) == nil {
                defaults.set(keepUnlocked, forKey: keepScreenUnlockedKey)
            }
            defaults.removeObject(forKey: legacyCloseActionKey)
        }
        if defaults.object(forKey: legacySleepDisplayKey) != nil {
            if defaults.object(forKey: keepDisplayAwakeKey) == nil {
                defaults.set(!defaults.bool(forKey: legacySleepDisplayKey), forKey: keepDisplayAwakeKey)
            }
            defaults.removeObject(forKey: legacySleepDisplayKey)
        }
        if defaults.object(forKey: legacyLockScreenKey) != nil {
            if defaults.object(forKey: keepScreenUnlockedKey) == nil {
                defaults.set(!defaults.bool(forKey: legacyLockScreenKey), forKey: keepScreenUnlockedKey)
            }
            defaults.removeObject(forKey: legacyLockScreenKey)
        }
    }
}

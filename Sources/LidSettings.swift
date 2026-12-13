import Foundation

/// Defaults and legacy migrations for lid-closed behavior switches.
enum LidSettings {
    static let keepDisplayAwakeKey = "lidKeepDisplayAwake"
    static let keepScreenUnlockedKey = "lidKeepScreenUnlocked"
    static let muteAudioKey = "lidMuteAudio"

    static let legacyCloseActionKey = "lidCloseAction"
    static let legacySleepDisplayKey = "lidSleepDisplay"
    static let legacyLockScreenKey = "lidLockScreen"

    /// Non-false defaults to register with `UserDefaults`.
    /// `keepDisplayAwakeKey` and `keepScreenUnlockedKey` default to `false` (what `bool(forKey:)` returns when unset)
    /// and are intentionally omitted here so migration can distinguish persisted values from unset keys.
    static let defaults: [String: Any] = [
        muteAudioKey: true,
    ]

    /// Migrates pre-rename lid settings into the current keys. Must run before `register(defaults:)`,
    /// because `object(forKey:)` returns registered defaults too.
    static func migrateLegacy(in defaults: UserDefaults = .standard) {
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
    }
}

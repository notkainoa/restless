import Foundation
import Testing

@Suite struct LidSettingsTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "me.kainoa.Restless.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (defaults, suite)
    }

    @Test func defaultsAreOffForDisplayAndUnlockAndOnForMute() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        LidSettings.migrateLegacy(in: defaults)
        defaults.register(defaults: LidSettings.defaults)

        #expect(!defaults.bool(forKey: LidSettings.keepDisplayAwakeKey))
        #expect(!defaults.bool(forKey: LidSettings.keepScreenUnlockedKey))
        #expect(defaults.bool(forKey: LidSettings.muteAudioKey))
    }

    @Test func migratesLegacySleepDisplayAndLockScreenInverted() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(false, forKey: LidSettings.legacySleepDisplayKey)
        defaults.set(false, forKey: LidSettings.legacyLockScreenKey)

        LidSettings.migrateLegacy(in: defaults)
        defaults.register(defaults: LidSettings.defaults)

        #expect(defaults.bool(forKey: LidSettings.keepDisplayAwakeKey))
        #expect(defaults.bool(forKey: LidSettings.keepScreenUnlockedKey))
        #expect(defaults.object(forKey: LidSettings.legacySleepDisplayKey) == nil)
        #expect(defaults.object(forKey: LidSettings.legacyLockScreenKey) == nil)
    }

    @Test func migratesLegacyTrueValuesToOff() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: LidSettings.legacySleepDisplayKey)
        defaults.set(false, forKey: LidSettings.legacyLockScreenKey)

        LidSettings.migrateLegacy(in: defaults)
        defaults.register(defaults: LidSettings.defaults)

        #expect(!defaults.bool(forKey: LidSettings.keepDisplayAwakeKey))
        #expect(defaults.bool(forKey: LidSettings.keepScreenUnlockedKey))
    }

    @Test func migratesLegacyCloseActionKeepUnlocked() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("keepUnlocked", forKey: LidSettings.legacyCloseActionKey)

        LidSettings.migrateLegacy(in: defaults)
        defaults.register(defaults: LidSettings.defaults)

        #expect(defaults.bool(forKey: LidSettings.keepDisplayAwakeKey))
        #expect(defaults.bool(forKey: LidSettings.keepScreenUnlockedKey))
        #expect(defaults.object(forKey: LidSettings.legacyCloseActionKey) == nil)
    }

    @Test func migratesLegacyCloseActionOtherToOff() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("lockAndSleep", forKey: LidSettings.legacyCloseActionKey)

        LidSettings.migrateLegacy(in: defaults)
        defaults.register(defaults: LidSettings.defaults)

        #expect(!defaults.bool(forKey: LidSettings.keepDisplayAwakeKey))
        #expect(!defaults.bool(forKey: LidSettings.keepScreenUnlockedKey))
        #expect(defaults.object(forKey: LidSettings.legacyCloseActionKey) == nil)
    }

    @Test func doesNotOverwriteExistingNewKeys() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: LidSettings.keepDisplayAwakeKey)
        defaults.set(false, forKey: LidSettings.keepScreenUnlockedKey)
        defaults.set(true, forKey: LidSettings.legacySleepDisplayKey)
        defaults.set(false, forKey: LidSettings.legacyLockScreenKey)

        LidSettings.migrateLegacy(in: defaults)
        defaults.register(defaults: LidSettings.defaults)

        #expect(defaults.bool(forKey: LidSettings.keepDisplayAwakeKey))
        #expect(!defaults.bool(forKey: LidSettings.keepScreenUnlockedKey))
        #expect(defaults.object(forKey: LidSettings.legacySleepDisplayKey) == nil)
        #expect(defaults.object(forKey: LidSettings.legacyLockScreenKey) == nil)
    }
}

import SwiftUI

struct SleepSettings: View {
    @ObservedObject var controller: SleepController

    var body: some View {
        Form {
            Section {
                Toggle("Keep awake", isOn: Binding(
                    get: { controller.keepAwake },
                    set: { controller.setKeepAwake($0) }
                ))
            } header: {
                Text("Lid open")
            } footer: {
                Text("Stops your Mac and its screen from sleeping when idle while the lid is open. Always off when Restless starts, and released when it quits.")
            }

            Section {
                Toggle("Keep awake", isOn: Binding(
                    get: { controller.lidClosed },
                    set: { on in Task { await controller.setLidClosed(on) } }
                ))
                Toggle("Keep display awake", isOn: Binding(
                    get: { controller.lidKeepDisplayAwake },
                    set: { controller.setLidKeepDisplayAwake($0) }
                ))
                Toggle("Dim screen", isOn: Binding(
                    get: { controller.lidDimScreen },
                    set: { controller.setLidDimScreen($0) }
                ))
                Toggle("Keep screen unlocked", isOn: Binding(
                    get: { controller.lidKeepScreenUnlocked },
                    set: { controller.setLidKeepScreenUnlocked($0) }
                ))
                Toggle("Mute audio", isOn: Binding(
                    get: { controller.lidMuteAudio },
                    set: { controller.setLidMuteAudio($0) }
                ))
            } header: {
                Text("Lid closed")
            } footer: {
                Text("Keep awake keeps your Mac running when you close the lid. It changes a system power setting, needs Restless’s helper or an administrator password, and Restless turns it back off when it quits. Keep display awake keeps the screen drawing when the lid closes so a computer-use agent can see it; when it’s off, Restless turns the display off instead. Dim screen sets the built-in display to zero brightness when the lid closes while Keep display awake is on, and restores it when you open the lid. Keep screen unlocked leaves the Mac unlocked when the lid closes; with it on, anyone who opens the lid can use the Mac, although macOS can still lock it when the display turns off if your Lock Screen settings ask for a password. Mute audio mutes audio output when the lid closes and restores it when you open the lid, leaving already-muted audio muted. Keep display awake, Dim screen, Keep screen unlocked, and Mute audio apply only while Keep awake is on and no external display is connected.")
            }

            if controller.highPowerSupported {
                Section {
                    Toggle("High Power Mode", isOn: Binding(
                        get: { controller.highPowerMode },
                        set: { on in Task { await controller.setHighPowerMode(on) } }
                    ))
                } header: {
                    Text("Plugged in")
                } footer: {
                    Text("Lets the fans run faster on the power adapter, so long renders and builds slow down less when the chip gets hot. It's the Energy Mode setting in System Settings → Battery, for the power adapter only: on is High Power, off is Automatic. It needs Restless’s helper or an administrator password. It's separate from Keep awake and stays as you left it when Restless quits.")
                }
            }

            Section {
                Toggle("Auto-off at 20% battery", isOn: Binding(
                    get: { controller.autoOff },
                    set: { controller.setAutoOff($0) }
                ))
            } footer: {
                Text("Turns off keep awake and lid-closed mode when your Mac is on battery power at 20% or less, so it can still sleep before the battery runs out.")
            }
        }
        .formStyle(.grouped)
        // Tall enough to show every section without scrolling; the High Power Mode section adds to it.
        .frame(height: controller.highPowerSupported ? 890 : 740)
        .task { await controller.refreshHighPowerMode() }
    }
}

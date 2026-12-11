import CoreAudio
import Foundation
import Testing

@MainActor
@Suite struct AudioMuterTests {
    private final class FakeAudioDevice {
        var channelCount: UInt32
        var muteStates: [AudioObjectPropertyElement: Bool]
        var volumeStates: [AudioVolumeControl: Float32]
        var rejectSetMute: Bool
        var failVolumeReads: Bool
        var failingVolumeWrites: Set<AudioVolumeControl>

        init(
            channelCount: UInt32 = 2,
            muteStates: [AudioObjectPropertyElement: Bool] = [:],
            volumeStates: [AudioVolumeControl: Float32] = [:],
            rejectSetMute: Bool = false,
            failVolumeReads: Bool = false,
            failingVolumeWrites: Set<AudioVolumeControl> = []
        ) {
            self.channelCount = channelCount
            self.muteStates = muteStates
            self.volumeStates = volumeStates
            self.rejectSetMute = rejectSetMute
            self.failVolumeReads = failVolumeReads
            self.failingVolumeWrites = failingVolumeWrites
        }
    }

    private final class FakeAudioBackend: AudioOutputBackend {
        var devices: [AudioDeviceID: FakeAudioDevice] = [:]
        var defaultOutputs: [AudioDeviceID] = []
        private(set) var isObserving = false
        private var observer: (@MainActor () -> Void)?

        func defaultOutputDeviceIDs() -> [AudioDeviceID] {
            var unique: [AudioDeviceID] = []
            for id in defaultOutputs where !unique.contains(id) {
                unique.append(id)
            }
            return unique
        }

        func outputChannelCount(for deviceID: AudioDeviceID) -> UInt32 {
            devices[deviceID]?.channelCount ?? 0
        }

        func muteElements(for deviceID: AudioDeviceID) -> [AudioObjectPropertyElement] {
            guard let device = devices[deviceID] else { return [] }
            return device.muteStates.keys.sorted()
        }

        func isMuted(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool? {
            devices[deviceID]?.muteStates[element]
        }

        @discardableResult
        func setMuted(_ muted: Bool, deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
            guard let device = devices[deviceID], device.muteStates[element] != nil, !device.rejectSetMute else {
                return false
            }
            device.muteStates[element] = muted
            return true
        }

        func volumeControls(for deviceID: AudioDeviceID) -> [AudioVolumeControl] {
            guard let device = devices[deviceID] else { return [] }
            return Array(device.volumeStates.keys)
        }

        func volume(for control: AudioVolumeControl, deviceID: AudioDeviceID) -> Float32? {
            guard let device = devices[deviceID], !device.failVolumeReads else { return nil }
            return device.volumeStates[control]
        }

        @discardableResult
        func setVolume(_ volume: Float32, for control: AudioVolumeControl, deviceID: AudioDeviceID) -> Bool {
            guard let device = devices[deviceID],
                  device.volumeStates[control] != nil,
                  !device.failingVolumeWrites.contains(control) else { return false }
            device.volumeStates[control] = volume
            return true
        }

        func startObservingDefaultOutputs(_ onChange: @escaping @MainActor () -> Void) {
            isObserving = true
            observer = onChange
        }

        func stopObservingDefaultOutputs() {
            isObserving = false
            observer = nil
        }

        @MainActor
        func triggerOutputChange() {
            observer?()
        }
    }

    @Test func mutesAndRestoresUnmutedDevice() {
        let backend = FakeAudioBackend()
        let speakers = FakeAudioDevice(muteStates: [kAudioObjectPropertyElementMain: false])
        backend.devices = [1: speakers]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == true)
        #expect(backend.isObserving)

        muter.restore()
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == false)
        #expect(!backend.isObserving)
    }

    @Test func leavesAlreadyMutedDeviceMutedOnRestore() {
        let backend = FakeAudioBackend()
        let speakers = FakeAudioDevice(muteStates: [kAudioObjectPropertyElementMain: true])
        backend.devices = [1: speakers]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == true)

        muter.restore()
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == true)
    }

    @Test func repeatedMuteCallsDoNotLoseSavedState() {
        let backend = FakeAudioBackend()
        let speakers = FakeAudioDevice(muteStates: [kAudioObjectPropertyElementMain: false])
        backend.devices = [1: speakers]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        muter.mute()
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == true)

        muter.restore()
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == false)
    }

    @Test func tracksDefaultOutputSwitchWhileShut() {
        let backend = FakeAudioBackend()
        let airpods = FakeAudioDevice(muteStates: [kAudioObjectPropertyElementMain: false])
        let speakers = FakeAudioDevice(muteStates: [kAudioObjectPropertyElementMain: false])
        backend.devices = [1: airpods, 2: speakers]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(airpods.muteStates[kAudioObjectPropertyElementMain] == true)
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == false)

        // AirPods disconnect and macOS falls back to built-in speakers while the lid is shut.
        backend.defaultOutputs = [2]
        backend.triggerOutputChange()
        #expect(airpods.muteStates[kAudioObjectPropertyElementMain] == false)
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == true)

        muter.restore()
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == false)
    }

    @Test func switchesFromAlreadyMutedDeviceToUnmutedDevice() {
        let backend = FakeAudioBackend()
        let airpods = FakeAudioDevice(muteStates: [kAudioObjectPropertyElementMain: true])
        let speakers = FakeAudioDevice(muteStates: [kAudioObjectPropertyElementMain: false])
        backend.devices = [1: airpods, 2: speakers]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(airpods.muteStates[kAudioObjectPropertyElementMain] == true)

        backend.defaultOutputs = [2]
        backend.triggerOutputChange()
        #expect(airpods.muteStates[kAudioObjectPropertyElementMain] == true)
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == true)

        muter.restore()
        #expect(airpods.muteStates[kAudioObjectPropertyElementMain] == true)
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == false)
    }

    @Test func mutesSeparateDefaultAndSystemOutputDevices() {
        let backend = FakeAudioBackend()
        let headphones = FakeAudioDevice(muteStates: [kAudioObjectPropertyElementMain: false])
        let speakers = FakeAudioDevice(muteStates: [kAudioObjectPropertyElementMain: false])
        backend.devices = [1: headphones, 2: speakers]
        backend.defaultOutputs = [1, 2]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(headphones.muteStates[kAudioObjectPropertyElementMain] == true)
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == true)

        muter.restore()
        #expect(headphones.muteStates[kAudioObjectPropertyElementMain] == false)
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == false)
    }

    @Test func fallsBackToPerChannelMuteAndPreservesMutedChannels() {
        let backend = FakeAudioBackend()
        let interface = FakeAudioDevice(muteStates: [1: false, 2: true])
        backend.devices = [1: interface]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(interface.muteStates[1] == true)
        #expect(interface.muteStates[2] == true)

        muter.restore()
        #expect(interface.muteStates[1] == false)
        #expect(interface.muteStates[2] == true)
    }

    @Test func fallsBackToVolumeWhenDeviceHasNoMuteProperty() {
        let backend = FakeAudioBackend()
        let dac = FakeAudioDevice(volumeStates: [.virtualMain: 0.65])
        backend.devices = [1: dac]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(dac.volumeStates[.virtualMain] == 0)

        muter.restore()
        #expect(dac.volumeStates[.virtualMain] == 0.65)
    }

    @Test func volumeFallbackRespectsManualChangeWhileMuted() {
        let backend = FakeAudioBackend()
        let dac = FakeAudioDevice(volumeStates: [.virtualMain: 0.65])
        backend.devices = [1: dac]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(dac.volumeStates[.virtualMain] == 0)

        // User explicitly sets volume while shut; restore should not overwrite it.
        dac.volumeStates[.virtualMain] = 0.4
        muter.restore()
        #expect(dac.volumeStates[.virtualMain] == 0.4)
    }

    @Test func fallsBackToVolumeWhenSettingMuteFails() {
        let backend = FakeAudioBackend()
        let dac = FakeAudioDevice(
            muteStates: [kAudioObjectPropertyElementMain: false],
            volumeStates: [.virtualMain: 0.7],
            rejectSetMute: true
        )
        backend.devices = [1: dac]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(dac.volumeStates[.virtualMain] == 0)

        muter.restore()
        #expect(dac.volumeStates[.virtualMain] == 0.7)
    }

    @Test func mutesDeviceThatAppearsWhileShut() {
        let backend = FakeAudioBackend()
        let speakers = FakeAudioDevice(muteStates: [kAudioObjectPropertyElementMain: false])
        backend.devices = [1: speakers]
        backend.defaultOutputs = []

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == false)

        backend.defaultOutputs = [1]
        backend.triggerOutputChange()
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == true)

        muter.restore()
        #expect(speakers.muteStates[kAudioObjectPropertyElementMain] == false)
    }

    @Test func volumeFallbackStillRestoresWhenVolumeReadFailsAtRestoreTime() {
        let backend = FakeAudioBackend()
        let dac = FakeAudioDevice(volumeStates: [.virtualMain: 0.65])
        backend.devices = [1: dac]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(dac.volumeStates[.virtualMain] == 0)

        // Simulate transient volume read failure when restoring.
        dac.failVolumeReads = true
        muter.restore()
        #expect(dac.volumeStates[.virtualMain] == 0.65)
    }

    @Test func partialMuteableChannelsFallBackToVolumeForUncoveredChannelsAndRestoreBoth() {
        let backend = FakeAudioBackend()
        let interface = FakeAudioDevice(
            channelCount: 2,
            muteStates: [1: false],
            volumeStates: [.scalar(1): 0.8, .scalar(2): 0.6]
        )
        backend.devices = [1: interface]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(interface.muteStates[1] == true)
        #expect(interface.volumeStates[.scalar(1)] == 0.8)
        #expect(interface.volumeStates[.scalar(2)] == 0)

        muter.restore()
        #expect(interface.muteStates[1] == false)
        #expect(interface.volumeStates[.scalar(1)] == 0.8)
        #expect(interface.volumeStates[.scalar(2)] == 0.6)
    }

    @Test func volumeFallbackTriesPerChannelScalarWhenVirtualMainWriteFails() {
        let backend = FakeAudioBackend()
        let dac = FakeAudioDevice(
            channelCount: 2,
            volumeStates: [.virtualMain: 0.7, .scalar(1): 0.7, .scalar(2): 0.5],
            failingVolumeWrites: [.virtualMain]
        )
        backend.devices = [1: dac]
        backend.defaultOutputs = [1]

        let muter = AudioMuter(backend: backend)
        muter.mute()
        #expect(dac.volumeStates[.virtualMain] == 0.7)
        #expect(dac.volumeStates[.scalar(1)] == 0)
        #expect(dac.volumeStates[.scalar(2)] == 0)

        muter.restore()
        #expect(dac.volumeStates[.scalar(1)] == 0.7)
        #expect(dac.volumeStates[.scalar(2)] == 0.5)
    }
}

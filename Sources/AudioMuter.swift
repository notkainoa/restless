import AudioToolbox
import CoreAudio
import Foundation

enum AudioVolumeControl: Hashable {
    case virtualMain
    case scalar(AudioObjectPropertyElement)
}

protocol AudioOutputBackend: AnyObject {
    func defaultOutputDeviceIDs() -> [AudioDeviceID]
    func muteElements(for deviceID: AudioDeviceID) -> [AudioObjectPropertyElement]
    func isMuted(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool?
    @discardableResult
    func setMuted(_ muted: Bool, deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool
    func volumeControls(for deviceID: AudioDeviceID) -> [AudioVolumeControl]
    func volume(for control: AudioVolumeControl, deviceID: AudioDeviceID) -> Float32?
    @discardableResult
    func setVolume(_ volume: Float32, for control: AudioVolumeControl, deviceID: AudioDeviceID) -> Bool
    func startObservingDefaultOutputs(_ onChange: @escaping @MainActor () -> Void)
    func stopObservingDefaultOutputs()
}

/// Mutes system audio output while the lid is shut and restores the prior state when opened.
/// Devices that were already muted stay muted, and default output switches while shut are tracked.
@MainActor
final class AudioMuter {
    private enum Restoration: Equatable {
        case mute(elements: [AudioObjectPropertyElement])
        case volume(saved: [SavedVolume])
    }

    private struct SavedVolume: Equatable {
        let control: AudioVolumeControl
        let volume: Float32
    }

    private let backend: AudioOutputBackend
    private var isActive = false
    private var observedDevices: Set<AudioDeviceID> = []
    private var mutedDevices: [AudioDeviceID: Restoration] = [:]

    init(backend: AudioOutputBackend = CoreAudioOutputBackend()) {
        self.backend = backend
    }

    func mute() {
        guard !isActive else { return }
        isActive = true
        backend.startObservingDefaultOutputs { [weak self] in
            self?.syncCurrentOutputs()
        }
        syncCurrentOutputs()
    }

    func restore() {
        guard isActive else { return }
        isActive = false
        backend.stopObservingDefaultOutputs()
        for (deviceID, restoration) in mutedDevices {
            restore(restoration, on: deviceID)
        }
        mutedDevices.removeAll()
        observedDevices.removeAll()
    }

    private func syncCurrentOutputs() {
        guard isActive else { return }
        let currentList = backend.defaultOutputDeviceIDs()
        let currentSet = Set(currentList)

        for deviceID in Array(observedDevices) where !currentSet.contains(deviceID) {
            if let restoration = mutedDevices.removeValue(forKey: deviceID) {
                restore(restoration, on: deviceID)
            }
            observedDevices.remove(deviceID)
        }

        for deviceID in currentList where !observedDevices.contains(deviceID) {
            observedDevices.insert(deviceID)
            if let restoration = muteDevice(deviceID) {
                mutedDevices[deviceID] = restoration
            }
        }
    }

    private func muteDevice(_ deviceID: AudioDeviceID) -> Restoration? {
        let muteElements = backend.muteElements(for: deviceID)
        if !muteElements.isEmpty {
            var alreadyMuted = false
            var mutedByUs: [AudioObjectPropertyElement] = []
            var failedToMute = false
            for element in muteElements {
                switch backend.isMuted(deviceID: deviceID, element: element) {
                case true:
                    alreadyMuted = true
                case false:
                    if backend.setMuted(true, deviceID: deviceID, element: element) {
                        mutedByUs.append(element)
                    } else {
                        failedToMute = true
                    }
                case nil:
                    failedToMute = true
                }
            }
            if !mutedByUs.isEmpty {
                return .mute(elements: mutedByUs)
            }
            if alreadyMuted && !failedToMute {
                return nil
            }
        }

        let volumeControls = backend.volumeControls(for: deviceID)
        var savedVolumes: [SavedVolume] = []
        for control in volumeControls {
            guard let current = backend.volume(for: control, deviceID: deviceID), current > 0.0001 else {
                continue
            }
            if backend.setVolume(0, for: control, deviceID: deviceID) {
                savedVolumes.append(SavedVolume(control: control, volume: current))
            }
        }
        return savedVolumes.isEmpty ? nil : .volume(saved: savedVolumes)
    }

    private func restore(_ restoration: Restoration, on deviceID: AudioDeviceID) {
        switch restoration {
        case .mute(let elements):
            for element in elements {
                backend.setMuted(false, deviceID: deviceID, element: element)
            }
        case .volume(let saved):
            for entry in saved {
                // Skip restoring if the user raised the volume while the lid was closed.
                guard let current = backend.volume(for: entry.control, deviceID: deviceID),
                      current <= 0.001 else { continue }
                backend.setVolume(entry.volume, for: entry.control, deviceID: deviceID)
            }
        }
    }
}

final class CoreAudioOutputBackend: AudioOutputBackend {
    private static let defaultOutputSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyDefaultSystemOutputDevice,
    ]

    private var listenerBlock: AudioObjectPropertyListenerBlock?

    deinit {
        stopObservingDefaultOutputs()
    }

    func defaultOutputDeviceIDs() -> [AudioDeviceID] {
        var devices: [AudioDeviceID] = []
        for selector in Self.defaultOutputSelectors {
            guard let id = defaultDeviceID(for: selector),
                  id != kAudioObjectUnknown,
                  !devices.contains(id) else { continue }
            devices.append(id)
        }
        return devices
    }

    func muteElements(for deviceID: AudioDeviceID) -> [AudioObjectPropertyElement] {
        if hasSettableProperty(
            deviceID: deviceID,
            selector: kAudioDevicePropertyMute,
            element: kAudioObjectPropertyElementMain
        ) {
            return [kAudioObjectPropertyElementMain]
        }
        let channels = outputChannelCount(for: deviceID)
        guard channels > 0 else { return [] }
        return (1...channels).compactMap { channel in
            let element = AudioObjectPropertyElement(channel)
            return hasSettableProperty(
                deviceID: deviceID,
                selector: kAudioDevicePropertyMute,
                element: element
            ) ? element : nil
        }
    }

    func isMuted(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool? {
        var address = outputAddress(selector: kAudioDevicePropertyMute, element: element)
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted) == noErr else {
            return nil
        }
        return muted != 0
    }

    @discardableResult
    func setMuted(_ muted: Bool, deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        var address = outputAddress(selector: kAudioDevicePropertyMute, element: element)
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value) == noErr
    }

    func volumeControls(for deviceID: AudioDeviceID) -> [AudioVolumeControl] {
        if hasSettableProperty(
            deviceID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            element: kAudioObjectPropertyElementMain
        ) {
            return [.virtualMain]
        }
        if hasSettableProperty(
            deviceID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            element: kAudioObjectPropertyElementMain
        ) {
            return [.scalar(kAudioObjectPropertyElementMain)]
        }
        let channels = outputChannelCount(for: deviceID)
        guard channels > 0 else { return [] }
        return (1...channels).compactMap { channel in
            let element = AudioObjectPropertyElement(channel)
            return hasSettableProperty(
                deviceID: deviceID,
                selector: kAudioDevicePropertyVolumeScalar,
                element: element
            ) ? .scalar(element) : nil
        }
    }

    func volume(for control: AudioVolumeControl, deviceID: AudioDeviceID) -> Float32? {
        var address = volumeAddress(for: control)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    @discardableResult
    func setVolume(_ volume: Float32, for control: AudioVolumeControl, deviceID: AudioDeviceID) -> Bool {
        var address = volumeAddress(for: control)
        var value = volume
        let size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value) == noErr
    }

    func startObservingDefaultOutputs(_ onChange: @escaping @MainActor () -> Void) {
        stopObservingDefaultOutputs()
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated {
                onChange()
            }
        }
        listenerBlock = block
        for selector in Self.defaultOutputSelectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                DispatchQueue.main,
                block
            )
        }
    }

    func stopObservingDefaultOutputs() {
        guard let block = listenerBlock else { return }
        listenerBlock = nil
        for selector in Self.defaultOutputSelectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                DispatchQueue.main,
                block
            )
        }
    }

    private func defaultDeviceID(for selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr else {
            return nil
        }
        return deviceID
    }

    private func outputAddress(
        selector: AudioObjectPropertySelector,
        element: AudioObjectPropertyElement
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
    }

    private func volumeAddress(for control: AudioVolumeControl) -> AudioObjectPropertyAddress {
        switch control {
        case .virtualMain:
            return outputAddress(
                selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                element: kAudioObjectPropertyElementMain
            )
        case .scalar(let element):
            return outputAddress(
                selector: kAudioDevicePropertyVolumeScalar,
                element: element
            )
        }
    }

    private func hasSettableProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        element: AudioObjectPropertyElement
    ) -> Bool {
        var address = outputAddress(selector: selector, element: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr else {
            return false
        }
        return settable.boolValue
    }

    private func outputChannelCount(for deviceID: AudioDeviceID) -> UInt32 {
        var address = outputAddress(
            selector: kAudioDevicePropertyStreamConfiguration,
            element: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else {
            return 0
        }
        let bufferList = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        return buffers.reduce(0) { $0 + $1.mNumberChannels }
    }
}

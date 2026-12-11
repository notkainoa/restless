import AudioToolbox
import CoreAudio
import Foundation
import os

enum AudioVolumeControl: Hashable {
    case virtualMain
    case scalar(AudioObjectPropertyElement)
}

protocol AudioOutputBackend: AnyObject {
    func defaultOutputDeviceIDs() -> [AudioDeviceID]
    func outputChannelCount(for deviceID: AudioDeviceID) -> UInt32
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
    private struct Restoration: Equatable {
        var mutedElements: [AudioObjectPropertyElement] = []
        var savedVolumes: [SavedVolume] = []

        var isEmpty: Bool { mutedElements.isEmpty && savedVolumes.isEmpty }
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
        var restoration = Restoration()
        let channelCount = backend.outputChannelCount(for: deviceID)
        let allChannels: Set<AudioObjectPropertyElement> = channelCount > 0
            ? Set((1...channelCount).map { AudioObjectPropertyElement($0) })
            : []

        let muteElements = backend.muteElements(for: deviceID)
        var uncoveredChannels = allChannels
        var fullyMuted = false

        if muteElements.contains(kAudioObjectPropertyElementMain) {
            switch backend.isMuted(deviceID: deviceID, element: kAudioObjectPropertyElementMain) {
            case true:
                fullyMuted = true
            case false:
                if backend.setMuted(true, deviceID: deviceID, element: kAudioObjectPropertyElementMain) {
                    restoration.mutedElements.append(kAudioObjectPropertyElementMain)
                    fullyMuted = true
                }
            case nil:
                break
            }
        } else if !muteElements.isEmpty {
            var allMuteElementsSucceeded = true
            for element in muteElements {
                switch backend.isMuted(deviceID: deviceID, element: element) {
                case true:
                    uncoveredChannels.remove(element)
                case false:
                    if backend.setMuted(true, deviceID: deviceID, element: element) {
                        restoration.mutedElements.append(element)
                        uncoveredChannels.remove(element)
                    } else {
                        allMuteElementsSucceeded = false
                    }
                case nil:
                    allMuteElementsSucceeded = false
                }
            }
            if allMuteElementsSucceeded && uncoveredChannels.isEmpty {
                fullyMuted = true
            }
        }

        if !fullyMuted {
            muteViaVolume(
                deviceID: deviceID,
                uncoveredChannels: uncoveredChannels,
                allChannels: allChannels,
                restoration: &restoration
            )
        }

        return restoration.isEmpty ? nil : restoration
    }

    private func muteViaVolume(
        deviceID: AudioDeviceID,
        uncoveredChannels: Set<AudioObjectPropertyElement>,
        allChannels: Set<AudioObjectPropertyElement>,
        restoration: inout Restoration
    ) {
        let controls = backend.volumeControls(for: deviceID)
        guard !controls.isEmpty else { return }

        let targetSpecificChannels = !uncoveredChannels.isEmpty && uncoveredChannels != allChannels
        if targetSpecificChannels {
            var remaining = uncoveredChannels
            for channel in uncoveredChannels.sorted() {
                let control = AudioVolumeControl.scalar(channel)
                if controls.contains(control), muteVolumeControl(control, deviceID: deviceID, restoration: &restoration) {
                    remaining.remove(channel)
                }
            }
            if remaining.isEmpty { return }
        }

        // Try whole-device volume controls in priority order; stop once one silences the output.
        for control in [AudioVolumeControl.virtualMain, .scalar(kAudioObjectPropertyElementMain)]
            where controls.contains(control) {
            if muteVolumeControl(control, deviceID: deviceID, restoration: &restoration) {
                return
            }
        }

        // Fall back to every remaining per-channel scalar volume control.
        let scalarChannels = controls.compactMap { control -> AudioObjectPropertyElement? in
            if case .scalar(let element) = control, element != kAudioObjectPropertyElementMain {
                return element
            }
            return nil
        }.sorted()
        for channel in scalarChannels {
            let control = AudioVolumeControl.scalar(channel)
            guard !restoration.savedVolumes.contains(where: { $0.control == control }) else { continue }
            _ = muteVolumeControl(control, deviceID: deviceID, restoration: &restoration)
        }
    }

    /// Returns true if the control is already silent or was successfully set to 0.
    private func muteVolumeControl(
        _ control: AudioVolumeControl,
        deviceID: AudioDeviceID,
        restoration: inout Restoration
    ) -> Bool {
        guard let current = backend.volume(for: control, deviceID: deviceID) else {
            return false
        }
        guard current > 0.0001 else { return true }
        guard backend.setVolume(0, for: control, deviceID: deviceID) else {
            return false
        }
        restoration.savedVolumes.append(SavedVolume(control: control, volume: current))
        return true
    }

    private func restore(_ restoration: Restoration, on deviceID: AudioDeviceID) {
        for element in restoration.mutedElements {
            backend.setMuted(false, deviceID: deviceID, element: element)
        }
        for entry in restoration.savedVolumes {
            // Only skip restoring when a successful read shows the user raised the volume while shut.
            if let current = backend.volume(for: entry.control, deviceID: deviceID), current > 0.001 {
                continue
            }
            backend.setVolume(entry.volume, for: entry.control, deviceID: deviceID)
        }
    }
}

final class CoreAudioOutputBackend: AudioOutputBackend {
    private static let logger = Logger(subsystem: "me.kainoa.Restless", category: "AudioMuter")

    private static let defaultOutputSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyDefaultSystemOutputDevice,
    ]

    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private var registeredSelectors: [AudioObjectPropertySelector] = []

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
        var controls: [AudioVolumeControl] = []
        if hasSettableProperty(
            deviceID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            element: kAudioObjectPropertyElementMain
        ) {
            controls.append(.virtualMain)
        }
        if hasSettableProperty(
            deviceID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            element: kAudioObjectPropertyElementMain
        ) {
            controls.append(.scalar(kAudioObjectPropertyElementMain))
        }
        let channels = outputChannelCount(for: deviceID)
        if channels > 0 {
            for channel in 1...channels {
                let element = AudioObjectPropertyElement(channel)
                if hasSettableProperty(
                    deviceID: deviceID,
                    selector: kAudioDevicePropertyVolumeScalar,
                    element: element
                ) {
                    controls.append(.scalar(element))
                }
            }
        }
        return controls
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
        var registered: [AudioObjectPropertySelector] = []
        for selector in Self.defaultOutputSelectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let status = AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                DispatchQueue.main,
                block
            )
            if status == noErr {
                registered.append(selector)
            } else {
                Self.logger.error("Failed to observe CoreAudio selector \(selector): OSStatus \(status)")
            }
        }
        if !registered.isEmpty {
            listenerBlock = block
            registeredSelectors = registered
        }
    }

    func stopObservingDefaultOutputs() {
        guard let block = listenerBlock else { return }
        listenerBlock = nil
        let selectors = registeredSelectors
        registeredSelectors = []
        for selector in selectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let status = AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                DispatchQueue.main,
                block
            )
            if status != noErr {
                Self.logger.error("Failed to remove CoreAudio observer for selector \(selector): OSStatus \(status)")
            }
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

    func outputChannelCount(for deviceID: AudioDeviceID) -> UInt32 {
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

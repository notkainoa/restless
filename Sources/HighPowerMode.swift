import Foundation

/// Reads the power adapter's Energy Mode from `pmset`, which needs no privileges to read.
enum HighPowerMode {
    struct Reading: Equatable {
        /// False on Macs without High Power Mode.
        var supported: Bool
        /// The AC `powermode` is High Power. Nil when it couldn't be read.
        var isOn: Bool?
    }

    /// Runs off the main thread; `pmset` takes a few milliseconds.
    static func read() async -> Reading {
        await Task.detached(priority: .userInitiated) {
            guard let capabilities = pmset(["-g", "cap"]) else { return Reading(supported: false, isOn: nil) }
            guard PowerMode.supportsHighPower(capabilities: capabilities) else { return Reading(supported: false, isOn: nil) }
            let mode = pmset(["-g", "custom"]).flatMap(PowerMode.adapterMode(custom:))
            return Reading(supported: true, isOn: mode.map { $0 == PowerMode.high })
        }.value
    }

    private static func pmset(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

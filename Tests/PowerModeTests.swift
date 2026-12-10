import Foundation
import Testing

/// `pmset` output as real Macs print it. The parsing decides whether the High Power Mode switch
/// appears and what it shows, so these pin it to the text it has to read.
@Suite struct PowerModeTests {
    // MARK: pmset -g cap

    /// A 14-inch MacBook Pro (M5 Pro, macOS 26.6) on its power adapter.
    static let capabilitiesOnAdapter = """
    Capabilities for AC Power:
     displaysleep
     disksleep
     sleep
     womp
     standby
     powernap
     ttyskeepawake
     hibernatemode
     hibernatefile
     tcpkeepalive
     lowpowermode
     highpowermode
    """

    /// On battery pmset lists only that power source, so there is no AC list. Not captured from a Mac:
    /// it is the adapter list under the battery heading, and only the heading matters here.
    static let capabilitiesOnBattery = """
    Capabilities for Battery Power:
     displaysleep
     disksleep
     sleep
     standby
     powernap
     ttyskeepawake
     hibernatemode
     hibernatefile
     tcpkeepalive
     lessbright
     lowpowermode
     highpowermode
    """

    /// A Mac with Low Power Mode but no High Power Mode, such as a MacBook Air. Also not captured:
    /// the list above without `highpowermode`. CI runs the live test below on a Mac without it.
    static let capabilitiesWithoutHighPower = """
    Capabilities for AC Power:
     displaysleep
     disksleep
     sleep
     womp
     standby
     powernap
     ttyskeepawake
     hibernatemode
     hibernatefile
     tcpkeepalive
     lowpowermode
    """

    @Test func highPowerIsSupportedOnTheAdapter() {
        #expect(PowerMode.supportsHighPower(capabilities: Self.capabilitiesOnAdapter))
    }

    @Test func highPowerIsSupportedWhileOnBattery() {
        #expect(PowerMode.supportsHighPower(capabilities: Self.capabilitiesOnBattery))
    }

    @Test func highPowerIsUnsupportedWhenNotListed() {
        #expect(!PowerMode.supportsHighPower(capabilities: Self.capabilitiesWithoutHighPower))
    }

    @Test func lowPowerModeAloneIsNotHighPower() {
        #expect(!PowerMode.supportsHighPower(capabilities: "Capabilities for AC Power:\n lowpowermode\n"))
    }

    @Test func emptyOrUnexpectedCapabilitiesAreUnsupported() {
        #expect(!PowerMode.supportsHighPower(capabilities: ""))
        #expect(!PowerMode.supportsHighPower(capabilities: "pmset: unrecognized option\n"))
        #expect(!PowerMode.supportsHighPower(capabilities: " nothighpowermode\n highpowermodex\n"))
    }

    // MARK: pmset -g custom

    /// The same MacBook Pro: Low Power on battery, and `adapter` on the power adapter.
    static func custom(adapter: Int) -> String {
        """
        Battery Power:
         Sleep On Power Button 1
         powermode            1
         standby              1
         ttyskeepawake        1
         hibernatemode        3
         powernap             1
         hibernatefile        /var/vm/sleepimage
         displaysleep         2
         womp                 0
         networkoversleep     0
         sleep                1
         lessbright           1
         tcpkeepalive         1
         disksleep            10
        AC Power:
         Sleep On Power Button 1
         powermode            \(adapter)
         standby              1
         ttyskeepawake        1
         hibernatemode        3
         powernap             1
         hibernatefile        /var/vm/sleepimage
         displaysleep         10
         womp                 1
         networkoversleep     0
         sleep                0
         tcpkeepalive         1
         disksleep            10
        """
    }

    @Test(arguments: [PowerMode.automatic, PowerMode.low, PowerMode.high])
    func adapterModeIsReadFromTheAdapterSection(mode: Int) {
        // The battery section says 1 throughout; reading it instead would fail two of these.
        #expect(PowerMode.adapterMode(custom: Self.custom(adapter: mode)) == mode)
    }

    @Test func adapterModeIsReadWhenTheAdapterSectionComesFirst() {
        let output = "AC Power:\n powermode            2\n sleep                0\nBattery Power:\n powermode            1\n"
        #expect(PowerMode.adapterMode(custom: output) == PowerMode.high)
    }

    @Test func adapterModeIsReadOnADesktopWithNoBattery() {
        #expect(PowerMode.adapterMode(custom: "AC Power:\n powermode            2\n sleep                0\n") == PowerMode.high)
    }

    @Test func adapterModeIgnoresOtherPowerSources() {
        #expect(PowerMode.adapterMode(custom: "Battery Power:\n powermode            2\n") == nil)
        #expect(PowerMode.adapterMode(custom: "UPS Power:\n powermode            2\n") == nil)
    }

    @Test func adapterModeIsMissingWhenPmsetDoesNotReportIt() {
        #expect(PowerMode.adapterMode(custom: "") == nil)
        #expect(PowerMode.adapterMode(custom: "AC Power:\n sleep                0\n hibernatemode        3\n") == nil)
        #expect(PowerMode.adapterMode(custom: "AC Power:\n powermode            high\n") == nil)
    }

    // MARK: What the helper runs

    @Test func theHelperOnlySetsTheAdapterToHighPowerOrAutomatic() {
        #expect(PowerMode.adapterArguments(highPower: true) == ["-c", "powermode", "2"])
        #expect(PowerMode.adapterArguments(highPower: false) == ["-c", "powermode", "0"])
    }

    // MARK: This machine

    /// Runs the real `pmset` on whatever Mac runs the tests, including CI's, which has no High Power Mode.
    /// It can't know the right answer there, so it checks the reading agrees with pmset's own output.
    @Test func theLiveReadingMatchesWhatPmsetPrints() async throws {
        let capabilities = try pmset("-g", "cap")
        let custom = try pmset("-g", "custom")
        print("pmset -g cap:\n\(capabilities)\npmset -g custom:\n\(custom)")

        let reading = await HighPowerMode.read()
        // A whole line, as pmset prints it, so a longer feature name can't count.
        let listed = capabilities.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == "highpowermode" }
        #expect(reading.supported == listed)
        if listed {
            let mode = try #require(PowerMode.adapterMode(custom: custom), "a Mac with High Power Mode reports the adapter's powermode")
            #expect(reading.isOn == (mode == PowerMode.high))
        } else {
            #expect(reading.isOn == nil)
        }
    }

    /// Throws when pmset fails, so a broken pmset fails the test instead of reading as "unsupported".
    private func pmset(_ arguments: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0, !output.isEmpty else {
            throw PmsetFailed(arguments: arguments, status: process.terminationStatus)
        }
        return output
    }

    private struct PmsetFailed: Error, CustomStringConvertible {
        let arguments: [String]
        let status: Int32
        var description: String { "pmset \(arguments.joined(separator: " ")) exited with \(status) or printed nothing" }
    }
}

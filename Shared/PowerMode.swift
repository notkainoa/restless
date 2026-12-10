import Foundation

/// macOS's Energy Mode, as `pmset` stores it per power source in `powermode`.
enum PowerMode {
    static let automatic = 0
    static let low = 1
    static let high = 2

    /// The only arguments the helper ever passes to pmset for this: the charger's (`-c`) mode, High Power or Automatic.
    static func adapterArguments(highPower: Bool) -> [String] {
        ["-c", "powermode", String(highPower ? high : automatic)]
    }

    /// True when `pmset -g cap` lists `highpowermode` for AC power, which only Macs that support it do.
    static func supportsHighPower(capabilities output: String) -> Bool {
        section("AC Power", in: output).contains { $0 == "highpowermode" }
    }

    /// The AC `powermode` from `pmset -g custom`, or nil when it isn't listed.
    static func adapterMode(custom output: String) -> Int? {
        for line in section("AC Power", in: output) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count == 2, parts[0] == "powermode", let value = Int(parts[1]) { return value }
        }
        return nil
    }

    /// The trimmed lines under a heading such as "AC Power:" or "Capabilities for AC Power:", up to the next heading.
    private static func section(_ name: String, in output: String) -> [String] {
        var lines: [String] = []
        var inside = false
        for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasSuffix(":") {
                inside = line == "\(name):" || line.hasSuffix(" \(name):")
                continue
            }
            if inside { lines.append(line) }
        }
        return lines
    }
}

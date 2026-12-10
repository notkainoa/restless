import AppKit

enum HelperSetupChoice {
    case setUpHelper
    case justThisTime
    case cancel
}

/// A switch that changes a system power setting, which takes the helper or a password.
enum HelperFeature {
    case lidClosed
    case highPowerMode

    fileprivate var question: String {
        switch self {
        case .lidClosed: "Keep the Mac awake with the lid closed?"
        case .highPowerMode: "Change High Power Mode?"
        }
    }

    /// How the alerts refer to the switch, mid-sentence.
    fileprivate var switchName: String {
        switch self {
        case .lidClosed: "the lid toggle"
        case .highPowerMode: "High Power Mode"
        }
    }

    fileprivate var justThisTime: String {
        switch self {
        case .lidClosed: "keeps the Mac awake now"
        case .highPowerMode: "changes it now"
        }
    }

    fileprivate var tryAgain: String {
        switch self {
        case .lidClosed: "turn on Lid Closed Keep Awake again"
        case .highPowerMode: "flip High Power Mode again"
        }
    }
}

enum Prompts {
    /// `needsApproval`: the helper is registered but off in Login Items & Extensions, as it is after an update.
    @MainActor
    static func offerHelperSetup(for feature: HelperFeature = .lidClosed, needsApproval: Bool = false) -> HelperSetupChoice {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = feature.question
        let why = needsApproval
            ? """
            Restless's background helper is turned off in Login Items & Extensions, \
            which can happen after an update. Turn “Restless” on there once and \
            \(feature.switchName) won't ask for a password.
            """
            : """
            This needs a small background helper that runs with elevated rights. \
            macOS will ask you to approve “Restless” once under Login Items & \
            Extensions — after that \(feature.switchName) never asks for a password.
            """
        alert.informativeText = """
        \(why)

        Prefer not to? “Just This Time” \(feature.justThisTime) with a single \
        password prompt instead.
        """
        alert.addButton(withTitle: needsApproval ? "Turn On Helper…" : "Set Up Helper…")
        alert.addButton(withTitle: "Just This Time")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .setUpHelper
        case .alertSecondButtonReturn: return .justThisTime
        default: return .cancel
        }
    }

    @MainActor
    static func explainHelperApproval(for feature: HelperFeature = .lidClosed) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Approve the Restless background helper"
        alert.informativeText = """
        In the window that just opened (Login Items & Extensions), turn on \
        “Restless”. Then \(feature.tryAgain); it won't ask for a password after that.
        """
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}

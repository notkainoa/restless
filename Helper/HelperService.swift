import Foundation

final class HelperService: NSObject, HelperProtocol {
    func ping(withReply reply: @escaping () -> Void) {
        reply()
    }

    func setDisableSleep(_ enabled: Bool, withReply reply: @escaping (Bool) -> Void) {
        reply(runPmset(["-a", "disablesleep", enabled ? "1" : "0"]))
    }

    func setHighPowerMode(_ enabled: Bool, withReply reply: @escaping (Bool) -> Void) {
        reply(runPmset(PowerMode.adapterArguments(highPower: enabled)))
    }

    private func runPmset(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}

final class HelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    private var liveConnections = 0
    private var pendingExit: DispatchWorkItem?

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard CodeSigning.currentCodeIsIntact() else { exit(0) }
        if let requirement = CodeSigning.sameTeamRequirement(identifier: HelperConstants.appIdentifier) {
            connection.setCodeSigningRequirement(requirement)
        }
        connection.exportedInterface = NSXPCInterface(with: HelperProtocol.self)
        connection.exportedObject = HelperService()
        connection.invalidationHandler = { [weak self] in
            DispatchQueue.main.async { self?.connectionEnded() }
        }
        DispatchQueue.main.async { self.connectionStarted() }
        connection.resume()
        return true
    }

    private func connectionStarted() {
        liveConnections += 1
        pendingExit?.cancel()
    }

    // Exit when idle so launchd respawns us from the current bundle after an update; 30s clears its ~10s respawn throttle.
    private func connectionEnded() {
        liveConnections -= 1
        guard liveConnections == 0 else { return }
        let exitWork = DispatchWorkItem { exit(0) }
        pendingExit = exitWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: exitWork)
    }
}

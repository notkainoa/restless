import Foundation

@objc protocol HelperProtocol {
    func ping(withReply reply: @escaping () -> Void)
    func setDisableSleep(_ enabled: Bool, withReply reply: @escaping (Bool) -> Void)
    /// Sets the power adapter's energy mode: High Power when on, Automatic when off. Leaves the battery setting alone.
    /// Helpers from 1.2.2 and earlier don't have this; the connection drops instead of replying.
    func setHighPowerMode(_ enabled: Bool, withReply reply: @escaping (Bool) -> Void)
}

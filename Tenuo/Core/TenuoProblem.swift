import Foundation

/// Something that stops mappings from working until it clears, shown to the
/// user instead of failing silently.
enum TenuoProblem: Equatable {
    case notRunning
    /// An app turned on Secure Input, which hides keystrokes from Tenuo.
    /// macOS doesn't reliably say which app, so the message names none.
    case secureInput
    case capsLockUnavailable

    /// Brief retries are normal after login, wake or a profile switch.
    static let gracePeriod: TimeInterval = 5

    static func current(
        isTrusted: Bool,
        isEnabled: Bool,
        isRunning: Bool,
        capsLockFailingFor: TimeInterval?,
        isSecureInputOn: Bool = false
    ) -> TenuoProblem? {
        // Missing access and a switched-off app have their own messages.
        guard isTrusted, isEnabled else { return nil }
        guard isRunning else { return .notRunning }
        // Read only when the menu or editor refreshes, so nothing polls.
        if isSecureInputOn { return .secureInput }
        if let capsLockFailingFor, capsLockFailingFor >= gracePeriod {
            return .capsLockUnavailable
        }
        return nil
    }

    /// Secure Input usually clears by itself, so it stays out of the menu bar.
    var showsInMenuBar: Bool {
        if case .secureInput = self { return false }
        return true
    }

    /// Short status, shown beside the app name.
    var status: String {
        switch self {
        case .notRunning: "Not running"
        case .secureInput: "Blocked by Secure Input"
        case .capsLockUnavailable: "Caps Lock layers aren't working"
        }
    }

    var headline: String {
        switch self {
        case .notRunning: "Tenuo isn't running"
        case .secureInput: "Secure Input is blocking Tenuo"
        case .capsLockUnavailable: "Caps Lock layers aren't working"
        }
    }

    var explanation: String {
        switch self {
        case .notRunning:
            "macOS didn't let Tenuo start reading the keyboard, so your mappings aren't active. Tenuo keeps trying."
        case .secureInput:
            "An app turned on Secure Input, which hides keys from Tenuo, so your mappings won't work. It usually ends when you leave a password field. If it doesn't, check password managers and Terminal's Secure Keyboard Entry, or quit the app you typed a password in."
        case .capsLockUnavailable:
            "Tenuo couldn't set up Caps Lock, so layers it triggers won't work. Other keys still work. Tenuo keeps trying."
        }
    }
}

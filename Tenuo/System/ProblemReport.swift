import AppKit
import OSLog

/// Opens an email to support with what is needed to diagnose a problem:
/// versions, the current status and Tenuo's recent errors.
@MainActor
enum ProblemReport {
    static let address = "hello@pborges.dev"

    static func send(status: String) {
        // Reading the log can take a moment after a long uptime.
        Task {
            let details = await Task.detached { () -> String in
                Self.diagnostics(status: status)
            }.value
            let body = """
                What happened?



                ---
                \(details)
                """
            open(body: body)
        }
    }

    private static func open(body: String) {
        let subject = "\(AppIdentity.displayName) problem report"
        if let url = URL(
            string: "mailto:\(address)?subject=\(encoded(subject))&body=\(encoded(body))"),
            NSWorkspace.shared.open(url)
        {
            return
        }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(body, forType: .string)
        let alert = NSAlert()
        alert.messageText = "Report copied"
        alert.informativeText =
            "No mail app is set up. The report is on the clipboard. Paste it into an email to \(address)."
        alert.runModal()
    }

    nonisolated static func diagnostics(status: String) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        var lines = [
            "\(AppIdentity.displayName) \(version) (\(build))",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Mac: \(hardwareModel)",
            "Status: \(status)",
        ]
        let errors = recentErrors()
        lines.append("Recent errors:" + (errors.isEmpty ? " none" : ""))
        lines += errors
        return lines.joined(separator: "\n")
    }

    private nonisolated static var hardwareModel: String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return String(cString: model)
    }

    /// The last distinct errors from this launch. A retry loop logs the same
    /// line every second, so repeats collapse into one line with a count.
    private nonisolated static func recentErrors(limit: Int = 15) -> [String] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return [] }
        let since = store.position(date: Date().addingTimeInterval(-24 * 60 * 60))
        guard let entries = try? store.getEntries(at: since) else { return [] }

        var collapsed: [(message: String, last: Date, count: Int)] = []
        let threshold = OSLogEntryLog.Level.error.rawValue
        for case let entry as OSLogEntryLog in entries
        where entry.subsystem == "app.tenuo" && entry.level.rawValue >= threshold {
            let message = "[\(entry.category)] \(entry.composedMessage)"
            if let index = collapsed.firstIndex(where: { $0.message == message }) {
                collapsed[index].last = entry.date
                collapsed[index].count += 1
            } else {
                collapsed.append((message, entry.date, 1))
            }
        }

        let time = Date.FormatStyle(date: .omitted, time: .standard)
        return collapsed.sorted { $0.last < $1.last }.suffix(limit).map {
            let repeats = $0.count > 1 ? " (×\($0.count))" : ""
            return "\($0.last.formatted(time)) \($0.message)\(repeats)"
        }
    }

    private static func encoded(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}

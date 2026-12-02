import Foundation

/// Log formatting helpers used by UILogSessionsPage and UILogSessionPage.
enum LogSessionsPage {
    static func title(_ session: CueLog.Session) -> String {
        DateFormatter.settingsWhen.string(from: session.started) + (session.isCurrent ? " (now)" : "")
    }

    static func value(_ session: CueLog.Session) -> String {
        var parts: [String] = []
        if session.crashed { parts.append("Crashed") }
        if session.marks > 0 { parts.append(session.marks == 1 ? "1 mark" : "\(session.marks) marks") }
        if session.hangs > 0 { parts.append(session.hangs == 1 ? "1 hang" : "\(session.hangs) hangs") }
        parts.append(ByteCountFormatter.string(fromByteCount: session.bytes, countStyle: .file))
        return parts.joined(separator: " · ")
    }
}

enum LogSessionPage {
    static func label(_ line: CueLog.Line) -> String {
        let name = switch line.tag {
        case "MARK": "Mark"
        case "WARN": "Warning"
        case "HANG": "Hang"
        case "EXIT": "Ended"
        default: "Crash"
        }
        return name + ": " + line.text
    }
}

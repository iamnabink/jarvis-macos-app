import Foundation

/// Apple Mail, deliberately read-only.
///
/// There is no public framework for Mail, so this goes through AppleScript — but the
/// scripts only ever read. Nothing here sends, deletes, or modifies a message, and
/// that line is deliberate: an assistant that can mishear should not be able to mail
/// someone on your behalf.
enum MailAccess {

    struct Summary {
        let unreadCount: Int
        let recent: [Message]
    }

    struct Message {
        let sender: String
        let subject: String
        let received: String
    }

    static func unreadCount() async -> Int {
        let script = """
        tell application "Mail"
            set total to 0
            repeat with acct in accounts
                try
                    repeat with mbox in mailboxes of acct
                        try
                            set total to total + (count of (messages of mbox whose read status is false))
                        end try
                    end repeat
                end try
            end repeat
            return total as string
        end tell
        """
        guard let output = try? await AppleScript.run(script, timeout: 25) else { return 0 }
        return Int(output) ?? 0
    }

    /// Most recent unread messages across every account.
    static func recentUnread(limit: Int = 5) async -> [Message] {
        let script = """
        set out to ""
        tell application "Mail"
            repeat with acct in accounts
                try
                    set box to mailbox "INBOX" of acct
                    set msgs to (messages of box whose read status is false)
                    set n to count of msgs
                    if n > \(limit) then set n to \(limit)
                    repeat with i from 1 to n
                        set m to item i of msgs
                        try
                            set out to out & (sender of m) & "|||" & (subject of m) & "|||" & ((date received of m) as string) & linefeed
                        end try
                    end repeat
                end try
            end repeat
        end tell
        return out
        """
        guard let output = try? await AppleScript.run(script, timeout: 30), !output.isEmpty else { return [] }
        return output.split(separator: "\n").compactMap { line in
            let parts = line.components(separatedBy: "|||")
            guard parts.count >= 3 else { return nil }
            return Message(sender: parts[0], subject: parts[1], received: parts[2])
        }
    }

    static func promptBlock() async -> String {
        let count = await unreadCount()
        guard count > 0 else { return "" }
        let recent = await recentUnread(limit: 3)
        var block = "\nHIS MAIL: \(count) unread.\n"
        if !recent.isEmpty {
            block += recent.map { "- \($0.sender): \($0.subject)" }.joined(separator: "\n") + "\n"
        }
        return block
    }
}

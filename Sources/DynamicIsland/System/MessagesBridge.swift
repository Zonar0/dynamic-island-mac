import Foundation

/// Réponse rapide dans Messages (AppleScript) : la conversation est retrouvée d'après le nom affiché
/// dans la notification (contact ou nom du groupe).
enum MessagesBridge {
    private static let queue = DispatchQueue(label: "dynamicisland.messages", qos: .userInitiated)

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func reply(to name: String, text: String, completion: @escaping @Sendable (Bool, String?) -> Void) {
        let n = escape(name), t = escape(text)
        let source = """
        tell application "Messages"
            set targetChat to missing value
            repeat with c in chats
                try
                    if (name of c) is "\(n)" then set targetChat to c
                end try
                if targetChat is missing value then
                    repeat with p in participants of c
                        try
                            if (full name of p) is "\(n)" or (name of p) is "\(n)" or (handle of p) is "\(n)" then
                                set targetChat to c
                                exit repeat
                            end if
                        end try
                    end repeat
                end if
                if targetChat is not missing value then exit repeat
            end repeat
            if targetChat is missing value then return "notfound"
            send "\(t)" to targetChat
            return "ok"
        end tell
        """
        queue.async {
            var err: NSDictionary?
            let r = NSAppleScript(source: source)?.executeAndReturnError(&err).stringValue
            if r == "ok" { completion(true, nil) }
            else if r == "notfound" { completion(false, L("Conversation « {0} » introuvable dans Messages", name)) }
            else { completion(false, (err?[NSAppleScript.errorMessage] as? String) ?? "Envoi impossible") }
        }
    }
}

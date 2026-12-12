import Foundation

public struct BrowserSession: Sendable {
    public let token: String
    public let userID: String
    public init?(localUser: String) {
        guard localUser.utf8.count < 100_000, let data = localUser.data(using: .utf8) else { return nil }
        // The web player stores a JSON object under "localuser". Accept a JSON
        // string wrapper as well, so a double-encoded value does not break login.
        var object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        if let text = object as? String, let nested = text.data(using: .utf8) {
            object = try? JSONSerialization.jsonObject(with: nested, options: [.fragmentsAllowed])
        }
        guard let root = object as? [String: Any] else { return nil }
        let infos = root["infos"] as? [String: Any]
        let user = root["user"] as? [String: Any] ?? infos?["user"] as? [String: Any]
        let candidates = [root, infos, user].compactMap { $0 }
        let token = candidates.lazy.compactMap { value -> String? in
            for key in ["token", "user_auth_token", "userAuthToken"] {
                if let string = value[key] as? String,
                   !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return string }
            }
            return nil
        }.first
        guard let token, token.utf8.count < 16_384 else { return nil }
        let id = candidates.lazy.compactMap { value -> String? in
            for key in ["id", "user_id", "userId"] {
                let candidate = (value[key] as? NSNumber)?.stringValue ?? value[key] as? String
                if let candidate, (UInt64(candidate) ?? 0) > 0 { return candidate }
            }
            return nil
        }.first
        guard let id else { return nil }
        self.token = token
        userID = id
    }
    public static func acceptsOrigin(_ url: URL?) -> Bool {
        url?.scheme == "https" && url?.host?.lowercased() == "play.qobuz.com" && url?.port == nil
    }
}

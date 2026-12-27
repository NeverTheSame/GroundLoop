import CryptoKit
import Foundation

extension LLMAccount {
    /// Who the credentials belong to, as far as it can be told. Consent to share is tied to it.
    /// Codex tokens name their account; other providers only reveal that a re-import happened.
    public var identityMark: String? {
        guard service == .codex, let token = (primaryToken ?? tokens.first)?.accessToken else { return importMark }
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return importMark }
        var body = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        body += String(repeating: "=", count: (4 - body.count % 4) % 4)
        guard let data = Data(base64Encoded: body),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let auth = claims["https://api.openai.com/auth"] as? [String: Any],
              let account = auth["chatgpt_account_id"] as? String else { return importMark }
        // Members of one workspace share an account ID, so the user is part of the identity.
        let user = auth["chatgpt_user_id"] as? String ?? claims["sub"] as? String ?? ""
        return SHA256.hash(data: Data("\(account)|\(user)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

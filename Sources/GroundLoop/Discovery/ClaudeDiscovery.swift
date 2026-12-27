import Foundation

/// Discovers Claude tokens from credential file or keychain
public struct ClaudeDiscovery: TokenDiscoverer {
    public let service = LLMService.claude
    
    private let credentialPath: String
    private let keychainService = "Claude Code-credentials"
    /// Claude Code keychain items to try, newest first. Claude Code can keep
    /// several: an empty leftover and a live one under the same service name
    /// (different accounts), plus older ones with suffixed names such as
    /// "Claude Code-credentials-6a97b7eb".
    private let keychainItems: @Sendable (String) -> [KeychainItemRef]
    private let readKeychain: @Sendable (KeychainItemRef) -> String?
    /// Each read of another app's keychain item can show a password prompt,
    /// so read at most this many per discovery.
    static let maxKeychainReads = 2
    
    public init() {
        self.init(
            credentialPath: "~/.claude/.credentials.json",
            keychainItems: { KeychainStorage.genericPasswordItems(withPrefix: $0) }
        ) {
            KeychainStorage.readGenericPassword(service: $0.service, account: $0.account)
        }
    }

    internal init(
        credentialPath: String,
        keychainItems: @escaping @Sendable (String) -> [KeychainItemRef] = { [KeychainItemRef(service: $0)] },
        readKeychain: @escaping @Sendable (KeychainItemRef) -> String?
    ) {
        self.credentialPath = credentialPath
        self.keychainItems = keychainItems
        self.readKeychain = readKeychain
    }
    
    public func discover() async throws -> DiscoveryResult? {
        // Try credential file first
        let fileResult = try? discoverFromFile()
        if let fileResult, fileResult.tokens.first?.isExpired != true {
            return fileResult
        }
        
        // Fallback to keychain. On macOS Claude Code keeps its live session
        // there, so a leftover credentials file can hold a long-expired token.
        guard let keychainResult = discoverFromKeychain() else { return fileResult }
        guard let fileResult else { return keychainResult }
        // Both expired: keep whichever expires last, since it's the likeliest
        // to still have a refresh token the server accepts.
        let keychainExpiry = keychainResult.tokens.first?.expiresAt ?? .distantPast
        let fileExpiry = fileResult.tokens.first?.expiresAt ?? .distantPast
        return keychainExpiry >= fileExpiry ? keychainResult : fileResult
    }
    
    private func discoverFromFile() throws -> DiscoveryResult? {
        let path = (credentialPath as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let accessToken = oauth["accessToken"] as? String, !accessToken.isEmpty else {
            return nil
        }
        
        let refreshToken = oauth["refreshToken"] as? String
        let expiresAt: Date? = {
            guard let ms = oauth["expiresAt"] as? Double, ms > 0 else { return nil }
            return Date(timeIntervalSince1970: ms / 1000)
        }()
        
        let token = TokenInfo(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            source: .discovered
        )
        
        return DiscoveryResult(service: .claude, tokens: [token], source: "file")
    }
    
    private func discoverFromKeychain() -> DiscoveryResult? {
        var items = keychainItems(keychainService)
        if items.isEmpty {
            items = [KeychainItemRef(service: keychainService)]
        }

        // Newest first; stop at the first live token. Reads are capped
        // because each one can prompt for the login password.
        var bestExpired: DiscoveryResult?
        for item in items.prefix(Self.maxKeychainReads) {
            guard let raw = readKeychain(item),
                  let result = parseKeychainItem(raw),
                  let token = result.tokens.first else { continue }
            if !token.isExpired {
                return result
            }
            let bestExpiry = bestExpired?.tokens.first?.expiresAt ?? .distantPast
            if bestExpired == nil || (token.expiresAt ?? .distantPast) > bestExpiry {
                bestExpired = result
            }
        }
        return bestExpired
    }

    private func parseKeychainItem(_ raw: String) -> DiscoveryResult? {
        // May be hex-encoded UTF-8
        let jsonString = decodeHexIfNeeded(raw)
        
        guard let data = jsonString.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let accessToken = oauth["accessToken"] as? String, !accessToken.isEmpty else {
            return nil
        }
        
        let refreshToken = oauth["refreshToken"] as? String
        let expiresAt: Date? = {
            guard let ms = oauth["expiresAt"] as? Double, ms > 0 else { return nil }
            return Date(timeIntervalSince1970: ms / 1000)
        }()
        
        let token = TokenInfo(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            source: .discovered
        )
        
        return DiscoveryResult(service: .claude, tokens: [token], source: "keychain")
    }
    
    /// Decode hex-encoded UTF-8 (macOS keychain sometimes returns this)
    private func decodeHexIfNeeded(_ input: String) -> String {
        var hex = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("0x") || hex.hasPrefix("0X") {
            hex = String(hex.dropFirst(2))
        }
        
        guard hex.count % 2 == 0,
              hex.allSatisfy({ $0.isHexDigit }) else {
            return input
        }
        
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let nextIndex = hex.index(index, offsetBy: 2)
            if let byte = UInt8(hex[index..<nextIndex], radix: 16) {
                bytes.append(byte)
            }
            index = nextIndex
        }
        
        return String(decoding: bytes, as: UTF8.self)
    }
}

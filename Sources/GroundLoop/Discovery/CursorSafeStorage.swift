import CommonCrypto
import Foundation

/// Reads values Cursor encrypts with Electron's safeStorage on macOS: a prefix,
/// then base64 of "v10" + AES-128-CBC, keyed by a password in the login Keychain.
enum CursorSafeStorage {
    static let keychainService = "Cursor Safe Storage"
    private static let prefix = "cursor-safe-storage:"

    static func isEncrypted(_ value: String) -> Bool { value.hasPrefix(prefix) }

    /// Returns nil unless the result is shaped like a JWT, because a wrong key
    /// can occasionally produce valid padding.
    static func decrypt(_ value: String, password: String) -> String? {
        guard isEncrypted(value),
              let encoded = value.split(separator: ":").last,
              let sealed = Data(base64Encoded: String(encoded)),
              sealed.starts(with: Data("v10".utf8)) else { return nil }
        let cipher = [UInt8](sealed.dropFirst(3))
        guard !cipher.isEmpty else { return nil }

        let salt = Array("saltysalt".utf8)
        var key = [UInt8](repeating: 0, count: kCCKeySizeAES128)
        guard CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), password, password.utf8.count, salt, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count
        ) == Int32(kCCSuccess) else { return nil }

        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        var output = [UInt8](repeating: 0, count: cipher.count + kCCBlockSizeAES128)
        let capacity = output.count
        var length = 0
        guard CCCrypt(
            CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
            key, key.count, iv, cipher, cipher.count, &output, capacity, &length
        ) == CCCryptorStatus(kCCSuccess),
              let text = String(bytes: output.prefix(length), encoding: .utf8),
              text.split(separator: ".").count == 3 else { return nil }
        return text
    }
}

/// Shown on the account card as is, so each message says what to do next.
enum CursorLoginError: Error, CustomStringConvertible {
    case encrypted
    case rejected

    var description: String {
        switch self {
        case .encrypted: "Cursor login is encrypted. Click the magnifying glass and allow access."
        case .rejected: "Cursor login rejected. Open Cursor, then click the magnifying glass."
        }
    }
}

import Foundation
import Security

// OpenSSH reads one line into a 1024-byte askpass buffer. Reject input that
// could be truncated instead of authenticating or saving a different value.
struct SSHPassword: Sendable, CustomStringConvertible {
    let bytes: Data
    var description: String { "<redacted>" }

    init(_ bytes: Data) throws {
        guard (1...1023).contains(bytes.count), !bytes.contains(0), !bytes.contains(10),
              !bytes.contains(13) else { throw Problem(tr("ssh.passwordInvalid")) }
        self.bytes = bytes
    }
}

protocol SSHCredentialStore: Sendable {
    func read(_ account: String) throws -> SSHPassword
    func save(_ password: SSHPassword, for account: String) throws
    func forget(_ account: String) throws
}

struct SSHKeychain: SSHCredentialStore {
    // The local file-based Keychain supports Cairn's ad hoc signing. Do not
    // opt into synchronizable items or share OpenSSH's private key entries.
    private func query(_ account: String) -> [CFString:Any] {
        [kSecClass:kSecClassGenericPassword, kSecAttrService:"local.cairn.browser.ssh",
         kSecAttrAccount:account, kSecUseDataProtectionKeychain:false]
    }

    private func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecItemNotFound: throw Problem(tr("ssh.noPassword"))
        case errSecUserCanceled, errSecAuthFailed: throw Problem(tr("ssh.keychainDenied"))
        case errSecInteractionNotAllowed, errSecNotAvailable: throw Problem(tr("ssh.keychainLocked"))
        default: throw Problem(tr("ssh.keychainError",["code":String(status)]))
        }
    }

    func read(_ account: String) throws -> SSHPassword {
        var q = query(account)
        q[kSecMatchLimit] = kSecMatchLimitOne
        q[kSecReturnData] = true
        var value: CFTypeRef?
        try check(SecItemCopyMatching(q as CFDictionary,&value))
        guard let data = value as? Data else { throw Problem(tr("ssh.noPassword")) }
        return try SSHPassword(data)
    }

    func save(_ password: SSHPassword, for account: String) throws {
        var item = query(account)
        item[kSecValueData] = password.bytes
        item[kSecAttrLabel] = "Cairn SSH · " + account
        let status = SecItemAdd(item as CFDictionary,nil)
        if status == errSecDuplicateItem {
            try check(SecItemUpdate(query(account) as CFDictionary,[kSecValueData:password.bytes] as CFDictionary))
        } else { try check(status) }
    }

    func forget(_ account: String) throws {
        try check(SecItemDelete(query(account) as CFDictionary))
    }
}

enum SSHLogin: Sendable {
    case entered(SSHPassword, remember: Bool)
    case saved
}

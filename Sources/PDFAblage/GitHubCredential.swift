import Foundation
import Security

enum GitHubCredential {
    static let service = "de.robinwiemer.pdfablage.github-updates"
    private static func query(repository: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: repository]
    }
    static func read(repository: String) throws -> String? {
        var query = query(repository: repository)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { throw error(status) }
        return value
    }
    static func save(_ token: String, repository: String) throws {
        let query = query(repository: repository)
        let attributes = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(attributes) { _, new in new }
            item[kSecAttrLabel as String] = "PDF-Ablage – private GitHub-Updates"
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw error(added) }
        } else if status != errSecSuccess { throw error(status) }
    }
    static func delete(repository: String) throws {
        let status = SecItemDelete(query(repository: repository) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw error(status) }
    }
    private static func error(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey:
            "Der GitHub-Zugang konnte nicht im Schlüsselbund gelesen oder gespeichert werden. " +
            (SecCopyErrorMessageString(status, nil) as String? ?? "Fehler \(status)")])
    }
}

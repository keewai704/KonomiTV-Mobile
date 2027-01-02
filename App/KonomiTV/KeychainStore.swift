import Foundation
import Security

/// アクセストークンをキーチェーンに置く (サーバーごと)。署名し直した版などでキーチェーンを使えないときは、アプリの中のファイルに置く。
enum KeychainStore {
    private static let service = "io.github.keewai704.KonomiTV.token"

    static func token(for server: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: server, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return fileTokens()[server] }
        return String(data: data, encoding: .utf8)
    }

    static func setToken(_ token: String?, for server: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: server]
        SecItemDelete(q as CFDictionary)
        guard let token else { setFileToken(nil, for: server); return }
        var add = q
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let saved = SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        setFileToken(saved ? nil : token, for: server)
    }

    private static let file = URL.applicationSupportDirectory.appending(path: "tokens.json")

    private static func fileTokens() -> [String: String] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    private static func setFileToken(_ token: String?, for server: String) {
        var tokens = fileTokens()
        guard tokens[server] != token else { return }
        tokens[server] = token
        if tokens.isEmpty { try? FileManager.default.removeItem(at: file); return }
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        // バックアップに含めない
        var url = file, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

import Foundation
import Security

struct WorkspaceConnection: Equatable {
    let url: URL
    let token: String

    var hostLabel: String { url.host ?? url.absoluteString }

    static func url(from address: String) -> URL? {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { return nil }
        parts.scheme = "https"
        parts.host = host.lowercased()
        parts.path = "/"
        if parts.port == 443 { parts.port = nil }
        return parts.url
    }

    var hasValidToken: Bool {
        (32...256).contains(token.utf8.count) && token.utf8.allSatisfy { (33...126).contains($0) }
    }

    func verify() async throws {
        let endpoint = url.appendingPathComponent("mobile-api").appendingPathComponent("events")
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 15
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw WorkspaceConnectionError.invalidResponse
        }
        if status == 401 { throw WorkspaceConnectionError.invalidToken }
        guard status == 200,
              (try? JSONDecoder().decode(Handshake.self, from: data)) != nil else {
            throw WorkspaceConnectionError.invalidResponse
        }
    }

    private struct Handshake: Decodable {
        let sequence: Int
    }
}

enum WorkspaceConnectionError: LocalizedError {
    case invalidToken, invalidResponse
    var errorDescription: String? {
        switch self {
        case .invalidToken: "令牌已失效或不正确，请重新粘贴服务器令牌。"
        case .invalidResponse: "这个地址未返回 CC Switch 工作台，请检查 HTTPS 入口。"
        }
    }
}

enum WorkspaceKeychain {
    private static func query(_ url: URL) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.ccswitch.companion.workspace",
            kSecAttrAccount as String: url.absoluteString,
        ]
    }

    static func token(for url: URL) -> String? {
        var lookup = query(url)
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        lookup[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &data) == errSecSuccess,
              let bytes = data as? Data else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    static func save(_ token: String, for url: URL) -> Bool {
        let lookup = query(url)
        let values: [String: Any] = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(lookup as CFDictionary, values as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var entry = lookup.merging(values) { _, value in value }
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(entry as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func forget(_ url: URL) -> Bool {
        let status = SecItemDelete(query(url) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

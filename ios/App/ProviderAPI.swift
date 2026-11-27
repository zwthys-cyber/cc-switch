import Foundation

enum CodingTool: String, CaseIterable, Identifiable {
    case codex, claude, gemini

    var id: String { rawValue }

    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .gemini: "Gemini CLI"
        }
    }
}

struct Provider: Codable, Identifiable {
    let id: String
    let name: String
    let isCurrent: Bool
}

@MainActor
protocol ProviderService {
    func providers(for tool: CodingTool, activating id: String?) async throws -> [Provider]
}

enum ConnectionError: LocalizedError {
    case invalidAddress, missingToken, unauthorized, unavailable, unexpectedResponse

    var errorDescription: String? {
        switch self {
        case .invalidAddress: "请输入主机的 HTTPS 地址。"
        case .missingToken: "请输入连接令牌。"
        case .unauthorized: "主机拒绝了连接令牌。"
        case .unavailable: "无法读取或切换供应商，请检查主机上的 CC Switch CLI 和配置。"
        case .unexpectedResponse: "主机返回了意外的响应。"
        }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct ProviderAPI: ProviderService {
    private let baseURL: URL
    private let token: String
    private let session: URLSession

    init(address: String, token: String) throws {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              let url = components.url else {
            throw ConnectionError.invalidAddress
        }
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty, cleanToken.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ConnectionError.missingToken
        }
        self.baseURL = url
        self.token = cleanToken
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 35
        configuration.timeoutIntervalForResource = 40
        self.session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func providers(for tool: CodingTool, activating id: String?) async throws -> [Provider] {
        let endpoint = baseURL.appendingPathComponent("v1")
            .appendingPathComponent("providers").appendingPathComponent(tool.rawValue)
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let id {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["id": id])
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ConnectionError.unexpectedResponse
        }
        switch http.statusCode {
        case 200: return try JSONDecoder().decode(ProviderList.self, from: data).providers
        case 401, 403: throw ConnectionError.unauthorized
        case 404, 502: throw ConnectionError.unavailable
        default: throw ConnectionError.unexpectedResponse
        }
    }

    private struct ProviderList: Decodable {
        let providers: [Provider]
    }
}

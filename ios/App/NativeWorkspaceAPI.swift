import Foundation

@MainActor
protocol NativeWorkspaceService: ProviderService {
    func models() async throws -> [WorkspaceModel]
    func reply(to messages: [WorkspaceMessage], model: String, append: (String) -> Void) async throws
    func sessions() async throws -> [WorkspaceSession]
    func transcript(for session: WorkspaceSession) async throws -> [WorkspaceTranscriptMessage]
    func supportsSessionContentSearch() async throws -> Bool
    func indexSessionContent() async throws
    func searchSessionContent(_ query: String) async throws -> WorkspaceSessionSearch
    func deleteSessions(_ sessions: [WorkspaceSession]) async throws -> Set<WorkspaceSession.Identity>
    func sessionContent(_ ref: WorkspaceContentRef, in session: WorkspaceSession, from offset: Int?) async throws -> WorkspaceContentPage
    func sessionImage(_ ref: WorkspaceImageRef, in session: WorkspaceSession) async throws -> Data
    func usage() async throws -> WorkspaceUsage
}

struct WorkspaceModel: Decodable, Identifiable {
    let id: String
    let name: String?

    var title: String {
        guard let name, !name.isEmpty else { return id }
        return name
    }
}

struct WorkspaceMessage: Codable, Identifiable {
    enum Role: String, Codable { case user, assistant }

    let id: UUID
    let role: Role
    var text: String

    init(role: Role, text: String) {
        id = UUID()
        self.role = role
        self.text = text
    }
}

struct WorkspaceSession: Decodable, Identifiable {
    struct Identity: Decodable, Hashable {
        let providerId: String
        let sessionId: String
        let sourcePath: String?
    }

    struct Source: Codable, Hashable {
        let providerId: String
        let sourcePath: String
    }

    let providerId: String
    let sessionId: String
    let title: String?
    let summary: String?
    let projectDir: String?
    let lastActiveAt: Int64?
    let sourcePath: String?
    var resumeCommand: String? = nil

    var id: Identity { .init(providerId: providerId, sessionId: sessionId, sourcePath: sourcePath) }
    var label: String { title ?? summary ?? sessionId }
    var source: Source? { sourcePath.map { Source(providerId: providerId, sourcePath: $0) } }

    var commandArgs: [String: String]? {
        sourcePath.map { ["providerId": providerId, "sourcePath": $0, "sessionId": sessionId] }
    }
}

struct WorkspaceSessionSearch: Decodable {
    struct Hit: Decodable {
        struct Snippet: Decodable {
            let messageIndex: Int
            let text: String
        }

        let providerId: String
        let sourcePath: String
        let snippets: [Snippet]
        var source: WorkspaceSession.Source { .init(providerId: providerId, sourcePath: sourcePath) }
    }
    struct IndexStatus: Decodable {
        let running: Bool
        let processed: Int
        let total: Int
    }
    let hits: [Hit]
    let status: IndexStatus
}

struct WorkspaceContentRef: Codable {
    let kind: String
    let offset: UInt64?
    let len: UInt32?
    let pointer: String?
    let table: String?
    let id: String?
    let column: String?
    let relPath: String?
}

struct WorkspaceContentPage: Decodable {
    let text: String
    let nextOffset: Int?
}

struct WorkspaceImageRef: Codable {
    struct Source: Codable {
        let kind: String
        let content: WorkspaceContentRef?
        let path: String?
    }
    let source: Source
    let mediaType: String
    let size: UInt32
    let alt: String?
}

struct WorkspaceTranscriptMessage: Decodable {
    struct Block: Decodable {
        let type: String
        let text: String?
        let title: String?
        let rawName: String?
        let preview: String?
        let inputPreview: String?
        let full: WorkspaceContentRef?
        let inputFull: WorkspaceContentRef?
        let image: WorkspaceImageRef?
        let images: [WorkspaceImageRef]?

        var label: String {
            if let text, !text.isEmpty { return text }
            if let title, !title.isEmpty { return title }
            if let rawName, !rawName.isEmpty { return rawName }
            if let preview, !preview.isEmpty { return preview }
            if let image { return image.alt ?? "图片" }
            return type
        }
    }

    let role: String
    let content: String?
    let blocks: [Block]?

    var text: String {
        if let blocks, !blocks.isEmpty { return blocks.map(\.label).joined(separator: "\n\n") }
        return content ?? ""
    }
}

struct WorkspaceUsage: Decodable {
    let totalRequests: Int
    let totalCost: String
    let totalInputTokens: Int
    let totalOutputTokens: Int
    var totalCacheReadTokens: Int?
    var successRate: Double?
}

enum NativeWorkspaceError: LocalizedError {
    case unauthorized, codexAccountRequired, hostBusy, invalidResponse, commandFailed, invalidChat, interrupted, authorizationExpired

    var errorDescription: String? {
        switch self {
        case .unauthorized: "连接令牌已失效，请返回连接设置。"
        case .codexAccountRequired: "请先在主机的授权中心登录 Codex 账号。"
        case .hostBusy: "主机繁忙，请稍后重试。"
        case .invalidResponse: "主机响应异常，请重试。"
        case .commandFailed: "主机未能完成操作，请重试。"
        case .invalidChat: "消息太长或会话超出限制，请缩短消息或开始新对话。"
        case .interrupted: "回复已中断，可以重试。"
        case .authorizationExpired: "设备代码已过期，请重试。"
        }
    }
}

@MainActor
final class NativeWorkspaceAPI: NativeWorkspaceService {
    private let connection: WorkspaceConnection
    private let session: URLSession

    init(connection: WorkspaceConnection, configuration: URLSessionConfiguration = .ephemeral) {
        self.connection = connection
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 95
        configuration.timeoutIntervalForResource = 185
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func disconnect() { session.invalidateAndCancel() }

    func providers(for tool: CodingTool, activating id: String?) async throws -> [Provider] {
        let args = ["app": tool.rawValue]
        if let id {
            let _: SwitchResult = try await invoke("switch_provider", args: ["app": tool.rawValue, "id": id])
        }
        async let names: [String: ProviderName] = invoke("get_providers", args: args)
        async let current: String = invoke("get_current_provider", args: args)
        let (items, active) = try await (names, current)
        return items.map { id, provider in
            Provider(id: id, name: provider.name, isCurrent: id == active)
        }.sorted {
            if $0.isCurrent != $1.isCurrent { return $0.isCurrent }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    func models() async throws -> [WorkspaceModel] {
        try await invoke("get_codex_oauth_models")
    }

    func sessions() async throws -> [WorkspaceSession] {
        try await invoke("list_sessions")
    }

    func transcript(for session: WorkspaceSession) async throws -> [WorkspaceTranscriptMessage] {
        guard let path = session.sourcePath else { throw NativeWorkspaceError.invalidResponse }
        return try await invoke("get_session_messages", args: ["providerId": session.providerId, "sourcePath": path])
    }

    func supportsSessionContentSearch() async throws -> Bool {
        struct Settings: Decodable { let sessionContentSearchEnabled: Bool? }
        let settings: Settings = try await invoke("get_settings")
        return settings.sessionContentSearchEnabled == true
    }

    func indexSessionContent() async throws {
        let _: WorkspaceSessionSearch.IndexStatus = try await invoke("sync_session_index")
    }

    func searchSessionContent(_ query: String) async throws -> WorkspaceSessionSearch {
        let request = UUID().uuidString
        return try await withTaskCancellationHandler {
            try await invoke("search_session_content", args: ["query": query, "requestId": request])
        } onCancel: {
            Task {
                let _: HostEmptyResult? = try? await self.invoke("cancel_session_content_search", args: ["requestId": request])
            }
        }
    }

    func deleteSessions(_ sessions: [WorkspaceSession]) async throws -> Set<WorkspaceSession.Identity> {
        struct Outcome: Decodable {
            let providerId: String
            let sessionId: String
            let sourcePath: String
            let success: Bool
        }
        let items = sessions.compactMap(\.commandArgs)
        guard !items.isEmpty else { return [] }
        let results: [Outcome] = try await invoke("delete_sessions", args: ["items": items])
        return Set(results.filter(\.success).map {
            .init(providerId: $0.providerId, sessionId: $0.sessionId, sourcePath: $0.sourcePath)
        })
    }

    func sessionContent(_ ref: WorkspaceContentRef, in session: WorkspaceSession, from offset: Int?) async throws -> WorkspaceContentPage {
        guard var args: [String: Any] = session.commandArgs else { throw NativeWorkspaceError.invalidResponse }
        args["contentRef"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ref))
        args["offset"] = offset
        args["limit"] = 32768
        return try await invoke("get_session_block_content", args: args)
    }

    func sessionImage(_ ref: WorkspaceImageRef, in session: WorkspaceSession) async throws -> Data {
        guard var args: [String: Any] = session.commandArgs else { throw NativeWorkspaceError.invalidResponse }
        args["image"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ref))
        let bytes: [UInt8] = try await invoke("get_session_image", args: args)
        return Data(bytes)
    }

    func usage() async throws -> WorkspaceUsage {
        try await invoke("get_usage_summary")
    }

    func reply(to messages: [WorkspaceMessage], model: String, append: (String) -> Void) async throws {
        struct ChatRequest: Encodable {
            struct Message: Encodable {
                let role: WorkspaceMessage.Role
                let text: String
            }

            let model: String
            let messages: [Message]
        }
        let body = ChatRequest(model: model, messages: messages.map { .init(role: $0.role, text: $0.text) })
        var request = try makeRequest("chat", body: JSONEncoder().encode(body))
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (stream, response) = try await session.bytes(for: request)
        guard let exchange = response as? HTTPURLResponse else { throw NativeWorkspaceError.invalidResponse }
        switch exchange.statusCode {
        case 400: throw NativeWorkspaceError.invalidChat
        case 412: throw NativeWorkspaceError.codexAccountRequired
        default: try check(response)
        }

        var event = ""
        var data = ""
        var pending = [UInt8]()
        for try await byte in stream {
            guard byte == 10 else {
                pending.append(byte)
                if pending.count > 512 * 1024 { throw NativeWorkspaceError.invalidResponse }
                continue
            }
            try Task.checkCancellation()
            if pending.last == 13 { pending.removeLast() }
            let line = String(decoding: pending, as: UTF8.self)
            pending.removeAll(keepingCapacity: true)
            if line.isEmpty {
                switch event {
                case "delta":
                    append(try JSONDecoder().decode(String.self, from: Data(data.utf8)))
                case "done": return
                case "error": throw NativeWorkspaceError.interrupted
                default: break
                }
                event = ""
                data = ""
            } else if line.hasPrefix("event:") {
                event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                let value = line.dropFirst(5)
                if !data.isEmpty { data += "\n" }
                data += value.first == " " ? String(value.dropFirst()) : String(value)
            }
        }
        throw NativeWorkspaceError.interrupted
    }

    func invoke<Value: Decodable>(_ command: String, args: [String: Any] = [:]) async throws -> Value {
        let data = try await invokeData(command, args: args)
        return try JSONDecoder().decode(Reply<Value>.self, from: data).value
    }

    func checkMCPServer(_ id: String) async throws -> WorkspaceMCPStatus {
        struct Batch: Decodable {
            let value: String
            let background: [String: UInt32]
        }
        struct Result: Decodable {
            struct Check: Decodable {
                let serverId: String
                let status: WorkspaceMCPStatus
            }
            let message: Check
        }
        let clientChannel = UInt32.random(in: 1...UInt32.max)
        let start = try await invokeData("start_mcp_connectivity_checks", args: [
            "serverIds": [id], "onResult": "__CHANNEL__:\(clientChannel)",
        ])
        let batch = try JSONDecoder().decode(Batch.self, from: start)
        defer {
            Task {
                let _: HostEmptyResult? = try? await self.invoke("cancel_mcp_connectivity_checks", args: ["batchId": batch.value])
            }
        }
        guard let channel = batch.background[String(clientChannel)] else { throw NativeWorkspaceError.invalidResponse }
        var request = try makeRequest("channels/\(channel)")
        request.timeoutInterval = 8
        let deadline = ContinuousClock.now + .seconds(75)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let (data, response) = try await session.data(for: request)
            try check(response)
            let results = try JSONDecoder().decode([Result].self, from: data)
            if let matching = results.first(where: { $0.message.serverId == id }) {
                return matching.message.status
            }
            try await Task.sleep(for: .milliseconds(750))
        }
        throw URLError(.timedOut)
    }

    func providerRecord(_ id: String, app: String) async throws -> [String: Any] {
        try await record(id, in: "get_providers", args: ["app": app])
    }

    func containsProvider(_ id: String, app: String) async throws -> Bool {
        let providers: [String: ProviderName] = try await invoke("get_providers", args: ["app": app])
        return providers[id] != nil
    }

    func record(_ id: String, in command: String, args: [String: Any] = [:]) async throws -> [String: Any] {
        let data = try await invokeData(command, args: args)
        guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = reply["value"] as? [String: Any],
              let record = records[id] as? [String: Any] else {
            throw NativeWorkspaceError.invalidResponse
        }
        return record
    }

    private func invokeData(_ command: String, args: [String: Any]) async throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: ["command": command, "args": args])
        let request = try makeRequest("invoke", body: body)
        let (data, response) = try await session.data(for: request)
        try check(response)
        return data
    }

    func exportBackup() async throws -> Data {
        let request = try makeRequest("files/config")
        let (data, response) = try await session.data(for: request)
        try check(response)
        guard (response as? HTTPURLResponse)?.mimeType == "application/octet-stream" else {
            throw NativeWorkspaceError.invalidResponse
        }
        return data
    }

    func importBackup(_ data: Data) async throws {
        let request = try makeRequest("files/sql", body: data, contentType: "application/octet-stream")
        let (reply, response) = try await session.data(for: request)
        try check(response)
        guard try JSONDecoder().decode(Reply<BackupResult>.self, from: reply).value.success else {
            throw NativeWorkspaceError.commandFailed
        }
    }

    func importSkills(_ data: Data, app: String) async throws -> SkillImportResult {
        var request = try makeRequest("files/zip", body: data, contentType: "application/zip")
        guard let endpoint = request.url, var url = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw NativeWorkspaceError.invalidResponse
        }
        url.queryItems = [URLQueryItem(name: "app", value: app)]
        request.url = url.url
        let (reply, response) = try await session.data(for: request)
        try check(response)
        return try JSONDecoder().decode(Reply<SkillImportResult>.self, from: reply).value
    }

    private func makeRequest(_ path: String, body: Data? = nil, contentType: String = "application/json") throws -> URLRequest {
        guard connection.hasValidToken else { throw NativeWorkspaceError.unauthorized }
        let endpoint = connection.url.appendingPathComponent("mobile-api").appendingPathComponent(path)
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    private func check(_ response: URLResponse) throws {
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return
        case 401, 403: throw NativeWorkspaceError.unauthorized
        case 422: throw NativeWorkspaceError.commandFailed
        case 429: throw NativeWorkspaceError.hostBusy
        default: throw NativeWorkspaceError.invalidResponse
        }
    }

    private struct Reply<Value: Decodable>: Decodable { let value: Value }
    private struct ProviderName: Decodable { let name: String }
    private struct SwitchResult: Decodable {}
    private struct BackupResult: Decodable { let success: Bool }
}

enum WorkspaceMCPStatus: String, Decodable {
    case connected, authRequired, failed
}

struct SkillImportResult: Decodable {
    struct Item: Decodable { let name: String }
    struct Skipped: Decodable { let directory: String }

    let installed: [Item]
    let skipped: [Skipped]
}

func readWorkspaceImport(_ url: URL) throws -> Data? {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    let limit = 8 * 1024 * 1024
    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard size > 0, size <= limit else { return nil }
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    return !data.isEmpty && data.count <= limit ? data : nil
}

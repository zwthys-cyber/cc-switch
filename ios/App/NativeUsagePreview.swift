#if DEBUG
import SwiftUI

@MainActor
struct NativeUsagePreview: View {
    let service: any NativeWorkspaceService
    private let api: NativeWorkspaceAPI

    init(service: any NativeWorkspaceService) {
        self.service = service
        api = nativeFixtureAPI(host: "usage.example.test")
    }

    var body: some View {
        NavigationStack { NativeUsageScreen(service: service, api: api) }
    }
}

@MainActor
func nativeFixtureAPI(host: String) -> NativeWorkspaceAPI {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [WorkspaceFixtureProtocol.self]
    return NativeWorkspaceAPI(connection: .init(
        url: URL(string: "https://" + host)!,
        token: String(repeating: "a", count: 32)
    ), configuration: configuration)
}

private final class WorkspaceFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        ["usage.example.test", "skills.example.test"].contains(request.url?.host ?? "")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client,
              let body = readBody(), let params = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let command = params["command"] as? String,
              let result = fixture(for: command, args: params["args"] as? [String: Any] ?? [:]),
              let data = try? JSONSerialization.data(withJSONObject: ["value": result]),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: data)
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func readBody() -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while true {
            let count = stream.read(&buffer, maxLength: bufferSize)
            if count < 0 { return nil }
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    private func fixture(for command: String, args: [String: Any]) -> Any? {
        switch command {
        case "get_usage_summary":
            return ["totalRequests": 12, "totalCost": "0.42", "totalInputTokens": 75, "totalOutputTokens": 42,
                    "totalCacheReadTokens": 25, "successRate": 100] as [String: Any]
        case "get_usage_trends":
            return [["date": "2026-11-20", "requestCount": 5, "totalCost": "0.14", "totalTokens": 80],
                    ["date": "2026-11-21", "requestCount": 7, "totalCost": "0.28", "totalTokens": 62]] as [[String: Any]]
        case "get_provider_stats":
            return [["providerId": "fixture", "appType": "codex", "providerName": "Usage Fixture",
                     "requestCount": 12, "totalCost": "0.42", "totalTokens": 142]] as [[String: Any]]
        case "get_request_logs":
            let entry: [String: Any] = [
                "requestId": "fixture-request", "providerName": "Usage Fixture", "appType": "codex",
                "model": "fixture-model", "inputTokens": 15, "outputTokens": 6, "cacheReadTokens": 5,
                "totalCostUsd": "0.04", "latencyMs": 250, "firstTokenMs": 25,
                "statusCode": 202, "createdAt": 1_795_218_000, "dataSource": "proxy",
            ]
            return ["data": [entry], "total": 1] as [String: Any]
        case "get_skill_repos":
            return [["host": "github.com", "owner": "sample", "name": "native-skills",
                     "branch": "main", "enabled": true]] as [[String: Any]]
        case "discover_repo_skills":
            guard args["owner"] as? String == "sample", args["name"] as? String == "native-skills" else { return nil }
            let skill = [
                "key": "sample/native-skills:fixture",
                "name": "Fixture Skill",
                "description": "A skill for the native UI fixture.",
                "directory": "fixture",
                "repoHost": "github.com",
                "repoOwner": "sample",
                "repoName": "native-skills",
                "repoBranch": "main",
            ]
            return ["skills": [skill], "failures": []] as [String: Any]
        case "get_installed_skills":
            return [] as [[String: String]]
        case "install_skill_unified":
            guard args["currentApp"] as? String == "codex",
                  let skill = args["skill"] as? [String: String],
                  skill["key"] == "sample/native-skills:fixture",
                  skill["repoOwner"] == "sample", skill["directory"] == "fixture" else { return nil }
            return ["id": "sample/native-skills:fixture", "name": "Fixture Skill"]
        default:
            return nil
        }
    }
}
#endif

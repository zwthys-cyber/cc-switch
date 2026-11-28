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
    private static let pricingLock = NSLock()
    private static var autoScan = false
    private static var pricingConfig: [String: Any] = [
        "autoSyncEnabled": true, "includeCommonModels": true,
        "selectedModelKeys": [String](), "excludedCommonModelKeys": [String](),
    ]

    override class func canInit(with request: URLRequest) -> Bool {
        ["usage.example.test", "skills.example.test", "routing.example.test"].contains(request.url?.host ?? "")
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
        case "get_settings":
            Self.pricingLock.lock()
            defer { Self.pricingLock.unlock() }
            return ["sessionAutoSyncEnabled": Self.autoScan]
        case "set_session_auto_sync_enabled":
            guard let enabled = args["enabled"] as? Bool else { return nil }
            Self.pricingLock.lock()
            defer { Self.pricingLock.unlock() }
            Self.autoScan = enabled
            return NSNull()
        case "get_session_usage_last_sync":
            return NSNull()
        case "sync_session_usage":
            return ["imported": 4, "errors": [String]()] as [String: Any]
        case "fetch_exchange_rates":
            return ["rates": ["CNY": 8.0], "fetchedAt": 1_795_218_000_000, "source": "floatrates.com"] as [String: Any]
        case "get_usage_summary":
            return ["totalRequests": 12, "totalCost": "0.42", "totalInputTokens": 75, "totalOutputTokens": 42,
                    "totalCacheReadTokens": 25, "successRate": 100] as [String: Any]
        case "get_usage_first_date":
            return "2000-01-01"
        case "get_usage_trends":
            if let start = args["startDate"] as? Double, let end = args["endDate"] as? Double,
               end - start > 31 * 24 * 60 * 60 {
                let calendar = Calendar(identifier: .gregorian)
                let from = Date(timeIntervalSince1970: start)
                guard let month = calendar.date(byAdding: .day, value: 2, to: from) else { return nil }
                let key = DateFormatter()
                key.calendar = calendar
                key.locale = Locale(identifier: "en_US_POSIX")
                key.timeZone = calendar.timeZone
                key.dateFormat = "yyyy-MM-dd"
                return [[
                    "date": key.string(from: month), "requestCount": 11, "totalCost": "0.50",
                    "totalTokens": 150, "totalInputTokens": 60,
                    "totalCacheCreationTokens": 5, "totalCacheReadTokens": 35,
                ]] as [[String: Any]]
            }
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
        case "get_app_mode":
            guard args["appType"] as? String == "claude" else { return nil }
            return ["mode": "stack", "routeProviderId": "fixture-primary", "directProviderId": "fixture-primary"]
        case "get_providers":
            guard args["app"] as? String == "claude" else { return nil }
            return [
                "fixture-primary": ["id": "fixture-primary", "name": "Primary Fixture"],
                "fixture-backup": ["id": "fixture-backup", "name": "Backup Fixture"],
            ]
        case "get_proxy_stack":
            let members: [[String: Any]] = [
                ["providerId": "fixture-primary", "modelIds": ["fixture-default-model"], "route": true],
                ["providerId": "fixture-backup", "modelIds": ["fixture-backup-model"], "route": false],
            ]
            return ["active": true, "members": members] as [String: Any]
        case "get_auto_failover_enabled":
            return false
        case "get_failover_queue":
            return [] as [[String: Any]]
        case "get_model_pricing":
            return [[
                "modelId": "fixture-pricing", "displayName": "Fixture Pricing",
                "inputCostPerMillion": "0.125", "outputCostPerMillion": "0.25",
                "cacheReadCostPerMillion": "0.01", "cacheCreationCostPerMillion": "0.05",
            ]]
        case "get_models_dev_sync_config":
            Self.pricingLock.lock()
            defer { Self.pricingLock.unlock() }
            return ["config": Self.pricingConfig]
        case "get_models_dev_pricing_catalog":
            return [[
                "key": "fixture/extra-model", "providerName": "Fixture",
                "displayName": "Extra Fixture Model", "common": false,
                "inputCostPerMillion": "1", "outputCostPerMillion": "2",
            ] as [String: Any]]
        case "save_models_dev_sync_config":
            guard let config = args["config"] as? [String: Any],
                  config["selectedModelKeys"] as? [String] == ["fixture/extra-model"],
                  config["includeCommonModels"] as? Bool == true else { return nil }
            Self.pricingLock.lock()
            defer { Self.pricingLock.unlock() }
            Self.pricingConfig = config
            return NSNull()
        case "sync_models_dev_pricing":
            Self.pricingLock.lock()
            defer { Self.pricingLock.unlock() }
            guard Self.pricingConfig["selectedModelKeys"] as? [String] == ["fixture/extra-model"] else { return nil }
            Self.pricingConfig["lastSyncAt"] = 1_795_218_000_000
            return ["imported": 1, "changed": 1]
        case "update_model_pricing":
            guard args["modelId"] as? String == "fixture-pricing",
                  (args["displayName"] as? String)?.contains("Revised") == true,
                  args["inputCost"] as? String == "0.125",
                  args["outputCost"] as? String == "0.25" else { return nil }
            return NSNull()
        default:
            return nil
        }
    }
}

@MainActor
struct NativeRoutingPreview: View {
    private let api = nativeFixtureAPI(host: "routing.example.test")

    var body: some View {
        NavigationStack {
            List {
                NavigationLink("路由与聚合") { WorkspaceRouting(api: api, tool: .claude, onChanged: {}) }
                NavigationLink("模型定价") { WorkspaceModelPricing(api: api) }
            }
            .navigationTitle("主机管理")
        }
    }
}
#endif

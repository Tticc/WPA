import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct AgentCatalogModel: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let levels: [String]?

    static func parse(_ data: Data) throws -> [Self] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["data"] as? [Any] else { throw CatalogError.invalidList }
        var seen = Set<String>()
        var result = [Self]()
        for case let item as [String: Any] in rows {
            guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty, id.utf8.count <= 512, seen.insert(id).inserted else { continue }
            let effort = item["effort"] as? [String: Any]
            let levels = effort?["supported_levels"] as? [String]
            result.append(Self(id: id, levels: levels?.filter(AgentEffort.knownLevels.contains)))
            if result.count == 2000 { break }
        }
        guard !result.isEmpty else { throw CatalogError.invalidList }
        return result.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}

enum CatalogError: LocalizedError {
    case invalidList, missingKey, http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidList: return "未获取到模型，请检查接口或手动输入。"
        case .missingKey: return "请先填写 API Key。"
        case .http(let code): return "获取模型失败（HTTP \(code)），可手动输入。"
        }
    }
}

extension AgentConfig {
    func modelsURL() throws -> URL {
        let chat = try resolvedChatCompletionsURL()
        return chat.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("models")
    }

    func loadModels(key: String) async throws -> [AgentCatalogModel] {
        var request = URLRequest(url: try modelsURL(), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !preset.requiresAPIKey || !token.isEmpty else { throw CatalogError.missingKey }
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CatalogError.invalidList }
        guard (200...299).contains(http.statusCode) else { throw CatalogError.http(http.statusCode) }
        return try AgentCatalogModel.parse(data)
    }
}

import Foundation

/// Loads the owner's Feishu identity (`self_id`, `self_name`, `self_aliases`, `owner_context`) from `config.local.json`.
public enum OwnerProfileLoader {
    private struct RawFeishuConfig: Decodable {
        let self_id: String?
        let self_name: String?
        let self_aliases: [String]?
        let owner_context: String?
    }

    public static func load(from path: String, contextOverride: String = "") -> OwnerProfile {
        let url = URL(fileURLWithPath: path)
        var profile = OwnerProfile()
        if let data = try? Data(contentsOf: url),
           let raw = try? JSONDecoder().decode(RawFeishuConfig.self, from: data) {
            profile.selfId = raw.self_id ?? ""
            profile.selfName = raw.self_name ?? ""
            profile.selfAliases = raw.self_aliases ?? []
            profile.ownerContext = raw.owner_context ?? ""
        }
        let overrideTrimmed = contextOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !overrideTrimmed.isEmpty {
            profile.ownerContext = overrideTrimmed
        }
        return profile
    }
}

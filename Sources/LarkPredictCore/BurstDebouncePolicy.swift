import Foundation

/// Adaptive burst-debounce policy (`ENG-002`):
/// - Chat switches trigger immediately (`0ms`) so cached suggestions appear without delay.
/// - P2P chats and explicit `@owner` / `@All` mentions stay responsive (`200ms`, or `550ms` when a request is already in flight).
/// - Active group/thread non-mention updates wait `1200ms` (or `1500ms` in flight) so rapid bursts settle before invoking the LLM.
public enum BurstDebouncePolicy {
    public static let p2pIdleDelayMs: Int = 200
    public static let p2pInFlightDelayMs: Int = 550
    public static let groupBurstIdleDelayMs: Int = 1200
    public static let groupBurstInFlightDelayMs: Int = 1500

    public static func delayMilliseconds(
        isChatSwitch: Bool,
        chatType: String,
        isOwnerMentioned: Bool,
        isPredictionInFlight: Bool
    ) -> Int {
        if isChatSwitch {
            return 0
        }
        let isCasualP2P = FeishuReactionCatalog.isCasualChatType(chatType)
        if isCasualP2P || isOwnerMentioned {
            return isPredictionInFlight ? p2pInFlightDelayMs : p2pIdleDelayMs
        }
        return isPredictionInFlight ? groupBurstInFlightDelayMs : groupBurstIdleDelayMs
    }

    /// Lightweight client-side check for `@owner` or `@所有人`/`@All` on visible message lines
    /// so explicit mentions in groups can use the fast debounce path before API enrichment completes.
    public static func detectOwnerMention(in visibleMessages: [String], owner: OwnerProfile) -> Bool {
        let tail = visibleMessages.suffix(2)
        guard !tail.isEmpty else { return false }

        var mentionTokens: [String] = ["@所有人", "@all"]
        let cleanSelf = owner.selfName.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanSelf.count >= 2 {
            mentionTokens.append("@" + cleanSelf.lowercased())
        }
        for alias in owner.selfAliases {
            let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2 {
                mentionTokens.append("@" + trimmed.lowercased())
            }
        }

        for rawLine in tail {
            let lower = rawLine.lowercased()
            for token in mentionTokens {
                if lower.contains(token) {
                    return true
                }
            }
        }
        return false
    }
}

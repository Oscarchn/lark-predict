import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum ReplyOutcome: String, Codable, Equatable, Sendable, CaseIterable {
    case pending
    case selectedUnverified
    case superseded
    /// The user's reply could never be looked up, so nothing is known about it. Excluded from every rate.
    case unverifiable
    case exactHit
    case editedHit
    case shortMiss
    case explicitDismiss
    case silentIgnore
    case assistedSeed
    case longFormOutOfScope
    case nonTextOutOfScope
    case selectedThenAbandoned
    case reconcileMismatch
    case reactionHit
    case reactionUndone
    case reactionMissedOpportunity
    case reactionWrongEmoji

    public var isReconciled: Bool { self != .pending }

    public var isShortReplyInScope: Bool {
        switch self {
        case .exactHit, .editedHit, .shortMiss:
            return true
        case .pending, .selectedUnverified, .superseded, .unverifiable, .explicitDismiss, .silentIgnore, .assistedSeed, .longFormOutOfScope,
             .nonTextOutOfScope, .selectedThenAbandoned, .reconcileMismatch,
             .reactionHit, .reactionUndone, .reactionMissedOpportunity, .reactionWrongEmoji:
            return false
        }
    }

    public var isLongFormBucket: Bool {
        self == .assistedSeed || self == .longFormOutOfScope
    }
}

public enum ReplyScopeClassifier {
    /// Detects pure non-text placeholders (`[Sticker]`, `[Image]`, `![Image](...)`, `[File]`, etc.) so they never pollute short-text hit/miss rates.
    public static func isNonTextPlaceholder(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        let exactPlaceholders: Set<String> = [
            "[sticker]", "[image]", "[file]", "[audio]", "[video]", "[media]",
            "[表情]", "[图片]", "[文件]", "[语音]", "[视频]", "[动画表情]",
        ]
        if exactPlaceholders.contains(lower) {
            return true
        }
        // Pure markdown image placeholder like `![Image](img_v3_...)` with no accompanying words
        if lower.hasPrefix("![image](") && lower.hasSuffix(")") && !lower.contains(" ") {
            return true
        }
        // Multiple bracketed placeholders only (e.g. `[Sticker] [Sticker]`)
        let stripped = lower.replacingOccurrences(
            of: #"\[(?:sticker|image|file|audio|video|media|表情|图片|文件|语音|视频|动画表情)\]"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty
    }

    /// Isolates multi-line / link-heavy / >40-char "小作文" replies from short-pill precision metrics.
    public static func isLongForm(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        if trimmed.count > 40 { return true }
        if trimmed.contains("\n") || trimmed.contains("\r") { return true }
        let lower = trimmed.lowercased()
        if lower.contains("http://") || lower.contains("https://") { return true }
        return false
    }

    public static func normalizeForSimilarity(_ text: String) -> String {
        let disallowed = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
        let scalars = text.lowercased().unicodeScalars.filter { !disallowed.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Character bigram Dice similarity in [0, 1], suited for both Chinese and English short messages.
    public static func textSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let a = Array(normalizeForSimilarity(lhs))
        let b = Array(normalizeForSimilarity(rhs))
        if a.isEmpty && b.isEmpty { return 1.0 }
        if a.isEmpty || b.isEmpty { return 0.0 }
        if a == b { return 1.0 }
        if a.count < 2 || b.count < 2 {
            let setA = Set(a)
            let setB = Set(b)
            let inter = setA.intersection(setB).count
            return Double(2 * inter) / Double(setA.count + setB.count)
        }

        var countsA: [String: Int] = [:]
        for i in 0..<(a.count - 1) {
            let bg = String([a[i], a[i + 1]])
            countsA[bg, default: 0] += 1
        }
        var countsB: [String: Int] = [:]
        for i in 0..<(b.count - 1) {
            let bg = String([b[i], b[i + 1]])
            countsB[bg, default: 0] += 1
        }

        var intersection = 0
        for (bg, countA) in countsA {
            if let countB = countsB[bg] {
                intersection += min(countA, countB)
            }
        }
        let total = (a.count - 1) + (b.count - 1)
        return total > 0 ? Double(2 * intersection) / Double(total) : 0.0
    }

    public static func classifyOutcome(
        chosenPillIndex: Int?,
        chosenText: String?,
        shiftUsed: Bool,
        pills: [String],
        actualSentText: String?,
        explicitDismissed: Bool,
        shownReactions: [String] = [],
        chosenReactionEmoji: String? = nil,
        reactionUndone: Bool = false,
        actualUserReactions: [String] = [],
        semanticGrade: SemanticGradeResult? = nil
    ) -> (outcome: ReplyOutcome, bestSimilarity: Double, actualIsLongForm: Bool) {
        let cleanActual = actualSentText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normShown = shownReactions.compactMap { normalizeObservedReaction($0) }
        let normActualReactions = actualUserReactions.compactMap { normalizeObservedReaction($0) }
        let normChosenReaction = chosenReactionEmoji.flatMap { normalizeObservedReaction($0) }

        if let normChosen = normChosenReaction, !reactionUndone, chosenPillIndex == nil {
            if !normActualReactions.isEmpty && !normActualReactions.contains(normChosen) {
                return (.reactionWrongEmoji, 0.2, false)
            }
            return (.reactionHit, 1.0, false)
        }

        if reactionUndone && cleanActual.isEmpty && chosenPillIndex == nil && !shiftUsed {
            if !normActualReactions.isEmpty {
                return (.reactionWrongEmoji, 0.25, false)
            }
            return (.reactionUndone, 0.0, false)
        }

        if cleanActual.isEmpty {
            if shiftUsed {
                return (.exactHit, 1.0, false)
            }
            if chosenPillIndex != nil {
                return (.selectedUnverified, 0, false)
            }
            if !normActualReactions.isEmpty {
                if normShown.isEmpty {
                    return (.reactionMissedOpportunity, 0.0, false)
                }
                if normShown.contains(where: { normActualReactions.contains($0) }) {
                    return (.reactionHit, 0.85, false)
                }
                return (.reactionWrongEmoji, 0.25, false)
            }
            if explicitDismissed {
                return (.explicitDismiss, 0.0, false)
            }
            return (.silentIgnore, 0.0, false)
        }

        // Deterministic ENG-001 isolation: pure [Sticker] / [Image] replies never pollute short-text hit/miss.
        if isNonTextPlaceholder(cleanActual) {
            if chosenPillIndex != nil {
                return (.selectedThenAbandoned, 0.0, false)
            }
            return (.nonTextOutOfScope, 0.0, false)
        }

        let longForm = isLongForm(cleanActual)
        var candidates = pills
        if let chosenText, !chosenText.isEmpty {
            candidates.append(chosenText)
        }
        let bestDice = candidates.map { textSimilarity(cleanActual, $0) }.max() ?? 0.0

        if let grade = semanticGrade {
            if grade.category == .nonTextSticker && grade.noiseOrMismatchProbability >= 0.65 {
                return (chosenPillIndex != nil ? .selectedThenAbandoned : .nonTextOutOfScope, 0.0, false)
            }
            if grade.category == .reconcileMismatch && grade.noiseOrMismatchProbability >= 0.55 && grade.semanticScore < 1.0 {
                return (.reconcileMismatch, min(bestDice, max(0.0, grade.semanticScore / 3.0)), longForm)
            }
        }

        if longForm {
            if chosenPillIndex != nil {
                return (.assistedSeed, bestDice, true)
            }
            return (.longFormOutOfScope, bestDice, true)
        }

        if let grade = semanticGrade {
            let semNorm = min(1.0, max(0.0, grade.semanticScore / 3.0))
            if chosenPillIndex != nil {
                let chosenDice = chosenText.map { textSimilarity(cleanActual, $0) } ?? bestDice
                if chosenDice >= 0.88 || grade.semanticScore >= 2.65 {
                    return (.exactHit, max(chosenDice, semNorm), false)
                }
                // Catch opposite-decision / abandoned-pill flips instead of inflating editedHit.
                if grade.semanticScore < 0.90 && bestDice < 0.35 {
                    return (.shortMiss, min(bestDice, semNorm), false)
                }
                return (.editedHit, max(chosenDice, max(bestDice, semNorm)), false)
            }

            if bestDice >= 0.88 || grade.semanticScore >= 2.65 {
                return (.exactHit, max(bestDice, semNorm), false)
            }
            if bestDice >= 0.55 || grade.semanticScore >= 1.95 {
                return (.editedHit, max(bestDice, semNorm), false)
            }
            return (.shortMiss, max(bestDice, semNorm), false)
        }

        if chosenPillIndex != nil {
            let chosenSim = chosenText.map { textSimilarity(cleanActual, $0) } ?? bestDice
            if chosenSim >= 0.88 {
                return (.exactHit, chosenSim, false)
            }
            if chosenSim < 0.35 { return (.shortMiss, chosenSim, false) }
            return (.editedHit, max(chosenSim, bestDice), false)
        }

        if bestDice >= 0.55 {
            return (.editedHit, bestDice, false)
        }
        return (.shortMiss, bestDice, false)
    }

    public static func sanitizeSnippet(_ text: String, maxChars: Int = 160) -> String {
        var cleaned = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count > maxChars {
            cleaned = String(cleaned.prefix(maxChars - 1)) + "…"
        }
        return cleaned
    }

    public static func normalizeObservedReaction(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let known = FeishuReactionCatalog.normalize(trimmed) {
            return known
        }
        return String(trimmed.prefix(32))
    }
}

public struct PredictionTelemetryRecord: Codable, Equatable, Sendable {
    public let eventId: String
    public let shownAt: Date
    public let policyVersion: Int
    public let chatId: String
    public let chatName: String
    public let chatType: String
    public let triggerSource: String
    public let lastIncomingMsgId: String
    public let incomingSnippet: String
    public let pills: [String]
    public let latencyMs: Int
    public let modelName: String
    public let chosenIndex: Int?
    public let chosenText: String?
    public let shiftUsed: Bool
    public let explicitDismissed: Bool
    public let actualSentText: String?
    public let actualSentIsLongForm: Bool
    public let similarity: Double?
    public let outcome: ReplyOutcome
    public let reconciledAt: Date?
}

public struct PendingReconciliationItem: Equatable, Sendable {
    public let eventId: String
    public let shownAt: Date
    public let lastShownAt: Date
    public let chosenAt: Date?
    public private(set) var chatId: String
    public let chatName: String
    public let chatType: String
    public let lastIncomingMsgId: String
    public let incomingSnippet: String
    public let chosenIndex: Int?
    public let chosenText: String?
    public let shiftUsed: Bool
    public let explicitDismissed: Bool
    public let pills: [String]
    public let shownReactions: [String]
    public let chosenReactionEmoji: String?
    public let reactionUndone: Bool
    public let threadId: String?

    public init(
        eventId: String,
        shownAt: Date,
        chatId: String,
        chatName: String,
        chatType: String,
        lastIncomingMsgId: String,
        incomingSnippet: String,
        chosenIndex: Int?,
        chosenText: String?,
        shiftUsed: Bool,
        explicitDismissed: Bool,
        pills: [String],
        shownReactions: [String],
        chosenReactionEmoji: String?,
        reactionUndone: Bool,
        threadId: String? = nil,
        lastShownAt: Date? = nil,
        chosenAt: Date? = nil
    ) {
        self.eventId = eventId
        self.shownAt = shownAt
        self.lastShownAt = lastShownAt ?? shownAt
        self.chosenAt = chosenAt
        self.chatId = chatId
        self.chatName = chatName
        self.chatType = chatType
        self.lastIncomingMsgId = lastIncomingMsgId
        self.incomingSnippet = incomingSnippet
        self.chosenIndex = chosenIndex
        self.chosenText = chosenText
        self.shiftUsed = shiftUsed
        self.explicitDismissed = explicitDismissed
        self.pills = pills
        self.shownReactions = shownReactions
        self.chosenReactionEmoji = chosenReactionEmoji
        self.reactionUndone = reactionUndone
        self.threadId = threadId
    }

    func inChat(_ id: String) -> Self {
        var copy = self
        copy.chatId = id
        return copy
    }
}

public struct ChatTelemetryStat: Codable, Equatable, Sendable, Identifiable {
    public var id: String { chatId.isEmpty ? chatName : chatId }
    public let chatId: String
    public let chatName: String
    public let chatType: String
    public let totalShown: Int
    public let exactHits: Int
    public let editedHits: Int
    public let shortMisses: Int
    public let explicitDismisses: Int
    public let assistedSeeds: Int
    public let longFormOutOfScope: Int

    public var inScopeReplyCount: Int { exactHits + editedHits + shortMisses }
    public var shortHitRate: Double {
        guard inScopeReplyCount > 0 else { return 0 }
        return Double(exactHits + editedHits) / Double(inScopeReplyCount)
    }
}

public struct MissDiagnosticSample: Codable, Equatable, Sendable {
    public let policyVersion: Int?
    public let chatName: String
    public let chatType: String
    public let incomingSnippet: String
    public let predictedPills: [String]
    public let actualShortReply: String
    public let similarity: Double
    public let semanticScore: Double?
    public let semanticCategory: String?

    public init(
        policyVersion: Int? = nil,
        chatName: String,
        chatType: String,
        incomingSnippet: String,
        predictedPills: [String],
        actualShortReply: String,
        similarity: Double,
        semanticScore: Double? = nil,
        semanticCategory: String? = nil
    ) {
        self.policyVersion = policyVersion
        self.chatName = chatName
        self.chatType = chatType
        self.incomingSnippet = incomingSnippet
        self.predictedPills = predictedPills
        self.actualShortReply = actualShortReply
        self.similarity = similarity
        self.semanticScore = semanticScore
        self.semanticCategory = semanticCategory
    }
}

public struct EditedHitDiagnosticSample: Codable, Equatable, Sendable {
    public var policyVersion: Int?
    public let chatName: String
    public let chosenPill: String
    public let actualReply: String
    public let similarity: Double
}

public struct ReactionMissDiagnosticSample: Codable, Equatable, Sendable {
    public var policyVersion: Int?
    public let chatId: String
    public let chatName: String
    public let chatType: String
    public let incomingSnippet: String
    public let shownReactions: [String]
    public let actualUserReactions: [String]
    public let outcomeKind: String
}

public struct PolicyRegressionWarning: Codable, Equatable, Sendable {
    public let currentVersion: Int
    public let previousVersion: Int
    public let currentHitRate: Double
    public let previousHitRate: Double
    public let currentSamples: Int
    public let previousSamples: Int
    public let message: String
}

public struct TelemetrySummary: Codable, Equatable, Sendable {
    public let versionScoreboard: [VersionScore]
    public var impressions: Int { versionScoreboard.reduce(0) { $0 + $1.impressions } }
    public var noReplyRate: Double { Double(silentIgnores + explicitDismisses) / Double(max(1, impressions)) }
    public let totalShown: Int
    public let reconciledTotal: Int
    public let pendingCount: Int
    public let exactHits: Int
    public let editedHits: Int
    public let shortMisses: Int
    public let explicitDismisses: Int
    public let silentIgnores: Int
    public let assistedSeeds: Int
    public let longFormOutOfScope: Int
    public let nonTextOutOfScopeCount: Int
    public let selectedThenAbandonedCount: Int
    public let reconcileMismatchCount: Int
    public let semanticMissBreakdown: [String: Int]
    public let inScopeReplyCount: Int
    public let shortReplyHitRate: Double
    public let explicitDismissRate: Double
    public let pillAdoptionRate: Double
    public let longFormRatio: Double
    public let reactionShownCount: Int
    public let reactionHits: Int
    public let reactionUndoneCount: Int
    public let reactionMissedOpportunities: Int
    public let reactionWrongEmojis: Int
    public let reactionAdoptionRate: Double
    public let userEmojiHistogram: [String: Int]
    public let topReactionMisses: [ReactionMissDiagnosticSample]
    public let avgLatencyMs: Int
    public let avgContextMs: Int
    public let avgVisualMs: Int
    public let avgLlmMs: Int
    public let avgReactionMs: Int
    public let newReconciledSinceLastEvolution: Int
    public let perChatStats: [ChatTelemetryStat]
    public let topShortMisses: [MissDiagnosticSample]
    public let topEditedHits: [EditedHitDiagnosticSample]
    public let regressionWarning: PolicyRegressionWarning?

    public init(
        totalShown: Int,
        reconciledTotal: Int,
        pendingCount: Int,
        exactHits: Int,
        editedHits: Int,
        shortMisses: Int,
        explicitDismisses: Int,
        silentIgnores: Int,
        assistedSeeds: Int,
        longFormOutOfScope: Int,
        nonTextOutOfScopeCount: Int = 0,
        selectedThenAbandonedCount: Int = 0,
        reconcileMismatchCount: Int = 0,
        semanticMissBreakdown: [String: Int] = [:],
        inScopeReplyCount: Int,
        shortReplyHitRate: Double,
        explicitDismissRate: Double,
        pillAdoptionRate: Double,
        longFormRatio: Double,
        reactionShownCount: Int,
        reactionHits: Int,
        reactionUndoneCount: Int,
        reactionMissedOpportunities: Int,
        reactionWrongEmojis: Int,
        reactionAdoptionRate: Double,
        userEmojiHistogram: [String: Int],
        topReactionMisses: [ReactionMissDiagnosticSample],
        avgLatencyMs: Int,
        avgContextMs: Int = 0,
        avgVisualMs: Int = 0,
        avgLlmMs: Int = 0,
        avgReactionMs: Int = 0,
        newReconciledSinceLastEvolution: Int,
        perChatStats: [ChatTelemetryStat],
        topShortMisses: [MissDiagnosticSample],
        topEditedHits: [EditedHitDiagnosticSample],
        regressionWarning: PolicyRegressionWarning?,
        versionScoreboard: [VersionScore] = []
    ) {
        self.totalShown = totalShown
        self.reconciledTotal = reconciledTotal
        self.pendingCount = pendingCount
        self.exactHits = exactHits
        self.editedHits = editedHits
        self.shortMisses = shortMisses
        self.explicitDismisses = explicitDismisses
        self.silentIgnores = silentIgnores
        self.assistedSeeds = assistedSeeds
        self.longFormOutOfScope = longFormOutOfScope
        self.nonTextOutOfScopeCount = nonTextOutOfScopeCount
        self.selectedThenAbandonedCount = selectedThenAbandonedCount
        self.reconcileMismatchCount = reconcileMismatchCount
        self.semanticMissBreakdown = semanticMissBreakdown
        self.inScopeReplyCount = inScopeReplyCount
        self.shortReplyHitRate = shortReplyHitRate
        self.explicitDismissRate = explicitDismissRate
        self.pillAdoptionRate = pillAdoptionRate
        self.longFormRatio = longFormRatio
        self.reactionShownCount = reactionShownCount
        self.reactionHits = reactionHits
        self.reactionUndoneCount = reactionUndoneCount
        self.reactionMissedOpportunities = reactionMissedOpportunities
        self.reactionWrongEmojis = reactionWrongEmojis
        self.reactionAdoptionRate = reactionAdoptionRate
        self.userEmojiHistogram = userEmojiHistogram
        self.topReactionMisses = topReactionMisses
        self.avgLatencyMs = avgLatencyMs
        self.avgContextMs = avgContextMs
        self.avgVisualMs = avgVisualMs
        self.avgLlmMs = avgLlmMs
        self.avgReactionMs = avgReactionMs
        self.newReconciledSinceLastEvolution = newReconciledSinceLastEvolution
        self.perChatStats = perChatStats
        self.topShortMisses = topShortMisses
        self.topEditedHits = topEditedHits
        self.regressionWarning = regressionWarning
        self.versionScoreboard = versionScoreboard
    }

    public static let empty = TelemetrySummary(
        totalShown: 0,
        reconciledTotal: 0,
        pendingCount: 0,
        exactHits: 0,
        editedHits: 0,
        shortMisses: 0,
        explicitDismisses: 0,
        silentIgnores: 0,
        assistedSeeds: 0,
        longFormOutOfScope: 0,
        inScopeReplyCount: 0,
        shortReplyHitRate: 0,
        explicitDismissRate: 0,
        pillAdoptionRate: 0,
        longFormRatio: 0,
        reactionShownCount: 0,
        reactionHits: 0,
        reactionUndoneCount: 0,
        reactionMissedOpportunities: 0,
        reactionWrongEmojis: 0,
        reactionAdoptionRate: 0,
        userEmojiHistogram: [:],
        topReactionMisses: [],
        avgLatencyMs: 0,
        newReconciledSinceLastEvolution: 0,
        perChatStats: [],
        topShortMisses: [],
        topEditedHits: [],
        regressionWarning: nil
    )
}

public final class TelemetryStore: @unchecked Sendable {
    public let dbURL: URL
    private let fm = FileManager.default
    private let lock = NSLock()
    private var db: OpaquePointer?

    public init(
        dbURL: URL = ConfigStore.defaultURL
            .deletingLastPathComponent()
            .appendingPathComponent("telemetry.sqlite3")
    ) {
        self.dbURL = dbURL
        do { try openAndMigrateLocked() }
        catch { AppLog.error("Telemetry migration failed: \(error.localizedDescription)") }
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        lock.unlock()
    }

    private func ensureOpenLocked() throws -> OpaquePointer {
        if let db { return db }
        try openAndMigrateLocked()
        guard let opened = db else {
            throw NSError(domain: "TelemetryStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法打开遥测数据库"])
        }
        return opened
    }

    private func openAndMigrateLocked() throws {
        let dir = dbURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(dbURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let err = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed"
            if let handle { sqlite3_close(handle) }
            throw NSError(domain: "TelemetryStore", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: err])
        }

        sqlite3_busy_timeout(opened, 500)
        sqlite3_exec(opened, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        sqlite3_exec(opened, "PRAGMA synchronous=NORMAL;", nil, nil, nil)

        let schema = """
        CREATE TABLE IF NOT EXISTS prediction_events (
            event_id TEXT PRIMARY KEY,
            shown_at REAL NOT NULL,
            policy_version INTEGER NOT NULL,
            chat_id TEXT NOT NULL,
            chat_name TEXT NOT NULL,
            chat_type TEXT NOT NULL,
            trigger_source TEXT NOT NULL,
            last_incoming_msg_id TEXT NOT NULL,
            incoming_snippet TEXT NOT NULL,
            pills_json TEXT NOT NULL,
            latency_ms INTEGER NOT NULL,
            model_name TEXT NOT NULL,
            chosen_index INTEGER,
            chosen_text TEXT,
            shift_used INTEGER NOT NULL DEFAULT 0,
            explicit_dismissed INTEGER NOT NULL DEFAULT 0,
            actual_sent_text TEXT,
            actual_sent_is_long_form INTEGER NOT NULL DEFAULT 0,
            similarity REAL,
            outcome TEXT NOT NULL DEFAULT 'pending',
            reconciled_at REAL,
            shown_reactions_json TEXT NOT NULL DEFAULT '[]',
            chosen_reaction_emoji TEXT,
            reaction_undone INTEGER NOT NULL DEFAULT 0,
            actual_user_reactions_json TEXT NOT NULL DEFAULT '[]',
            semantic_score REAL,
            semantic_category TEXT,
            semantic_noise_prob REAL,
            thread_id TEXT,
            context_ms INTEGER,
            visual_ms INTEGER,
            llm_ms INTEGER,
            reaction_ms INTEGER
        );
        CREATE INDEX IF NOT EXISTS idx_prediction_events_shown_at ON prediction_events(shown_at DESC);
        CREATE INDEX IF NOT EXISTS idx_prediction_events_outcome ON prediction_events(outcome, shown_at);
        CREATE INDEX IF NOT EXISTS idx_prediction_events_policy ON prediction_events(policy_version, outcome);

        CREATE TABLE IF NOT EXISTS gate_events (
            ts REAL NOT NULL, policy_version INTEGER NOT NULL, chat_id TEXT NOT NULL, reason TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_gate_events_ts ON gate_events(ts DESC);

        CREATE TABLE IF NOT EXISTS evolution_runs (
            run_id TEXT PRIMARY KEY,
            created_at REAL NOT NULL,
            model_name TEXT NOT NULL,
            thinking_level TEXT NOT NULL,
            trigger_reason TEXT NOT NULL,
            sample_count INTEGER NOT NULL,
            policy_version INTEGER NOT NULL,
            summary TEXT NOT NULL,
            report_json TEXT NOT NULL,
            report_path TEXT NOT NULL,
            backlog_path TEXT NOT NULL,
            digest_sent INTEGER NOT NULL DEFAULT 0,
            proposal_status TEXT NOT NULL DEFAULT 'none',
            applied_version INTEGER
        );
        CREATE INDEX IF NOT EXISTS idx_evolution_runs_created ON evolution_runs(created_at DESC);
        """

        var errmsg: UnsafeMutablePointer<CChar>?
        let execRC = sqlite3_exec(opened, schema, nil, nil, &errmsg)
        if execRC != SQLITE_OK {
            let msg = errmsg.map { String(cString: $0) } ?? "schema error"
            sqlite3_free(errmsg)
            sqlite3_close(opened)
            throw NSError(domain: "TelemetryStore", code: Int(execRC), userInfo: [NSLocalizedDescriptionKey: msg])
        }

        do {
            try migrateEvents(opened)
        } catch {
            sqlite3_close(opened)
            throw error
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dbURL.path)
        self.db = opened
    }

    private func migrateEvents(_ db: OpaquePointer) throws {
        func execute(_ sql: String) throws {
            let rc = sqlite3_exec(db, sql, nil, nil, nil)
            guard rc == SQLITE_OK else {
                throw NSError(domain: "TelemetryStore", code: Int(rc),
                              userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
            }
        }
        func scalar(_ sql: String) throws -> Int {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw NSError(domain: "TelemetryStore", code: 2)
            }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { throw NSError(domain: "TelemetryStore", code: 3) }
            return Int(sqlite3_column_int(stmt, 0))
        }
        let reclassify = try scalar("PRAGMA user_version") < 1
        if reclassify, try scalar("SELECT EXISTS(SELECT 1 FROM prediction_events)") != 0 {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "America/Los_Angeles")
            formatter.dateFormat = "yyyyMMdd"
            let base = "telemetry.backup-\(formatter.string(from: Date()))"
            let dir = dbURL.deletingLastPathComponent()
            var backup = dir.appendingPathComponent("\(base).sqlite3")
            if fm.fileExists(atPath: backup.path) {
                backup = dir.appendingPathComponent("\(base)-\(UUID().uuidString).sqlite3")
            }
            try execute("VACUUM INTO '\(backup.path.replacingOccurrences(of: "'", with: "''"))'")
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        }
        try execute("BEGIN IMMEDIATE")
        defer { if sqlite3_get_autocommit(db) == 0 { try? execute("ROLLBACK") } }
        let migrations = [
            "ALTER TABLE prediction_events ADD COLUMN shown_reactions_json TEXT NOT NULL DEFAULT '[]';",
            "ALTER TABLE prediction_events ADD COLUMN chosen_reaction_emoji TEXT;",
            "ALTER TABLE prediction_events ADD COLUMN reaction_undone INTEGER NOT NULL DEFAULT 0;",
            "ALTER TABLE prediction_events ADD COLUMN actual_user_reactions_json TEXT NOT NULL DEFAULT '[]';",
            "ALTER TABLE prediction_events ADD COLUMN semantic_score REAL;",
            "ALTER TABLE prediction_events ADD COLUMN semantic_category TEXT;",
            "ALTER TABLE prediction_events ADD COLUMN semantic_noise_prob REAL;",
            "ALTER TABLE prediction_events ADD COLUMN thread_id TEXT;",
            "ALTER TABLE prediction_events ADD COLUMN reshow_count INTEGER DEFAULT 0;",
            "ALTER TABLE prediction_events ADD COLUMN last_shown_at REAL;",
            "ALTER TABLE prediction_events ADD COLUMN chosen_at REAL;",
            "ALTER TABLE prediction_events ADD COLUMN matched_sent_msg_id TEXT;",
            "ALTER TABLE prediction_events ADD COLUMN context_ms INTEGER;",
            "ALTER TABLE prediction_events ADD COLUMN visual_ms INTEGER;",
            "ALTER TABLE prediction_events ADD COLUMN llm_ms INTEGER;",
            "ALTER TABLE prediction_events ADD COLUMN reaction_ms INTEGER;",
        ]
        for sql in migrations {
            let column = sql.split(separator: " ")[5]
            if try scalar("SELECT count(*) FROM pragma_table_info('prediction_events') WHERE name = '\(column)'") == 0 {
                try execute(sql)
            }
        }
        try execute("""
        CREATE INDEX IF NOT EXISTS idx_impression ON prediction_events(chat_id, thread_id, last_incoming_msg_id, policy_version);
        CREATE UNIQUE INDEX IF NOT EXISTS idx_matched_sent ON prediction_events(matched_sent_msg_id)
            WHERE matched_sent_msg_id IS NOT NULL;
        """)
        if reclassify {
            try execute("""
            UPDATE prediction_events SET outcome = 'selectedUnverified', similarity = NULL
                WHERE outcome = 'editedHit' AND trim(coalesce(actual_sent_text, '')) = '';
            UPDATE prediction_events SET outcome = 'shortMiss'
                WHERE outcome = 'editedHit' AND chosen_index IS NOT NULL AND similarity < 0.35 AND semantic_score IS NULL;
            PRAGMA user_version = 1;
            """)
        }
        try execute("COMMIT")
    }

    public func recordGate(policyVersion: Int, chatId: String, reason: GateReason, at date: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard let db = try? ensureOpenLocked(),
              sqlite3_prepare_v2(db, "INSERT INTO gate_events VALUES (?, ?, ?, ?)", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return }
        sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 2, Int32(policyVersion))
        sqlite3_bind_text(stmt, 3, chatId, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 4, reason.rawValue, -1, sqliteTransient)
        sqlite3_step(stmt)
        sqlite3_finalize(stmt)
        pruneLocked(db: db)
    }

    @discardableResult
    public func recordShown(
        eventId: String = UUID().uuidString,
        shownAt: Date = Date(),
        policyVersion: Int,
        chatId: String,
        chatName: String,
        chatType: String,
        triggerSource: String,
        lastIncomingMsgId: String,
        incomingText: String,
        pills: [String],
        shownReactions: [String] = [],
        latencyMs: Int,
        modelName: String,
        threadId: String? = nil,
        stageTimings: PredictionStageTimings? = nil
    ) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return nil }

        let pillsJSON = (try? String(data: JSONEncoder().encode(pills), encoding: .utf8)) ?? "[]"
        let reactionsJSON = (try? String(data: JSONEncoder().encode(shownReactions), encoding: .utf8)) ?? "[]"
        if !lastIncomingMsgId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let reuse = """
            UPDATE prediction_events SET reshow_count = reshow_count + 1, last_shown_at = ?1,
                outcome = CASE WHEN chosen_index IS NULL AND chosen_reaction_emoji IS NULL AND actual_sent_text IS NULL THEN 'pending' ELSE outcome END,
                pills_json = CASE WHEN chosen_index IS NULL AND chosen_reaction_emoji IS NULL AND actual_sent_text IS NULL THEN ?2 ELSE pills_json END,
                shown_reactions_json = CASE WHEN chosen_index IS NULL AND chosen_reaction_emoji IS NULL AND actual_sent_text IS NULL THEN ?3 ELSE shown_reactions_json END,
                latency_ms = CASE WHEN ?12 > 0 AND chosen_index IS NULL AND chosen_reaction_emoji IS NULL AND actual_sent_text IS NULL THEN ?12 ELSE latency_ms END,
                context_ms = CASE WHEN ?8 IS NOT NULL THEN ?8 ELSE context_ms END,
                visual_ms = CASE WHEN ?9 IS NOT NULL THEN ?9 ELSE visual_ms END,
                llm_ms = CASE WHEN ?10 IS NOT NULL THEN ?10 ELSE llm_ms END,
                reaction_ms = CASE WHEN ?11 IS NOT NULL THEN ?11 ELSE reaction_ms END
            WHERE event_id = (SELECT event_id FROM prediction_events
                WHERE chat_id = ?4 AND thread_id IS nullif(?5, '') AND last_incoming_msg_id = ?6 AND policy_version = ?7
                ORDER BY shown_at DESC LIMIT 1)
            RETURNING event_id;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, reuse, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, shownAt.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, pillsJSON, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 3, reactionsJSON, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 4, chatId, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 5, threadId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", -1, sqliteTransient)
            sqlite3_bind_text(stmt, 6, lastIncomingMsgId, -1, sqliteTransient)
            sqlite3_bind_int(stmt, 7, Int32(policyVersion))
            bindOptionalInt(stmt, 8, stageTimings?.contextMs)
            bindOptionalInt(stmt, 9, stageTimings?.visualMs)
            bindOptionalInt(stmt, 10, stageTimings?.llmMs)
            bindOptionalInt(stmt, 11, stageTimings?.reactionMs)
            sqlite3_bind_int(stmt, 12, Int32(max(0, latencyMs)))
            let result = sqlite3_step(stmt)
            if result == SQLITE_ROW { return columnString(stmt, 0) }
            guard result == SQLITE_DONE else { return nil }
        }

        let sql = """
        INSERT INTO prediction_events (
            event_id, shown_at, policy_version, chat_id, chat_name, chat_type,
            trigger_source, last_incoming_msg_id, incoming_snippet, pills_json,
            shown_reactions_json, latency_ms, model_name, thread_id, outcome, last_shown_at,
            context_ms, visual_ms, llm_ms, reaction_ms
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, 'pending', ?2, ?15, ?16, ?17, ?18);
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        let snippet = ReplyScopeClassifier.sanitizeSnippet(incomingText, maxChars: 160)

        sqlite3_bind_text(stmt, 1, eventId, -1, sqliteTransient)
        sqlite3_bind_double(stmt, 2, shownAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 3, Int32(policyVersion))
        sqlite3_bind_text(stmt, 4, chatId, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 5, chatName, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 6, chatType.isEmpty ? "unknown" : chatType, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 7, triggerSource, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 8, lastIncomingMsgId, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 9, snippet, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 10, pillsJSON, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 11, reactionsJSON, -1, sqliteTransient)
        sqlite3_bind_int(stmt, 12, Int32(latencyMs))
        sqlite3_bind_text(stmt, 13, modelName, -1, sqliteTransient)
        if let cleanTid = threadId?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanTid.isEmpty {
            sqlite3_bind_text(stmt, 14, cleanTid, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, 14)
        }
        bindOptionalInt(stmt, 15, stageTimings?.contextMs)
        bindOptionalInt(stmt, 16, stageTimings?.visualMs)
        bindOptionalInt(stmt, 17, stageTimings?.llmMs)
        bindOptionalInt(stmt, 18, stageTimings?.reactionMs)

        guard sqlite3_step(stmt) == SQLITE_DONE else { return nil }
        pruneLocked(db: db)
        return eventId
    }

    public func recordPillClicked(
        eventId: String,
        chosenIndex: Int,
        chosenText: String,
        shiftUsed: Bool,
        chosenAt: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return }

        let sql = """
        UPDATE prediction_events
        SET chosen_index = ?, chosen_text = ?, shift_used = ?,
            chosen_at = CASE WHEN ?3 = 1 THEN coalesce(chosen_at, ?5) ELSE ?5 END,
            outcome = CASE WHEN actual_sent_text IS NULL THEN 'pending' ELSE outcome END
        WHERE event_id = ?4;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int(stmt, 1, Int32(chosenIndex))
        sqlite3_bind_text(stmt, 2, ReplyScopeClassifier.sanitizeSnippet(chosenText, maxChars: 160), -1, sqliteTransient)
        sqlite3_bind_int(stmt, 3, shiftUsed ? 1 : 0)
        sqlite3_bind_text(stmt, 4, eventId, -1, sqliteTransient)
        sqlite3_bind_double(stmt, 5, chosenAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    public func recordExplicitDismiss(eventId: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return }

        let sql = """
        UPDATE prediction_events
        SET explicit_dismissed = 1
        WHERE event_id = ? AND chosen_index IS NULL;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, eventId, -1, sqliteTransient)
        sqlite3_step(stmt)
    }

    /// Marks a fill-mode pill click whose pasted draft was explicitly cleared without pressing Enter (`ER-2026-03`).
    @discardableResult
    public func recordDraftAbandoned(eventId: String, abandonedAt: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return false }

        let sql = """
        UPDATE prediction_events
        SET outcome = 'selectedThenAbandoned', similarity = 0.0, reconciled_at = ?
        WHERE event_id = ? AND outcome = 'pending' AND chosen_index IS NOT NULL AND shift_used = 0 AND actual_sent_text IS NULL;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, abandonedAt.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 2, eventId, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
        return sqlite3_changes(db) > 0
    }

    public func updateShownReactions(eventId: String, shownReactions: [String], reactionMs: Int? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return }

        let sql = """
        UPDATE prediction_events
        SET shown_reactions_json = ?1,
            reaction_ms = CASE WHEN ?3 IS NOT NULL THEN ?3 ELSE reaction_ms END
        WHERE event_id = ?2 AND chosen_reaction_emoji IS NULL;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        let encoded = (try? String(data: JSONEncoder().encode(shownReactions), encoding: .utf8)) ?? "[]"
        sqlite3_bind_text(stmt, 1, encoded, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 2, eventId, -1, sqliteTransient)
        bindOptionalInt(stmt, 3, reactionMs)
        sqlite3_step(stmt)
    }

    public func recordReactionClicked(eventId: String, emojiType: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return }

        let normalized = FeishuReactionCatalog.normalize(emojiType) ?? emojiType
        let sql = """
        UPDATE prediction_events
        SET chosen_reaction_emoji = ?, reaction_undone = 0
        WHERE event_id = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, normalized, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 2, eventId, -1, sqliteTransient)
        sqlite3_step(stmt)
    }

    public func recordReactionUndone(eventId: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return }

        let sql = """
        UPDATE prediction_events
        SET reaction_undone = 1
        WHERE event_id = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, eventId, -1, sqliteTransient)
        sqlite3_step(stmt)
    }

    public func matchedSentMessageIds() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        let sql = "SELECT matched_sent_msg_id FROM prediction_events WHERE matched_sent_msg_id IS NOT NULL"
        guard let db = try? ensureOpenLocked(), sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        var ids = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW { ids.insert(columnString(stmt, 0)) }
        return ids
    }

    public func fetchPendingReconciliation(
        olderThanSeconds: TimeInterval = 90,
        now: Date = Date(),
        limit: Int = 20
    ) -> [PendingReconciliationItem] {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return [] }

        let cutoff = now.timeIntervalSince1970 - olderThanSeconds
        let sql = """
        SELECT event_id, shown_at, chat_id, chat_name, chat_type, last_incoming_msg_id,
               incoming_snippet, chosen_index, chosen_text, shift_used, explicit_dismissed,
               pills_json, shown_reactions_json, chosen_reaction_emoji, reaction_undone,
               thread_id, coalesce(last_shown_at, shown_at), chosen_at
        FROM prediction_events
        WHERE outcome = 'pending' AND coalesce(last_shown_at, shown_at) <= ?
        ORDER BY shown_at ASC
        LIMIT ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, cutoff)
        sqlite3_bind_int(stmt, 2, Int32(limit))

        var items: [PendingReconciliationItem] = []
        let decoder = JSONDecoder()
        while sqlite3_step(stmt) == SQLITE_ROW {
            let eventId = columnString(stmt, 0)
            let shownAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
            let chatId = columnString(stmt, 2)
            let chatName = columnString(stmt, 3)
            let chatType = columnString(stmt, 4)
            let lastIncomingMsgId = columnString(stmt, 5)
            let incomingSnippet = columnString(stmt, 6)
            let chosenIndex: Int? = sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 7))
            let chosenText = columnOptionalString(stmt, 8)
            let shiftUsed = sqlite3_column_int(stmt, 9) != 0
            let explicitDismissed = sqlite3_column_int(stmt, 10) != 0
            let pillsJSON = columnString(stmt, 11)
            let pills = (try? decoder.decode([String].self, from: Data(pillsJSON.utf8))) ?? []
            let shownReactionsJSON = columnOptionalString(stmt, 12) ?? "[]"
            let shownReactions = (try? decoder.decode([String].self, from: Data(shownReactionsJSON.utf8))) ?? []
            let chosenReactionEmoji = columnOptionalString(stmt, 13)
            let reactionUndone = sqlite3_column_int(stmt, 14) != 0
            let threadId = columnOptionalString(stmt, 15)

            items.append(
                PendingReconciliationItem(
                    eventId: eventId,
                    shownAt: shownAt,
                    chatId: chatId,
                    chatName: chatName,
                    chatType: chatType,
                    lastIncomingMsgId: lastIncomingMsgId,
                    incomingSnippet: incomingSnippet,
                    chosenIndex: chosenIndex,
                    chosenText: chosenText,
                    shiftUsed: shiftUsed,
                    explicitDismissed: explicitDismissed,
                    pills: pills,
                    shownReactions: shownReactions,
                    chosenReactionEmoji: chosenReactionEmoji,
                    reactionUndone: reactionUndone,
                    threadId: threadId,
                    lastShownAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 16)),
                    chosenAt: sqlite3_column_type(stmt, 17) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 17))
                )
            )
        }
        return items
    }

    @discardableResult
    public func markReconciled(
        eventId: String,
        actualSentText: String?,
        actualUserReactions: [String] = [],
        semanticGrade: SemanticGradeResult? = nil,
        reconciledAt: Date = Date(),
        matchedSentMsgId: String? = nil,
        superseded: Bool = false,
        unverifiable: Bool = false,
        expected: PendingReconciliationItem? = nil
    ) -> ReplyOutcome {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return .silentIgnore }

        let selectSQL = """
        SELECT chosen_index, chosen_text, shift_used, explicit_dismissed, pills_json,
               shown_reactions_json, chosen_reaction_emoji, reaction_undone,
               coalesce(last_shown_at, shown_at), chosen_at, outcome
        FROM prediction_events
        WHERE event_id = ? LIMIT 1;
        """
        var selectStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK, let selectStmt else {
            return .silentIgnore
        }
        sqlite3_bind_text(selectStmt, 1, eventId, -1, sqliteTransient)
        guard sqlite3_step(selectStmt) == SQLITE_ROW else {
            sqlite3_finalize(selectStmt)
            return .silentIgnore
        }

        let chosenIndex: Int? = sqlite3_column_type(selectStmt, 0) == SQLITE_NULL ? nil : Int(sqlite3_column_int(selectStmt, 0))
        let chosenText = columnOptionalString(selectStmt, 1)
        let shiftUsed = sqlite3_column_int(selectStmt, 2) != 0
        let explicitDismissed = sqlite3_column_int(selectStmt, 3) != 0
        let pillsJSON = columnString(selectStmt, 4)
        let shownReactionsJSON = columnOptionalString(selectStmt, 5) ?? "[]"
        let chosenReactionEmoji = columnOptionalString(selectStmt, 6)
        let reactionUndone = sqlite3_column_int(selectStmt, 7) != 0
        let lastShownAt = Date(timeIntervalSince1970: sqlite3_column_double(selectStmt, 8))
        let chosenAt = sqlite3_column_type(selectStmt, 9) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(selectStmt, 9))
        let previous = ReplyOutcome(rawValue: columnString(selectStmt, 10)) ?? .pending
        sqlite3_finalize(selectStmt)
        if let expected, previous != .pending || expected.lastShownAt != lastShownAt || expected.chosenAt != chosenAt {
            return previous
        }

        let decoder = JSONDecoder()
        let pills = (try? decoder.decode([String].self, from: Data(pillsJSON.utf8))) ?? []
        let shownReactions = (try? decoder.decode([String].self, from: Data(shownReactionsJSON.utf8))) ?? []
        let normActualReactions = actualUserReactions.compactMap { ReplyScopeClassifier.normalizeObservedReaction($0) }

        var classified = ReplyScopeClassifier.classifyOutcome(
            chosenPillIndex: chosenIndex,
            chosenText: chosenText,
            shiftUsed: shiftUsed,
            pills: pills,
            actualSentText: actualSentText,
            explicitDismissed: explicitDismissed,
            shownReactions: shownReactions,
            chosenReactionEmoji: chosenReactionEmoji,
            reactionUndone: reactionUndone,
            actualUserReactions: normActualReactions,
            semanticGrade: semanticGrade
        )

        if superseded {
            classified = (.superseded, 0, false)
        } else if unverifiable, [.silentIgnore, .explicitDismiss, .selectedUnverified].contains(classified.outcome) {
            // What the app did itself (sent a pill, added a reaction) stays; the rest would be a guess.
            classified = (.unverifiable, 0, false)
        } else if classified.outcome == .selectedUnverified && ReconcileMatcher.awaitingSend(lastShownAt: lastShownAt, now: reconciledAt) {
            return .pending
        }
        let updateSQL = """
        UPDATE prediction_events
        SET actual_sent_text = ?, actual_sent_is_long_form = ?, similarity = ?, outcome = ?,
            actual_user_reactions_json = ?, semantic_score = ?, semantic_category = ?,
            semantic_noise_prob = ?, reconciled_at = ?, matched_sent_msg_id = ?11
        WHERE event_id = ?10;
        """
        var updateStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK, let updateStmt else {
            return classified.outcome
        }
        defer { sqlite3_finalize(updateStmt) }

        if let actual = actualSentText?.trimmingCharacters(in: .whitespacesAndNewlines), !actual.isEmpty {
            sqlite3_bind_text(updateStmt, 1, ReplyScopeClassifier.sanitizeSnippet(actual, maxChars: 160), -1, sqliteTransient)
        } else {
            sqlite3_bind_null(updateStmt, 1)
        }
        sqlite3_bind_int(updateStmt, 2, classified.actualIsLongForm ? 1 : 0)
        sqlite3_bind_double(updateStmt, 3, classified.bestSimilarity)
        sqlite3_bind_text(updateStmt, 4, classified.outcome.rawValue, -1, sqliteTransient)
        let actualReactionsJSON = (try? String(data: JSONEncoder().encode(normActualReactions), encoding: .utf8)) ?? "[]"
        sqlite3_bind_text(updateStmt, 5, actualReactionsJSON, -1, sqliteTransient)
        if let grade = semanticGrade {
            sqlite3_bind_double(updateStmt, 6, grade.semanticScore)
            sqlite3_bind_text(updateStmt, 7, grade.category.rawValue, -1, sqliteTransient)
            sqlite3_bind_double(updateStmt, 8, grade.noiseOrMismatchProbability)
        } else {
            sqlite3_bind_null(updateStmt, 6)
            sqlite3_bind_null(updateStmt, 7)
            sqlite3_bind_null(updateStmt, 8)
        }
        sqlite3_bind_double(updateStmt, 9, reconciledAt.timeIntervalSince1970)
        sqlite3_bind_text(updateStmt, 10, eventId, -1, sqliteTransient)
        if let matchedSentMsgId, !matchedSentMsgId.isEmpty {
            sqlite3_bind_text(updateStmt, 11, matchedSentMsgId, -1, sqliteTransient)
        }
        guard sqlite3_step(updateStmt) == SQLITE_DONE else { return previous }

        return classified.outcome
    }

    public func buildSummary(
        activePolicyVersion: Int,
        windowDays: Int = 14,
        now: Date = Date(),
        history: [PolicyHistoryEntry] = [],
        minInScope: Int = 20,
        minImpressions: Int = 60
    ) -> TelemetrySummary {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return .empty }

        let since = now.addingTimeInterval(-Double(max(1, windowDays)) * 86400.0).timeIntervalSince1970
        let lastEvoAt = lastEvolutionRunAtLocked(db: db)?.timeIntervalSince1970 ?? 0

        let sql = """
        SELECT event_id, shown_at, policy_version, chat_id, chat_name, chat_type,
               incoming_snippet, pills_json, latency_ms, chosen_text, actual_sent_text,
               similarity, outcome, reconciled_at,
               shown_reactions_json, chosen_reaction_emoji, actual_user_reactions_json,
               semantic_score, semantic_category, model_name,
               context_ms, visual_ms, llm_ms, reaction_ms
        FROM prediction_events
        WHERE shown_at >= ?
        ORDER BY (policy_version = ?) DESC, shown_at DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return .empty }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, since)
        sqlite3_bind_int(stmt, 2, Int32(activePolicyVersion))

        var totalShown = 0
        var reconciledTotal = 0
        var pendingCount = 0
        var exactHits = 0
        var editedHits = 0
        var shortMisses = 0
        var explicitDismisses = 0
        var silentIgnores = 0
        var assistedSeeds = 0
        var longFormOutOfScope = 0
        var nonTextOutOfScopeCount = 0
        var selectedThenAbandonedCount = 0
        var reconcileMismatchCount = 0
        var semanticMissBreakdown: [String: Int] = [:]
        var reactionShownCount = 0
        var reactionHits = 0
        var reactionUndoneCount = 0
        var reactionMissedOpportunities = 0
        var reactionWrongEmojis = 0
        var latencySum = 0
        var contextMsSum = 0
        var contextMsCount = 0
        var visualMsSum = 0
        var visualMsCount = 0
        var llmMsSum = 0
        var llmMsCount = 0
        var reactionMsSum = 0
        var reactionMsCount = 0
        var newReconciled = 0

        struct ChatAcc {
            var chatId: String
            var chatName: String
            var chatType: String
            var totalShown = 0
            var exactHits = 0
            var editedHits = 0
            var shortMisses = 0
            var explicitDismisses = 0
            var assistedSeeds = 0
            var longFormOutOfScope = 0
        }
        var chatMap: [String: ChatAcc] = [:]

        var versionMap: [Int: VersionScore.Counts] = [activePolicyVersion: .init()]
        for entry in history {
            versionMap[entry.version, default: .init()].date = entry.updatedAt
        }
        var gates: OpaquePointer?
        let gateSQL = "SELECT policy_version, reason, count(*) FROM gate_events WHERE ts >= ? GROUP BY policy_version, reason"
        if sqlite3_prepare_v2(db, gateSQL, -1, &gates, nil) == SQLITE_OK, let gates {
            sqlite3_bind_double(gates, 1, since)
            while sqlite3_step(gates) == SQLITE_ROW {
                let version = Int(sqlite3_column_int(gates, 0))
                versionMap[version, default: .init()].gates[columnString(gates, 1)] = Int(sqlite3_column_int(gates, 2))
            }
            sqlite3_finalize(gates)
        }

        var topMisses: [MissDiagnosticSample] = []
        var topEdited: [EditedHitDiagnosticSample] = []
        var topReactionMisses: [ReactionMissDiagnosticSample] = []
        var emojiHistogram: [String: Int] = [:]
        let decoder = JSONDecoder()

        while sqlite3_step(stmt) == SQLITE_ROW {
            totalShown += 1
            let policyVer = Int(sqlite3_column_int(stmt, 2))
            let chatId = columnString(stmt, 3)
            let chatName = columnString(stmt, 4)
            let chatType = columnString(stmt, 5)
            let incomingSnippet = columnString(stmt, 6)
            let pillsJSON = columnString(stmt, 7)
            let latencyMs = Int(sqlite3_column_int(stmt, 8))
            let chosenText = columnOptionalString(stmt, 9)
            let actualSentText = columnOptionalString(stmt, 10)
            let similarity = sqlite3_column_type(stmt, 11) == SQLITE_NULL ? 0.0 : sqlite3_column_double(stmt, 11)
            let outcomeRaw = columnString(stmt, 12)
            let outcome = ReplyOutcome(rawValue: outcomeRaw) ?? .pending
            versionMap[policyVer, default: .init()].add(outcome: outcome, model: columnString(stmt, 19),
                                                       shownAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)))
            let reconciledAt = sqlite3_column_type(stmt, 13) == SQLITE_NULL ? 0.0 : sqlite3_column_double(stmt, 13)
            let shownReactionsJSON = columnOptionalString(stmt, 14) ?? "[]"
            let chosenReactionEmoji = columnOptionalString(stmt, 15)
            let actualUserReactionsJSON = columnOptionalString(stmt, 16) ?? "[]"
            let semanticScore: Double? = sqlite3_column_type(stmt, 17) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 17)
            let semanticCategory = columnOptionalString(stmt, 18)

            let shownReactions = (try? decoder.decode([String].self, from: Data(shownReactionsJSON.utf8))) ?? []
            let actualUserReactions = (try? decoder.decode([String].self, from: Data(actualUserReactionsJSON.utf8))) ?? []

            if !shownReactions.isEmpty, outcome != .unverifiable {
                reactionShownCount += 1
            }
            for emoji in actualUserReactions {
                if let norm = ReplyScopeClassifier.normalizeObservedReaction(emoji) {
                    emojiHistogram[norm, default: 0] += 1
                }
            }
            if actualUserReactions.isEmpty, outcome == .reactionHit, let chosen = chosenReactionEmoji,
               let norm = ReplyScopeClassifier.normalizeObservedReaction(chosen) {
                emojiHistogram[norm, default: 0] += 1
            }

            latencySum += max(0, latencyMs)
            if let ctxMs = columnOptionalInt(stmt, 20), ctxMs >= 0 {
                contextMsSum += ctxMs
                contextMsCount += 1
            }
            if let visMs = columnOptionalInt(stmt, 21), visMs >= 0 {
                visualMsSum += visMs
                visualMsCount += 1
            }
            if let llmMs = columnOptionalInt(stmt, 22), llmMs >= 0 {
                llmMsSum += llmMs
                llmMsCount += 1
            }
            if let rxMs = columnOptionalInt(stmt, 23), rxMs >= 0 {
                reactionMsSum += rxMs
                reactionMsCount += 1
            }
            let chatKey = chatId.isEmpty ? chatName : chatId
            var acc = chatMap[chatKey] ?? ChatAcc(chatId: chatId, chatName: chatName, chatType: chatType)
            acc.totalShown += 1

            if outcome == .unverifiable {
                // Neither checked nor waiting.
            } else if outcome.isReconciled {
                reconciledTotal += 1
                if reconciledAt > lastEvoAt {
                    newReconciled += 1
                }
            } else {
                pendingCount += 1
            }

            switch outcome {
            case .pending, .selectedUnverified, .superseded, .unverifiable:
                break
            case .exactHit:
                exactHits += 1
                acc.exactHits += 1
            case .editedHit:
                editedHits += 1
                acc.editedHits += 1
                if topEdited.count < 8, let chosen = chosenText, let actual = actualSentText {
                    topEdited.append(
                        EditedHitDiagnosticSample(
                            policyVersion: policyVer,
                            chatName: chatName,
                            chosenPill: chosen,
                            actualReply: actual,
                            similarity: similarity
                        )
                    )
                }
            case .shortMiss:
                shortMisses += 1
                acc.shortMisses += 1
                if let cat = semanticCategory, !cat.isEmpty {
                    semanticMissBreakdown[cat, default: 0] += 1
                }
                if topMisses.count < 12, let actual = actualSentText {
                    let pills = (try? decoder.decode([String].self, from: Data(pillsJSON.utf8))) ?? []
                    topMisses.append(
                        MissDiagnosticSample(
                            policyVersion: policyVer,
                            chatName: chatName,
                            chatType: chatType,
                            incomingSnippet: incomingSnippet,
                            predictedPills: pills,
                            actualShortReply: actual,
                            similarity: similarity,
                            semanticScore: semanticScore,
                            semanticCategory: semanticCategory
                        )
                    )
                }
            case .explicitDismiss:
                explicitDismisses += 1
                acc.explicitDismisses += 1
            case .silentIgnore:
                silentIgnores += 1
            case .assistedSeed:
                assistedSeeds += 1
                acc.assistedSeeds += 1
            case .longFormOutOfScope:
                longFormOutOfScope += 1
                acc.longFormOutOfScope += 1
            case .nonTextOutOfScope:
                nonTextOutOfScopeCount += 1
            case .selectedThenAbandoned:
                selectedThenAbandonedCount += 1
            case .reconcileMismatch:
                reconcileMismatchCount += 1
            case .reactionHit:
                reactionHits += 1
            case .reactionUndone:
                reactionUndoneCount += 1
            case .reactionMissedOpportunity:
                reactionMissedOpportunities += 1
                if topReactionMisses.count < 12 {
                    topReactionMisses.append(
                        ReactionMissDiagnosticSample(
                            policyVersion: policyVer,
                            chatId: chatId,
                            chatName: chatName,
                            chatType: chatType,
                            incomingSnippet: incomingSnippet,
                            shownReactions: shownReactions,
                            actualUserReactions: actualUserReactions,
                            outcomeKind: outcome.rawValue
                        )
                    )
                }
            case .reactionWrongEmoji:
                reactionWrongEmojis += 1
                if topReactionMisses.count < 12 {
                    topReactionMisses.append(
                        ReactionMissDiagnosticSample(
                            policyVersion: policyVer,
                            chatId: chatId,
                            chatName: chatName,
                            chatType: chatType,
                            incomingSnippet: incomingSnippet,
                            shownReactions: shownReactions,
                            actualUserReactions: actualUserReactions,
                            outcomeKind: outcome.rawValue
                        )
                    )
                }
            }

            chatMap[chatKey] = acc
        }

        let inScopeReplyCount = exactHits + editedHits + shortMisses
        let shortHitRate = inScopeReplyCount > 0 ? Double(exactHits + editedHits) / Double(inScopeReplyCount) : 0
        let dismissDenom = inScopeReplyCount + explicitDismisses + silentIgnores
        let explicitDismissRate = dismissDenom > 0 ? Double(explicitDismisses) / Double(dismissDenom) : 0
        let scoreboard = VersionScore.scoreboard(versionMap, minInScope: minInScope, minImpressions: minImpressions)
        let adoptionDenom = max(1, scoreboard.reduce(0) { $0 + $1.impressions })
        let pillAdoptionRate = reconciledTotal > 0 ? Double(exactHits + editedHits + assistedSeeds + reactionHits) / Double(adoptionDenom) : 0
        let totalReplies = inScopeReplyCount + assistedSeeds + longFormOutOfScope
        let longFormRatio = totalReplies > 0 ? Double(assistedSeeds + longFormOutOfScope) / Double(totalReplies) : 0
        let reactionAdoptionRate = reactionShownCount > 0 ? Double(reactionHits) / Double(reactionShownCount) : 0
        let avgLatency = totalShown > 0 ? latencySum / totalShown : 0
        let avgContextMs = contextMsCount > 0 ? contextMsSum / contextMsCount : 0
        let avgVisualMs = visualMsCount > 0 ? visualMsSum / visualMsCount : 0
        let avgLlmMs = llmMsCount > 0 ? llmMsSum / llmMsCount : 0
        let avgReactionMs = reactionMsCount > 0 ? reactionMsSum / reactionMsCount : 0

        let perChatStats = chatMap.values.map {
            ChatTelemetryStat(
                chatId: $0.chatId,
                chatName: $0.chatName,
                chatType: $0.chatType,
                totalShown: $0.totalShown,
                exactHits: $0.exactHits,
                editedHits: $0.editedHits,
                shortMisses: $0.shortMisses,
                explicitDismisses: $0.explicitDismisses,
                assistedSeeds: $0.assistedSeeds,
                longFormOutOfScope: $0.longFormOutOfScope
            )
        }.sorted { $0.totalShown > $1.totalShown }

        var warning: PolicyRegressionWarning?
        if let current = scoreboard.first(where: { $0.version == activePolicyVersion }),
           let previous = scoreboard.first(where: { $0.version == current.comparedTo }) {
            warning = current.regression(against: previous)
        }

        return TelemetrySummary(
            totalShown: totalShown,
            reconciledTotal: reconciledTotal,
            pendingCount: pendingCount,
            exactHits: exactHits,
            editedHits: editedHits,
            shortMisses: shortMisses,
            explicitDismisses: explicitDismisses,
            silentIgnores: silentIgnores,
            assistedSeeds: assistedSeeds,
            longFormOutOfScope: longFormOutOfScope,
            nonTextOutOfScopeCount: nonTextOutOfScopeCount,
            selectedThenAbandonedCount: selectedThenAbandonedCount,
            reconcileMismatchCount: reconcileMismatchCount,
            semanticMissBreakdown: semanticMissBreakdown,
            inScopeReplyCount: inScopeReplyCount,
            shortReplyHitRate: shortHitRate,
            explicitDismissRate: explicitDismissRate,
            pillAdoptionRate: pillAdoptionRate,
            longFormRatio: longFormRatio,
            reactionShownCount: reactionShownCount,
            reactionHits: reactionHits,
            reactionUndoneCount: reactionUndoneCount,
            reactionMissedOpportunities: reactionMissedOpportunities,
            reactionWrongEmojis: reactionWrongEmojis,
            reactionAdoptionRate: reactionAdoptionRate,
            userEmojiHistogram: emojiHistogram,
            topReactionMisses: topReactionMisses,
            avgLatencyMs: avgLatency,
            avgContextMs: avgContextMs,
            avgVisualMs: avgVisualMs,
            avgLlmMs: avgLlmMs,
            avgReactionMs: avgReactionMs,
            newReconciledSinceLastEvolution: newReconciled,
            perChatStats: Array(perChatStats.prefix(12)),
            topShortMisses: topMisses,
            topEditedHits: topEdited,
            regressionWarning: warning,
            versionScoreboard: scoreboard
        )
    }

    public func saveEvolutionRun(
        runId: String,
        createdAt: Date,
        modelName: String,
        thinkingLevel: String,
        triggerReason: String,
        sampleCount: Int,
        policyVersion: Int,
        summary: String,
        reportJSON: String,
        reportPath: String,
        backlogPath: String,
        digestSent: Bool,
        proposalStatus: String
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return }

        let sql = """
        INSERT OR REPLACE INTO evolution_runs (
            run_id, created_at, model_name, thinking_level, trigger_reason, sample_count,
            policy_version, summary, report_json, report_path, backlog_path,
            digest_sent, proposal_status, applied_version
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, runId, -1, sqliteTransient)
        sqlite3_bind_double(stmt, 2, createdAt.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 3, modelName, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 4, thinkingLevel, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 5, triggerReason, -1, sqliteTransient)
        sqlite3_bind_int(stmt, 6, Int32(sampleCount))
        sqlite3_bind_int(stmt, 7, Int32(policyVersion))
        sqlite3_bind_text(stmt, 8, summary, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 9, reportJSON, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 10, reportPath, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 11, backlogPath, -1, sqliteTransient)
        sqlite3_bind_int(stmt, 12, digestSent ? 1 : 0)
        sqlite3_bind_text(stmt, 13, proposalStatus, -1, sqliteTransient)
        sqlite3_step(stmt)
    }

    public func updateEvolutionProposalStatus(runId: String, status: String, appliedVersion: Int?) {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return }

        let sql = "UPDATE evolution_runs SET proposal_status = ?, applied_version = ? WHERE run_id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, status, -1, sqliteTransient)
        if let appliedVersion {
            sqlite3_bind_int(stmt, 2, Int32(appliedVersion))
        } else {
            sqlite3_bind_null(stmt, 2)
        }
        sqlite3_bind_text(stmt, 3, runId, -1, sqliteTransient)
        sqlite3_step(stmt)
    }

    public func listEvolutionRunRows(limit: Int = 20, includePending: Bool = false) -> [(
        runId: String,
        createdAt: Date,
        modelName: String,
        thinkingLevel: String,
        triggerReason: String,
        sampleCount: Int,
        policyVersion: Int,
        summary: String,
        reportJSON: String,
        reportPath: String,
        backlogPath: String,
        digestSent: Bool,
        proposalStatus: String,
        appliedVersion: Int?
    )] {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return [] }

        let sql = """
        SELECT run_id, created_at, model_name, thinking_level, trigger_reason, sample_count,
               policy_version, summary, report_json, report_path, backlog_path,
               digest_sent, proposal_status, applied_version
        FROM evolution_runs
        WHERE (?2 AND proposal_status = 'pending') OR run_id IN (
            SELECT run_id FROM evolution_runs ORDER BY created_at DESC LIMIT ?1
        )
        ORDER BY created_at DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))
        sqlite3_bind_int(stmt, 2, includePending ? 1 : 0)

        var rows: [(
            runId: String, createdAt: Date, modelName: String, thinkingLevel: String,
            triggerReason: String, sampleCount: Int, policyVersion: Int, summary: String,
            reportJSON: String, reportPath: String, backlogPath: String, digestSent: Bool,
            proposalStatus: String, appliedVersion: Int?
        )] = []

        while sqlite3_step(stmt) == SQLITE_ROW {
            let applied: Int? = sqlite3_column_type(stmt, 13) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 13))
            rows.append((
                runId: columnString(stmt, 0),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                modelName: columnString(stmt, 2),
                thinkingLevel: columnString(stmt, 3),
                triggerReason: columnString(stmt, 4),
                sampleCount: Int(sqlite3_column_int(stmt, 5)),
                policyVersion: Int(sqlite3_column_int(stmt, 6)),
                summary: columnString(stmt, 7),
                reportJSON: columnString(stmt, 8),
                reportPath: columnString(stmt, 9),
                backlogPath: columnString(stmt, 10),
                digestSent: sqlite3_column_int(stmt, 11) != 0,
                proposalStatus: columnString(stmt, 12),
                appliedVersion: applied
            ))
        }
        return rows
    }

    public func lastAutoEvolutionRunAt() -> Date? {
        lock.lock()
        defer { lock.unlock() }
        guard let db = try? ensureOpenLocked() else { return nil }
        let sql = "SELECT MAX(created_at) FROM evolution_runs WHERE trigger_reason LIKE 'auto%';"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL else {
            return nil
        }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }

    private func lastEvolutionRunAtLocked(db: OpaquePointer) -> Date? {
        let sql = "SELECT MAX(created_at) FROM evolution_runs;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL else {
            return nil
        }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }

    private func pruneLocked(db: OpaquePointer) {
        let cutoff = Date().addingTimeInterval(-30.0 * 86400.0).timeIntervalSince1970
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM prediction_events WHERE shown_at < ?;", -1, &stmt, nil) == SQLITE_OK, let stmt {
            sqlite3_bind_double(stmt, 1, cutoff)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
        let trimSQL = """
        DELETE FROM prediction_events
        WHERE event_id NOT IN (
            SELECT event_id FROM prediction_events ORDER BY shown_at DESC LIMIT 2000
        );
        """
        sqlite3_exec(db, trimSQL, nil, nil, nil)
        sqlite3_exec(db, """
        DELETE FROM gate_events WHERE ts < \(cutoff)
        OR rowid IN (SELECT rowid FROM gate_events ORDER BY ts DESC, rowid DESC LIMIT -1 OFFSET 2000);
        """, nil, nil, nil)
    }

    private func bindOptionalInt(_ stmt: OpaquePointer, _ index: Int32, _ value: Int?) {
        if let value {
            sqlite3_bind_int(stmt, index, Int32(max(0, value)))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnOptionalInt(_ stmt: OpaquePointer, _ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int(stmt, index))
    }

    private func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cStr)
    }

    private func columnOptionalString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }
}

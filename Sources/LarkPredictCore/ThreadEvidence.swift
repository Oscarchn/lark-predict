import Foundation

/// Decides whether the lines on screen and the messages of a Feishu thread are the same thread.
/// Every thread of a chat has the same title, so the message text is the only thing that tells them apart.
struct ThreadEvidence {
    struct Score: Comparable {
        let messages: Int
        let weight: Int

        static let none = Score(messages: 0, weight: 0)
        static func < (lhs: Score, rhs: Score) -> Bool { (lhs.messages, lhs.weight) < (rhs.messages, rhs.weight) }
    }

    /// Below this a text is too common to compare: 4 Chinese characters or 8 Latin letters.
    private static let minWeight = 8
    /// From this on a single text is distinctive on its own: 10 Chinese characters or 20 Latin letters.
    private static let distinctiveWeight = 20

    private let lines: Set<String>

    /// `names` are people's names that may show up as lines of their own above their messages.
    init(visibleLines: [String], names: Set<String> = []) {
        let nameKeys = Set(names.flatMap { ContextProvider.singlePersonNameVariants($0) + [$0] }
            .map { ReplyScopeClassifier.normalizeForSimilarity($0) })
        lines = Set(visibleLines.compactMap { line in
            guard !AXTextCleaner.isLikelyBilingualSenderHeader(line) else { return nil }
            return Self.comparable(line)
        }).subtracting(nameKeys)
    }

    /// How much of the screen these messages explain. Good for ranking, not enough to accept a thread.
    func score(bodies: [String]) -> Score {
        let match = compare(bodies)
        return Score(messages: match.messages, weight: match.weight)
    }

    /// Two different messages must be on screen, or a distinctive text when there is nothing else to compare.
    func confirms(bodies: [String]) -> Bool {
        let match = compare(bodies)
        if match.messages >= 2 { return true }
        return match.weight >= Self.distinctiveWeight && (match.bodyCount == 1 || match.lineCount == lines.count)
    }

    private func compare(_ bodies: [String]) -> (messages: Int, weight: Int, lineCount: Int, bodyCount: Int) {
        let texts = Set(bodies.compactMap(Self.comparable))
        var matchedLines = 0
        var matchedBodies = Set<String>()
        var weight = 0
        for line in lines {
            let best = texts.compactMap { body -> (body: String, weight: Int)? in
                if body.contains(line) { return (body, Self.weight(line)) }
                if line.contains(body) { return (body, Self.weight(body)) }
                return nil
            }.max { ($0.weight, $0.body) < ($1.weight, $1.body) }
            guard let best else { continue }
            matchedLines += 1
            matchedBodies.insert(best.body)
            weight += best.weight
        }
        return (min(matchedLines, matchedBodies.count), weight, matchedLines, texts.count)
    }

    private static func comparable(_ raw: String) -> String? {
        // The API returns links and mentions as markup, the screen shows only their text.
        let text = AXTextCleaner.stripInvisible(raw)
            .replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        guard !ReplyScopeClassifier.isNonTextPlaceholder(text),
              !AXTextCleaner.isGenericAcknowledgement(text),
              !(text.hasPrefix("@") && !text.contains(" ") && text.count <= 20) else { return nil }
        let normalized = ReplyScopeClassifier.normalizeForSimilarity(text)
        return weight(normalized) >= minWeight ? normalized : nil
    }

    private static func weight(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1.isASCII && !("0"..."9").contains($1) ? 1 : 2) }
    }
}

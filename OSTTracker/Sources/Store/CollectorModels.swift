import Foundation

nonisolated struct CollectorOCRLine: Codable, Sendable, Hashable {
    var text: String
    var x: Double
    var y: Double  // top-left normalized coordinates
    var width: Double
    var height: Double
    var confidence: Double
}
nonisolated struct CollectorParsedRating: Codable, Sendable, Equatable {
    var score: Double?
    var reason: String
    var clear: Bool
}
nonisolated enum CollectorRatingParser {
    static func parse(_ source: String) -> CollectorParsedRating {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let number = #"(\d{1,2}(?:\.\d{1,2})?)"#
        func values(_ pattern: String) -> [Double] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
            let ns = text as NSString
            return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
                guard $0.numberOfRanges > 1 else { return nil }; return Double(ns.substring(with: $0.range(at: 1)))
            }
        }
        var candidates = values("^\\s*" + number + "\\s*$")
        candidates += values(#"(?<![\d.])"# + number + #"\s*(?:/\s*10\b|out\s+of\s+10\b)"#)
        candidates += values(#"\b(?:rating(?:\s+it)?|rate(?:\s+it)?|score|give(?:\s+it)?|solid)\s*(?:is\s*)?[:=]?\s*"# + number + #"\b"#)
        let distinct = Set(candidates)
        guard distinct.count == 1, let score = distinct.first, score.isFinite, (0...10).contains(score) else {
            return CollectorParsedRating(score: nil, reason: distinct.count > 1 ? "Conflicting rating expressions" : candidates.isEmpty ? "No unambiguous rating expression" : "Score outside 0–10", clear: false)
        }
        return CollectorParsedRating(score: score, reason: "Explicit rating expression", clear: true)
    }
}

nonisolated enum CollectorIdentityMatcher {
    struct Match: Equatable, Sendable { var personID: Int?; var certain: Bool; var candidates: [Int] }
    static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@"))
    }
    static func match(_ username: String, people: [Person]) -> Match {
        let key = normalize(username)
        let exact = people.filter { person in ([person.instagramUsername].compactMap { $0 } + person.instagramAliases).map(normalize).contains(key) }
        if exact.count == 1 { return Match(personID: exact[0].id, certain: true, candidates: [exact[0].id]) }
        if exact.count > 1 { return Match(personID: nil, certain: false, candidates: exact.map(\.id)) }
        let nearby = people.filter { person in
            ([person.instagramUsername].compactMap { $0 } + person.instagramAliases).contains { distance(normalize($0), key) <= 1 }
        }
        return Match(personID: nil, certain: false, candidates: nearby.map(\.id))
    }
    static func distance(_ a: String, _ b: String) -> Int {
        let lhs = Array(a), rhs = Array(b)
        if abs(lhs.count - rhs.count) > 1 { return 2 }
        var prior = Array(0...rhs.count)
        for (i, left) in lhs.enumerated() {
            var current = [i + 1]
            for (j, right) in rhs.enumerated() { current.append(min(current[j] + 1, prior[j + 1] + 1, prior[j] + (left == right ? 0 : 1))) }
            prior = current
        }
        return prior.last ?? lhs.count
    }
}

nonisolated struct PostedBatchSnapshot: Codable, Identifiable, Sendable {
    var id = UUID()
    var ranking: String
    var createdAt = Date()
    var batch: Int
    var ostIDs: [Int]  // captured from existing BatchGroup.slots, never independently randomized
    var titles: [String]
    func ostID(slot: Int) -> Int? { ostIDs.indices.contains(slot - 1) ? ostIDs[slot - 1] : nil }
    func matches(_ group: BatchGroup) -> Bool { ostIDs == group.slots.sorted { $0.slot < $1.slot }.map(\.ost.id) }
}
nonisolated struct CollectorObservation: Codable, Identifiable, Sendable {
    var id = UUID()
    var frameID: UUID
    var username: String
    var response: String
    var personID: Int?
    var ostID: Int?
    var score: Double?
    var confident: Bool
    var reason: String
    var audioVerified: Bool? = nil
    var crop: [Double]
    var screenshot: String
    var approved = false
    var dismissed = false
    var imported = false
    var previousScore: Double?
    var expectedScore: Double?
    var importedScore: Double?
    var snapshotID: UUID
    var dedupKey: String { "\(ostID.map(String.init) ?? frameID.uuidString)|\(CollectorIdentityMatcher.normalize(username))|\(response.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())" }
}
nonisolated struct CollectorExtractedRow: Sendable {
    var username: String
    var response: String
    var bounds: [Double]
    var confidence: Double
}
nonisolated enum CollectorOCRParser {
    static func story(_ lines: [CollectorOCRLine]) -> (batch: Int, slot: Int)? {
        let text = lines.sorted { $0.y < $1.y }.map(\.text).joined(separator: " ") as NSString
        guard let regex = try? NSRegularExpression(pattern: #"\bBatch\s*(\d+)\s*[·.\-:]*\s*OST\s*(\d+)\b"#, options: .caseInsensitive),
              let match = regex.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)),
              let batch = Int(text.substring(with: match.range(at: 1))), let slot = Int(text.substring(with: match.range(at: 2))), batch > 0, slot > 0 else { return nil }
        return (batch, slot)
    }
    static func rows(_ lines: [CollectorOCRLine], people: [Person]) -> [CollectorExtractedRow] {
        let ignored: Set<String> = ["responses", "response", "replies", "questions", "question", "instagram", "viewers", "activity", "send", "back", "close", "done", "search", "share", "seen", "reply"]
        let aliases = Set(people.flatMap { [$0.instagramUsername].compactMap { $0 } + $0.instagramAliases }.map(CollectorIdentityMatcher.normalize))
        let sorted = lines.filter { $0.y > 0.12 && $0.y < 0.95 && $0.confidence >= 0.3 }.sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }
        var result: [CollectorExtractedRow] = []
        var anchor: CollectorOCRLine?
        var username = ""
        var parts: [String] = []
        func flush() {
            if let anchor, !parts.isEmpty {
                result.append(CollectorExtractedRow(username: username, response: parts.joined(separator: " "), bounds: [max(0, anchor.x - 0.03), max(0, anchor.y - 0.01), min(1 - anchor.x, max(anchor.width, 0.8)), min(0.18, 1 - anchor.y)], confidence: anchor.confidence))
            }
        }
        for line in sorted {
            let pieces = line.text.split(maxSplits: 1, whereSeparator: { $0 == ":" || $0.isWhitespace }).map(String.init)
            let token = CollectorIdentityMatcher.normalize(pieces.first ?? "")
            let valid = token.range(of: #"^[a-z0-9._]{1,30}$"#, options: .regularExpression) != nil && token.range(of: #"[a-z]"#, options: .regularExpression) != nil
            let known = aliases.contains(token)
            // A lone word right under a username that has no reply yet is that reply ("banger", "mid").
            let awaitingReply = anchor != nil && parts.isEmpty
            let isUsername = valid && !ignored.contains(token)
                && (known || line.text.hasPrefix("@") || (pieces.count == 1 && line.y > 0.2 && !awaitingReply))
            if isUsername {
                flush(); anchor = line; username = token; parts = pieces.count > 1 ? [pieces[1]] : []
            } else if let existing = anchor, line.y - existing.y < 0.16, abs(line.x - existing.x) < 0.45 {
                parts.append(line.text)
            }
        }
        flush()
        return result
    }
}
nonisolated struct CollectorScrollTracker: Sendable {
    private(set) var attempts = 0
    private var previous = ""
    private var unchanged = 0
    mutating func observe(_ fingerprint: String, loading: Bool, inputVerified: Bool, maximum: Int = 40) -> String {
        attempts += 1
        unchanged = inputVerified && fingerprint == previous && !loading ? unchanged + 1 : 0
        previous = fingerprint
        if attempts >= maximum { return "incomplete" }
        if inputVerified && unchanged >= 3 { return "end_candidate" }
        return "continue"
    }
}

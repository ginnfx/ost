// What a score box holds while being edited. Only text the user changed is ever
// saved, so a box that merely loses focus cannot write an old score back over a
// newer one that arrived from sync.

import Foundation

nonisolated struct RatingDraft: Equatable {
    enum Commit: Equatable {
        case unchanged
        case save(Double?)
    }

    var text = ""
    private var loaded = ""

    private var isEdited: Bool { text != loaded }

    mutating func load(_ score: Double?) {
        text = score?.scoreLabel ?? ""
        loaded = text
    }

    mutating func scoreChanged(to score: Double?, isFocused: Bool) {
        if !isFocused || !isEdited { load(score) }
    }

    mutating func commit(current score: Double?) -> Commit {
        guard isEdited else {
            load(score)
            return .unchanged
        }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            load(nil)
            return score == nil ? .unchanged : .save(nil)
        }
        guard let value = Double(trimmed.replacingOccurrences(of: ",", with: ".")), value.isFinite else {
            load(score) // junk input: revert
            return .unchanged
        }
        let clamped = (min(10, max(0, value)) * 100).rounded() / 100
        load(clamped)
        return clamped == score ? .unchanged : .save(clamped)
    }
}

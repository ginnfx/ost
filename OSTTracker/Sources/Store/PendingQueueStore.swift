// Unsent competition ratings, stored per account so signing out keeps them and
// another account signing in cannot overwrite them.

import Foundation

nonisolated struct PendingQueueStore {
    let defaults: UserDefaults

    private static let legacyKey = "ost.competition.pending-ratings"

    static func key(_ userID: String) -> String { "\(legacyKey).\(userID)" }

    func save(_ data: Data, userID: String) {
        defaults.set(data, forKey: Self.key(userID))
    }

    func load(userID: String) -> Data? {
        if let data = defaults.data(forKey: Self.key(userID)) { return data }
        // Earlier builds used one shared key with the owner recorded inside.
        guard let legacy = defaults.data(forKey: Self.legacyKey),
              let object = try? JSONSerialization.jsonObject(with: legacy) as? [String: Any],
              object["userId"] as? String == userID else { return nil }
        save(legacy, userID: userID)
        defaults.removeObject(forKey: Self.legacyKey)
        return legacy
    }
}

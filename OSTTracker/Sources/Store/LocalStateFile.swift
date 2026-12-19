// Loading the on-device library. Only a file that does not exist means a fresh
// install: an unreadable one holds data, so it must never be treated as an
// empty library (which would then be saved over it and synced).

import Foundation

nonisolated struct LocalStateError: LocalizedError, CustomStringConvertible {
    let detail: String

    var errorDescription: String? {
        "The library on this device couldn't be read (\(detail)). Nothing was changed or synced. "
            + "Try again, or restore a backup from Settings."
    }
    var description: String { errorDescription ?? detail }
}

nonisolated enum LocalStateFile {
    enum State {
        case missing
        case loaded([String: Any])
        case damaged(LocalStateError)
    }

    static func load(_ url: URL) -> State {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            return .damaged(LocalStateError(detail: error.localizedDescription))
        }
        guard let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (document["version"] as? NSNumber)?.intValue == 1,
              document["tables"] is [String: [[String: Any]]] else {
            return .damaged(LocalStateError(detail: "the file is damaged or from a newer version"))
        }
        return .loaded(document)
    }

    /// Copy a damaged file aside before anything overwrites it.
    @discardableResult
    static func preserve(_ url: URL, date: Date = .now) throws -> URL {
        let name = "\(url.deletingPathExtension().lastPathComponent).damaged-\(Int(date.timeIntervalSince1970))-\(UUID().uuidString.prefix(4))"
        let copy = url.deletingLastPathComponent().appending(path: "\(name).\(url.pathExtension)")
        try FileManager.default.copyItem(at: url, to: copy)
        return copy
    }
}

// Names for archived original videos. A retry must land on the same file for the
// same video, whatever order the server lists them in.

import CryptoKit
import Foundation

nonisolated enum CompetitionArchiveFiles {
    private static let prefix = "original-"

    /// Signed URLs change on every request; the storage path does not.
    static func originalFilename(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let suffix = url.pathExtension.isEmpty ? "bin" : url.pathExtension
        return "\(prefix)\(digest).\(suffix)"
    }

    /// Every original saved so far, including by an earlier partly failed attempt.
    static func originals(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(prefix) }
            .sorted()
    }
}

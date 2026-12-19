#if os(macOS)
import Foundation

/// The association between a roster entry and its converted file stays local
/// to this Mac. In particular, the absolute Desktop path is never stored in
/// OST metadata or synchronized to other devices.
enum ConvertedMediaLibrary {
    private static let keyPrefix = "ost.convertedMedia.localPath."

    static var outputDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Desktop", directoryHint: .isDirectory)
            .appending(path: "OST Conversions", directoryHint: .isDirectory)
    }

    static func url(for ostID: Int, title: String, source: String?,
                    defaults: UserDefaults = .standard) -> URL? {
        guard let path = defaults.string(forKey: keyPrefix + String(ostID)),
              isRegistered(ostID, title: title, source: source, in: defaults) else { return nil }
        let url = URL(fileURLWithPath: path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func register(_ url: URL, for ostID: Int, title: String, source: String?,
                         defaults: UserDefaults = .standard) {
        defaults.set(url.path, forKey: keyPrefix + String(ostID))
        defaults.set(title, forKey: titleKey(ostID))
        defaults.set(source ?? "", forKey: sourceKey(ostID))
    }

    /// OST ids restart between rounds, so the id alone can name an older
    /// round's video. Only a title and source match is moved, and to the Trash.
    @discardableResult
    static func remove(
        ostID: Int, title: String, source: String?,
        defaults: UserDefaults = .standard,
        directory: URL = outputDirectory,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) -> Bool {
        guard isRegistered(ostID, title: title, source: source, in: defaults) else { return true }
        if let path = defaults.string(forKey: keyPrefix + String(ostID)) {
            let mediaURL = URL(fileURLWithPath: path).standardizedFileURL
            if mediaURL.deletingLastPathComponent().path == directory.standardizedFileURL.path,
               FileManager.default.fileExists(atPath: mediaURL.path) {
                do { try trash(mediaURL) } catch { return false }
            }
        }
        defaults.removeObject(forKey: keyPrefix + String(ostID))
        defaults.removeObject(forKey: titleKey(ostID))
        defaults.removeObject(forKey: sourceKey(ostID))
        return true
    }

    private static func isRegistered(_ ostID: Int, title: String, source: String?,
                                     in defaults: UserDefaults) -> Bool {
        defaults.string(forKey: titleKey(ostID)) == title
            && defaults.string(forKey: sourceKey(ostID)) == (source ?? "")
    }

    private static func titleKey(_ ostID: Int) -> String { keyPrefix + "title." + String(ostID) }
    private static func sourceKey(_ ostID: Int) -> String { keyPrefix + "source." + String(ostID) }
}
#endif

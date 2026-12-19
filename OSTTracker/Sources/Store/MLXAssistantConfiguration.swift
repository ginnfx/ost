import Foundation

nonisolated enum MLXAssistantConfiguration {
    static let modelID = "mlx-community/Qwen3.5-9B-4bit"
    static let revision = "8b2b98c"
    static let directoryKey = "ost.ai.mlxDirectory"
    static let smallDirectoryKey = "ost.ai.mlx4bDirectory"
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "OSTTracker/Models/Qwen3.5-9B-4bit", directoryHint: .isDirectory)
    }
    static var directory: URL {
        let saved = UserDefaults.standard.string(forKey: directoryKey) ?? ""
        return saved.isEmpty ? defaultDirectory : URL(fileURLWithPath: (saved as NSString).expandingTildeInPath, isDirectory: true)
    }
    static func isInstalled(at directory: URL = MLXAssistantConfiguration.directory) -> Bool {
        let files = ["config.json", "tokenizer.json", "tokenizer_config.json", "model.safetensors.index.json", "ost-model-manifest.json"]
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: directory.appending(path: $0).path) }),
              let data = try? Data(contentsOf: directory.appending(path: "ost-model-manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = manifest["files"] as? [String: [String: Any]] else { return false }
        return records.allSatisfy { name, record in
            guard let size = record["size"] as? Int,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: directory.appending(path: name).path),
                  let actual = attributes[.size] as? NSNumber else { return false }
            return actual.intValue == size
        }
    }
}

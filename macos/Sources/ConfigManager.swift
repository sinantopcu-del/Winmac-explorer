import Foundation

struct PinnedFolder: Codable {
    var name: String
    var path: String
    var icon: String
}

struct AppConfig: Codable {
    var roots: [String]
    var excludes: [String]
    var include_hidden: Bool
    var pinned: [PinnedFolder]
    var max_content_search_bytes: Int
    var theme: String
}

final class ConfigManager {
    private let configURL: URL
    private let lock = NSLock()
    private var config: AppConfig

    static let defaultExcludes: [String] = [
        ".git",
        "node_modules",
        "__pycache__",
        ".venv",
        "venv",
        ".Trash",
        "Library/Caches",
        "Library/Logs",
        "Library/Developer/CoreSimulator",
        "System/Volumes/Data/.Spotlight-V100",
        ".Spotlight-V100",
        ".fseventsd",
    ]

    init(dataDirectory: URL) {
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        self.configURL = dataDirectory.appendingPathComponent("config.json")
        self.config = ConfigManager.loadOrCreate(from: configURL)
    }

    private static func defaultRoots() -> [String] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var roots = [home]
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: "/Applications", isDirectory: &isDir), isDir.boolValue {
            roots.append("/Applications")
        }
        if let entries = try? fm.contentsOfDirectory(atPath: "/Volumes") {
            for entry in entries.sorted() {
                let full = "/Volumes/\(entry)"
                let attrs = try? fm.attributesOfItem(atPath: full)
                let type = attrs?[.type] as? FileAttributeType
                if type == .typeDirectory {
                    roots.append(full)
                }
            }
        }
        return roots
    }

    private static func defaultPins() -> [PinnedFolder] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let candidates: [(String, String, String)] = [
            ("Masaüstü", "Desktop", "desktop"),
            ("İndirilenler", "Downloads", "downloads"),
            ("Belgeler", "Documents", "documents"),
            ("Resimler", "Pictures", "pictures"),
            ("Müzik", "Music", "music"),
            ("Videolar", "Movies", "videos"),
        ]
        var pins: [PinnedFolder] = []
        for (label, folder, icon) in candidates {
            let p = home.appendingPathComponent(folder).path
            if fm.fileExists(atPath: p) {
                pins.append(PinnedFolder(name: label, path: p, icon: icon))
            }
        }
        return pins
    }

    private static func makeDefault() -> AppConfig {
        AppConfig(
            roots: defaultRoots(),
            excludes: defaultExcludes,
            include_hidden: false,
            pinned: defaultPins(),
            max_content_search_bytes: 512 * 1024,
            theme: "dark"
        )
    }

    private static func loadOrCreate(from url: URL) -> AppConfig {
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) {
            return decoded
        }
        let defaults = makeDefault()
        saveRaw(defaults, to: url)
        return defaults
    }

    private static func saveRaw(_ cfg: AppConfig, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(cfg) {
            let tmp = url.appendingPathExtension("tmp")
            try? data.write(to: tmp, options: .atomic)
            _ = try? FileManager.default.replaceItemAt(url, withItemAt: tmp)
        }
    }

    func get() -> AppConfig {
        lock.lock()
        defer { lock.unlock() }
        return config
    }

    func update(patch: [String: Any]) -> AppConfig {
        lock.lock()
        defer { lock.unlock() }

        if let rawRoots = patch["roots"] as? [String] {
            let fm = FileManager.default
            var seen = Set<String>()
            var cleaned: [String] = []
            for raw in rawRoots {
                let expanded = NSString(string: raw).expandingTildeInPath
                let abs = URL(fileURLWithPath: expanded).standardizedFileURL.path
                if !seen.contains(abs), fm.fileExists(atPath: abs) {
                    seen.insert(abs)
                    cleaned.append(abs)
                }
            }
            config.roots = cleaned
        }

        if let excludes = patch["excludes"] as? [String] {
            config.excludes = excludes
        }
        if let hidden = patch["include_hidden"] as? Bool {
            config.include_hidden = hidden
        }
        if let maxBytes = patch["max_content_search_bytes"] as? Int {
            config.max_content_search_bytes = maxBytes
        }
        if let theme = patch["theme"] as? String {
            config.theme = theme
        }
        if let rawPins = patch["pinned"] as? [[String: Any]] {
            var newPins: [PinnedFolder] = []
            for item in rawPins {
                if let name = item["name"] as? String,
                   let path = item["path"] as? String {
                    let icon = (item["icon"] as? String) ?? "folder"
                    newPins.append(PinnedFolder(name: name, path: path, icon: icon))
                }
            }
            config.pinned = newPins
        }

        ConfigManager.saveRaw(config, to: configURL)
        return config
    }
}

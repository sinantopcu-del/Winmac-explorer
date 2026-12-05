import Foundation

enum FileTypes {
    static let kindExtensions: [String: Set<String>] = [
        "image": [
            "png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "ico",
            "heic", "heif", "tiff", "tif", "raw", "cr2", "nef", "avif",
        ],
        "video": [
            "mp4", "mov", "mkv", "avi", "webm", "wmv", "flv", "m4v", "mpeg", "mpg",
        ],
        "audio": [
            "mp3", "wav", "flac", "aac", "ogg", "m4a", "wma", "aiff", "opus",
        ],
        "doc": [
            "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf",
            "md", "markdown", "csv", "tsv", "pages", "numbers", "key", "odt", "ods", "epub",
        ],
        "code": [
            "py", "js", "jsx", "ts", "tsx", "html", "htm", "css", "scss", "json",
            "yaml", "yml", "toml", "xml", "sql", "sh", "bash", "zsh", "swift",
            "go", "rs", "c", "cpp", "h", "hpp", "java", "kt", "rb", "php", "env",
            "ini", "cfg", "conf", "log",
        ],
        "archive": [
            "zip", "tar", "gz", "bz2", "xz", "7z", "rar", "dmg", "iso", "pkg",
        ],
        "app": ["app", "exe", "msi", "deb"],
    ]

    static let extToKind: [String: String] = {
        var map: [String: String] = [:]
        for (kind, exts) in kindExtensions {
            for ext in exts {
                map[ext] = kind
            }
        }
        return map
    }()

    static let kindLabelsTR: [String: String] = [
        "folder": "Dosya Klasörü",
        "image": "Resim",
        "video": "Video",
        "audio": "Ses",
        "doc": "Belge",
        "code": "Kod / Metin",
        "archive": "Arşiv",
        "app": "Uygulama",
        "other": "Dosya",
    ]

    static let textPreviewExts: Set<String> = {
        var set = kindExtensions["code"] ?? []
        set.formUnion(["txt", "md", "markdown", "csv", "tsv", "rtf", "gitignore", "dockerfile"])
        return set
    }()

    static func fileExtension(for name: String) -> String {
        guard !name.hasPrefix("."), let dotIdx = name.lastIndex(of: ".") else {
            return ""
        }
        let after = name.index(after: dotIdx)
        guard after < name.endIndex else { return "" }
        return String(name[after...]).lowercased()
    }

    static func classifyKind(ext: String, isDir: Bool) -> String {
        if isDir {
            return ext.lowercased() == "app" ? "app" : "folder"
        }
        let clean = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return extToKind[clean] ?? "other"
    }

    static func humanTypeLabel(ext: String, isDir: Bool) -> String {
        let kind = classifyKind(ext: ext, isDir: isDir)
        if kind == "folder" {
            return kindLabelsTR["folder"] ?? "Dosya Klasörü"
        }
        if !ext.isEmpty {
            let base = kindLabelsTR[kind] ?? "Dosya"
            return "\(ext.uppercased()) \(base)"
        }
        return kindLabelsTR[kind] ?? "Dosya"
    }
}

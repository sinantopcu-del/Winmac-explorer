import AppKit
import Foundation
import UniformTypeIdentifiers

enum FsError: LocalizedError {
    case notFound(String)
    case notDirectory(String)
    case alreadyExists(String)
    case permissionDenied(String)
    case badRequest(String)

    var errorDescription: String? {
        switch self {
        case .notFound(let msg),
             .notDirectory(let msg),
             .alreadyExists(let msg),
             .permissionDenied(let msg),
             .badRequest(let msg):
            return msg
        }
    }

    var httpStatus: Int {
        switch self {
        case .notFound: return 404
        case .notDirectory, .badRequest: return 400
        case .alreadyExists: return 409
        case .permissionDenied: return 403
        }
    }
}

enum FsOps {
    static func normalizePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return FileManager.default.homeDirectoryForCurrentUser.path
        }
        let expanded = NSString(string: trimmed).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    static func buildBreadcrumbs(path: String) -> [[String: String]] {
        let absPath = URL(fileURLWithPath: path).standardizedFileURL.path
        if absPath == "/" {
            return [["name": "Macintosh HD", "path": "/"]]
        }
        var crumbs: [[String: String]] = [["name": "Macintosh HD", "path": "/"]]
        let parts = absPath.split(separator: "/").map(String.init)
        var acc = ""
        for part in parts {
            acc += "/" + part
            crumbs.append(["name": part, "path": acc])
        }
        return crumbs
    }

    static func mimeType(for path: String) -> String {
        let ext = FileTypes.fileExtension(for: URL(fileURLWithPath: path).lastPathComponent)
        if !ext.isEmpty, let ut = UTType(filenameExtension: ext), let mime = ut.preferredMIMEType {
            return mime
        }
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js": return "application/javascript; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "md", "txt", "log", "py", "swift": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }

    static func listDrives() -> [[String: Any]] {
        let fm = FileManager.default
        var drives: [[String: Any]] = []
        var seen = Set<String>()

        func addDrive(name: String, path: String, kind: String) {
            guard !seen.contains(path), fm.fileExists(atPath: path) else { return }
            seen.insert(path)
            var total: Int64 = 0
            var free: Int64 = 0
            var used: Int64 = 0
            if let vals = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
                if let t = vals.volumeTotalCapacity { total = Int64(t) }
                if let f = vals.volumeAvailableCapacityForImportantUsage {
                    free = f
                } else if let f2 = vals.volumeAvailableCapacity {
                    free = Int64(f2)
                }
                used = max(0, total - free)
            }
            drives.append([
                "name": name,
                "path": path,
                "kind": kind,
                "total": total,
                "used": used,
                "free": free,
            ])
        }

        let home = fm.homeDirectoryForCurrentUser
        addDrive(name: "Macintosh HD", path: "/", kind: "system")
        addDrive(name: "Ana Klasör (\(home.lastPathComponent))", path: home.path, kind: "home")
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: "/Applications", isDirectory: &isDir), isDir.boolValue {
            addDrive(name: "Uygulamalar", path: "/Applications", kind: "apps")
        }

        if let entries = try? fm.contentsOfDirectory(atPath: "/Volumes") {
            for entry in entries.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
                let full = "/Volumes/\(entry)"
                let attrs = try? fm.attributesOfItem(atPath: full)
                if (attrs?[.type] as? FileAttributeType) == .typeDirectory {
                    addDrive(name: entry, path: full, kind: "volume")
                }
            }
        }
        return drives
    }

    static func listSubfolders(path: String, includeHidden: Bool) throws -> [[String: Any]] {
        let target = normalizePath(path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        guard let dir = opendir(target) else {
            throw FsError.permissionDenied("Klasör okunamadı: \(target)")
        }
        defer { closedir(dir) }

        var folders: [[String: Any]] = []
        while let entPtr = readdir(dir) {
            var ent = entPtr.pointee
            let name = withUnsafePointer(to: &ent.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            if !includeHidden && name.hasPrefix(".") { continue }
            if name.hasSuffix(".app") { continue }

            let fullPath = target == "/" ? "/\(name)" : "\(target)/\(name)"
            var st = stat()
            if lstat(fullPath, &st) != 0 { continue }
            guard (st.st_mode & S_IFMT) == S_IFDIR else { continue }

            var hasChildren = false
            if let subDir = opendir(fullPath) {
                while let subPtr = readdir(subDir) {
                    var subEnt = subPtr.pointee
                    let subName = withUnsafePointer(to: &subEnt.d_name) {
                        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                            String(cString: $0)
                        }
                    }
                    if subName == "." || subName == ".." { continue }
                    if !includeHidden && subName.hasPrefix(".") { continue }
                    if subName.hasSuffix(".app") { continue }
                    let subPath = "\(fullPath)/\(subName)"
                    var sst = stat()
                    if lstat(subPath, &sst) == 0, (sst.st_mode & S_IFMT) == S_IFDIR {
                        hasChildren = true
                        break
                    }
                }
                closedir(subDir)
            }

            folders.append([
                "name": name,
                "path": fullPath,
                "has_children": hasChildren,
            ])
        }

        folders.sort {
            ($0["name"] as? String ?? "").localizedCaseInsensitiveCompare($1["name"] as? String ?? "") == .orderedAscending
        }
        return folders
    }

    static func listDirectory(
        path: String,
        includeHidden: Bool,
        sortBy: String,
        sortDir: String
    ) throws -> [String: Any] {
        let target = normalizePath(path)
        var isDirObj: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target, isDirectory: &isDirObj) else {
            throw FsError.notFound("Yol bulunamadı: \(target)")
        }
        guard isDirObj.boolValue else {
            throw FsError.notDirectory("Klasör değil: \(target)")
        }

        guard let dir = opendir(target) else {
            throw FsError.permissionDenied("Bu klasöre erişim izni yok: \(target)")
        }
        defer { closedir(dir) }

        struct EntryRow {
            let dict: [String: Any]
            let nameLower: String
            let ext: String
            let isDir: Bool
            let size: Int64
            let mtime: Double
        }

        var folders: [EntryRow] = []
        var files: [EntryRow] = []

        while let entPtr = readdir(dir) {
            var ent = entPtr.pointee
            let name = withUnsafePointer(to: &ent.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            if !includeHidden && name.hasPrefix(".") { continue }

            let fullPath = target == "/" ? "/\(name)" : "\(target)/\(name)"
            var lst = stat()
            if lstat(fullPath, &lst) != 0 { continue }
            let isSymlink = (lst.st_mode & S_IFMT) == S_IFLNK

            var st = stat()
            var isDir = false
            if stat(fullPath, &st) == 0 {
                isDir = (st.st_mode & S_IFMT) == S_IFDIR
            } else {
                st = lst
                isDir = false
            }

            let ext = FileTypes.fileExtension(for: name)
            let kind = FileTypes.classifyKind(ext: ext, isDir: isDir)
            let size: Int64 = isDir ? 0 : Int64(st.st_size)
            let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
            let ctime = Double(st.st_ctimespec.tv_sec) + Double(st.st_ctimespec.tv_nsec) / 1e9

            let dict: [String: Any] = [
                "path": fullPath,
                "name": name,
                "parent": target,
                "ext": ext,
                "kind": kind,
                "type_label": FileTypes.humanTypeLabel(ext: ext, isDir: isDir),
                "is_dir": isDir,
                "is_symlink": isSymlink,
                "size": size,
                "mtime": mtime,
                "ctime": ctime,
                "hidden": name.hasPrefix("."),
            ]

            let row = EntryRow(dict: dict, nameLower: name.lowercased(), ext: ext, isDir: isDir, size: size, mtime: mtime)
            if isDir {
                folders.append(row)
            } else {
                files.append(row)
            }
        }

        let desc = sortDir.lowercased() == "desc"
        func comparator(_ a: EntryRow, _ b: EntryRow) -> Bool {
            let cmp: ComparisonResult
            switch sortBy {
            case "size":
                if a.size != b.size {
                    cmp = a.size < b.size ? .orderedAscending : .orderedDescending
                } else {
                    cmp = a.nameLower.compare(b.nameLower)
                }
            case "mtime":
                if a.mtime != b.mtime {
                    cmp = a.mtime < b.mtime ? .orderedAscending : .orderedDescending
                } else {
                    cmp = a.nameLower.compare(b.nameLower)
                }
            case "type":
                if a.ext != b.ext {
                    cmp = a.ext.compare(b.ext)
                } else {
                    cmp = a.nameLower.compare(b.nameLower)
                }
            default:
                cmp = a.nameLower.compare(b.nameLower)
            }
            return desc ? (cmp == .orderedDescending) : (cmp == .orderedAscending)
        }

        folders.sort(by: comparator)
        files.sort(by: comparator)
        let sortedItems = (folders + files).map { $0.dict }

        let parent: Any = target == "/" ? NSNull() : URL(fileURLWithPath: target).deletingLastPathComponent().path
        let folderName = target == "/" ? "Macintosh HD" : URL(fileURLWithPath: target).lastPathComponent

        return [
            "path": target,
            "parent": parent,
            "name": folderName,
            "breadcrumbs": buildBreadcrumbs(path: target),
            "count": sortedItems.count,
            "items": sortedItems,
        ]
    }

    static func getPreview(path: String, maxBytes: Int = 128 * 1024) throws -> [String: Any] {
        let target = normalizePath(path)
        var st = stat()
        guard stat(target, &st) == 0 else {
            throw FsError.notFound("Öğe bulunamadı: \(target)")
        }

        let url = URL(fileURLWithPath: target)
        let name = url.lastPathComponent.isEmpty ? target : url.lastPathComponent
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        let ext = FileTypes.fileExtension(for: name)
        let kind = FileTypes.classifyKind(ext: ext, isDir: isDir)
        let mime = mimeType(for: target)
        let size: Int64 = isDir ? 0 : Int64(st.st_size)
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        let ctime = Double(st.st_ctimespec.tv_sec) + Double(st.st_ctimespec.tv_nsec) / 1e9

        var info: [String: Any] = [
            "path": target,
            "name": name,
            "parent": url.deletingLastPathComponent().path,
            "ext": ext,
            "kind": kind,
            "type_label": FileTypes.humanTypeLabel(ext: ext, isDir: isDir),
            "is_dir": isDir,
            "size": size,
            "mtime": mtime,
            "ctime": ctime,
            "mime": mime,
            "preview_type": "none",
        ]

        if isDir {
            var folderCount = 0
            var fileCount = 0
            if let dir = opendir(target) {
                var i = 0
                while let entPtr = readdir(dir), i < 2000 {
                    var ent = entPtr.pointee
                    let eName = withUnsafePointer(to: &ent.d_name) {
                        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                            String(cString: $0)
                        }
                    }
                    if eName == "." || eName == ".." { continue }
                    i += 1
                    let full = target == "/" ? "/\(eName)" : "\(target)/\(eName)"
                    var est = stat()
                    if lstat(full, &est) == 0 {
                        if (est.st_mode & S_IFMT) == S_IFDIR { folderCount += 1 }
                        else { fileCount += 1 }
                    }
                }
                closedir(dir)
            }
            info["preview_type"] = "folder"
            info["folder_count"] = folderCount
            info["file_count"] = fileCount
            return info
        }

        if kind == "image" && !["heic", "heif", "raw", "cr2", "nef"].contains(ext) {
            info["preview_type"] = "image"
            return info
        }
        if ext == "pdf" {
            info["preview_type"] = "pdf"
            return info
        }
        if kind == "video" && ["mp4", "webm", "mov", "m4v"].contains(ext) {
            info["preview_type"] = "video"
            return info
        }
        if kind == "audio" {
            info["preview_type"] = "audio"
            return info
        }

        let isTextExt = FileTypes.textPreviewExts.contains(ext) || mime.hasPrefix("text/")
        if isTextExt || size <= 32 * 1024 {
            if let fh = FileHandle(forReadingAtPath: target) {
                defer { try? fh.close() }
                let raw = fh.readData(ofLength: maxBytes)
                if !raw.prefix(2048).contains(0) {
                    info["preview_type"] = "text"
                    info["text"] = String(decoding: raw, as: UTF8.self)
                    info["truncated"] = size > Int64(maxBytes)
                    return info
                }
            }
        }
        return info
    }

    private static func uniqueDest(in destDir: String, name: String) -> String {
        let fm = FileManager.default
        let candidate = URL(fileURLWithPath: destDir).appendingPathComponent(name).path
        if !fm.fileExists(atPath: candidate) { return candidate }
        let url = URL(fileURLWithPath: name)
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        var counter = 2
        while true {
            let altName = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            let alt = URL(fileURLWithPath: destDir).appendingPathComponent(altName).path
            if !fm.fileExists(atPath: alt) { return alt }
            counter += 1
        }
    }

    static func createFolder(parentDir: String, name: String, indexer: FileIndexer) throws -> [String: Any] {
        let parent = normalizePath(parentDir)
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        if cleanName.isEmpty { throw FsError.badRequest("Klasör adı boş olamaz.") }
        let dest = URL(fileURLWithPath: parent).appendingPathComponent(cleanName).path
        if FileManager.default.fileExists(atPath: dest) {
            throw FsError.alreadyExists("Bu isimde öğe zaten var: \(cleanName)")
        }
        try FileManager.default.createDirectory(atPath: dest, withIntermediateDirectories: false)
        indexer.upsertPath(dest)
        return ["path": dest, "name": cleanName]
    }

    static func createFile(parentDir: String, name: String, indexer: FileIndexer) throws -> [String: Any] {
        let parent = normalizePath(parentDir)
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        if cleanName.isEmpty { throw FsError.badRequest("Dosya adı boş olamaz.") }
        let dest = URL(fileURLWithPath: parent).appendingPathComponent(cleanName).path
        if FileManager.default.fileExists(atPath: dest) {
            throw FsError.alreadyExists("Bu isimde öğe zaten var: \(cleanName)")
        }
        guard FileManager.default.createFile(atPath: dest, contents: Data()) else {
            throw FsError.permissionDenied("Dosya oluşturulamadı: \(cleanName)")
        }
        indexer.upsertPath(dest)
        return ["path": dest, "name": cleanName]
    }

    static func renameItem(path: String, newName: String, indexer: FileIndexer) throws -> [String: Any] {
        let src = normalizePath(path)
        let cleanName = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        if cleanName.isEmpty { throw FsError.badRequest("Yeni ad boş olamaz.") }
        guard FileManager.default.fileExists(atPath: src) else {
            throw FsError.notFound("Öğe bulunamadı: \(src)")
        }
        let dest = URL(fileURLWithPath: src).deletingLastPathComponent().appendingPathComponent(cleanName).path
        if dest == src { return ["path": dest, "name": cleanName] }
        if FileManager.default.fileExists(atPath: dest) {
            throw FsError.alreadyExists("Hedef ad zaten mevcut: \(cleanName)")
        }
        try FileManager.default.moveItem(atPath: src, toPath: dest)
        indexer.removePath(src)
        indexer.upsertPath(dest)
        return ["path": dest, "name": cleanName]
    }

    static func copyItems(paths: [String], destDir: String, indexer: FileIndexer) throws -> [String] {
        let targetDir = normalizePath(destDir)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: targetDir, isDirectory: &isDir), isDir.boolValue else {
            throw FsError.notDirectory("Hedef klasör bulunamadı: \(targetDir)")
        }
        var created: [String] = []
        for raw in paths {
            let src = normalizePath(raw)
            guard FileManager.default.fileExists(atPath: src) else { continue }
            let name = URL(fileURLWithPath: src).lastPathComponent
            let dest = uniqueDest(in: targetDir, name: name)
            try FileManager.default.copyItem(atPath: src, toPath: dest)
            indexer.upsertPath(dest)
            created.append(dest)
        }
        return created
    }

    static func moveItems(paths: [String], destDir: String, indexer: FileIndexer) throws -> [String] {
        let targetDir = normalizePath(destDir)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: targetDir, isDirectory: &isDir), isDir.boolValue else {
            throw FsError.notDirectory("Hedef klasör bulunamadı: \(targetDir)")
        }
        var moved: [String] = []
        for raw in paths {
            let src = normalizePath(raw)
            guard FileManager.default.fileExists(atPath: src) else { continue }
            let parent = URL(fileURLWithPath: src).deletingLastPathComponent().path
            if parent == targetDir { continue }
            let name = URL(fileURLWithPath: src).lastPathComponent
            let dest = uniqueDest(in: targetDir, name: name)
            try FileManager.default.moveItem(atPath: src, toPath: dest)
            indexer.removePath(src)
            indexer.upsertPath(dest)
            moved.append(dest)
        }
        return moved
    }

    static func trashItems(paths: [String], indexer: FileIndexer) throws -> [String] {
        var trashed: [String] = []
        for raw in paths {
            let src = normalizePath(raw)
            guard src != "/", FileManager.default.fileExists(atPath: src) else { continue }
            try FileManager.default.trashItem(at: URL(fileURLWithPath: src), resultingItemURL: nil)
            indexer.removePath(src)
            trashed.append(src)
        }
        return trashed
    }

    static func openInMacOS(path: String, action: String) throws {
        let target = normalizePath(path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target, isDirectory: &isDir) else {
            throw FsError.notFound("Öğe bulunamadı: \(target)")
        }
        let url = URL(fileURLWithPath: target)
        DispatchQueue.main.async {
            if action == "reveal" {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else if action == "terminal" {
                let folder = isDir.boolValue ? target : url.deletingLastPathComponent().path
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                proc.arguments = ["-a", "Terminal", folder]
                try? proc.run()
            } else {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct FileEntryPayload {
    let path: String
    let name: String
    let parent: String
    let ext: String
    let kind: String
    let typeLabel: String
    let isDir: Bool
    let size: Int64
    let mtime: Double
    let ctime: Double
    let hidden: Bool

    func toDict() -> [String: Any] {
        [
            "path": path,
            "name": name,
            "parent": parent,
            "ext": ext,
            "kind": kind,
            "type_label": typeLabel,
            "is_dir": isDir,
            "size": size,
            "mtime": mtime,
            "ctime": ctime,
            "hidden": hidden,
        ]
    }
}

final class FileIndexer {
    private let configMgr: ConfigManager
    private let dbPath: String
    private let writeLock = NSLock()
    private let statusLock = NSLock()
    private var stopRequested = false

    private var scanning = false
    private var indexedCount = 0
    private var currentRoot = ""
    private var lastIndexedAt: Double? = nil
    private var lastDurationSec = 0.0
    private var errors = 0

    private static let hardSkipPaths: Set<String> = [
        "/dev",
        "/System/Volumes/Data/dev",
        "/net",
        "/home",
        "/private/var/vm",
        "/Volumes/Macintosh HD",
    ]

    init(configMgr: ConfigManager, dataDirectory: URL) {
        self.configMgr = configMgr
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        self.dbPath = dataDirectory.appendingPathComponent("index.db").path
        initDB()
        refreshCount()
    }

    private func openDB() -> OpaquePointer? {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(dbPath, &db, flags, nil) != SQLITE_OK {
            if db != nil { sqlite3_close(db) }
            return nil
        }
        sqlite3_busy_timeout(db, 30000)
        sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA temp_store=MEMORY;", nil, nil, nil)
        return db
    }

    private func initDB() {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let db = openDB() else { return }
        defer { sqlite3_close(db) }

        let sql = """
        CREATE TABLE IF NOT EXISTS files (
            path TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            name_lower TEXT NOT NULL,
            parent TEXT NOT NULL,
            ext TEXT NOT NULL,
            kind TEXT NOT NULL,
            is_dir INTEGER NOT NULL,
            size INTEGER NOT NULL,
            mtime REAL NOT NULL,
            ctime REAL NOT NULL,
            hidden INTEGER NOT NULL,
            scan_id INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_files_parent ON files(parent);
        CREATE INDEX IF NOT EXISTS idx_files_name_lower ON files(name_lower);
        CREATE INDEX IF NOT EXISTS idx_files_ext ON files(ext);
        CREATE INDEX IF NOT EXISTS idx_files_kind ON files(kind);
        CREATE INDEX IF NOT EXISTS idx_files_mtime ON files(mtime);
        CREATE INDEX IF NOT EXISTS idx_files_size ON files(size);
        CREATE INDEX IF NOT EXISTS idx_files_scan ON files(scan_id);

        CREATE VIRTUAL TABLE IF NOT EXISTS files_fts USING fts5(
            path UNINDEXED,
            name,
            tokenize='trigram'
        );
        """
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func refreshCount() {
        guard let db = openDB() else { return }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM files;", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW {
                let cnt = Int(sqlite3_column_int64(stmt, 0))
                statusLock.lock()
                indexedCount = cnt
                statusLock.unlock()
            }
        }
        sqlite3_finalize(stmt)
    }

    func getStatus() -> [String: Any] {
        statusLock.lock()
        defer { statusLock.unlock() }
        var out: [String: Any] = [
            "scanning": scanning,
            "indexed_count": indexedCount,
            "current_root": currentRoot,
            "last_duration_sec": lastDurationSec,
            "errors": errors,
        ]
        if let ts = lastIndexedAt {
            out["last_indexed_at"] = ts
        } else {
            out["last_indexed_at"] = NSNull()
        }
        return out
    }

    @discardableResult
    func startScan(forceRebuild: Bool = false) -> Bool {
        statusLock.lock()
        if scanning {
            statusLock.unlock()
            return false
        }
        stopRequested = false
        scanning = true
        errors = 0
        statusLock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.runScan(forceRebuild: forceRebuild)
        }
        return true
    }

    func stopScan() {
        statusLock.lock()
        stopRequested = true
        statusLock.unlock()
    }

    private func isStopped() -> Bool {
        statusLock.lock()
        defer { statusLock.unlock() }
        return stopRequested
    }

    private func shouldSkip(name: String, fullPath: String, excludes: [String], includeHidden: Bool) -> Bool {
        if !includeHidden && name.hasPrefix(".") { return true }
        if FileIndexer.hardSkipPaths.contains(fullPath) { return true }
        for ex in excludes where !ex.isEmpty {
            if ex.contains("/") {
                if fullPath.hasSuffix("/" + ex) || fullPath.contains("/" + ex + "/") {
                    return true
                }
            } else if name == ex {
                return true
            }
        }
        return false
    }

    private struct BatchRow {
        let path: String
        let name: String
        let nameLower: String
        let parent: String
        let ext: String
        let kind: String
        let isDir: Int32
        let size: Int64
        let mtime: Double
        let ctime: Double
        let hidden: Int32
        let scanId: Int64
    }

    private func flushBatch(_ batch: [BatchRow], db: OpaquePointer) {
        if batch.isEmpty { return }
        writeLock.lock()
        defer { writeLock.unlock() }

        sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil)

        let upsertSql = """
        INSERT INTO files (
            path, name, name_lower, parent, ext, kind,
            is_dir, size, mtime, ctime, hidden, scan_id
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(path) DO UPDATE SET
            name=excluded.name,
            name_lower=excluded.name_lower,
            parent=excluded.parent,
            ext=excluded.ext,
            kind=excluded.kind,
            is_dir=excluded.is_dir,
            size=excluded.size,
            mtime=excluded.mtime,
            ctime=excluded.ctime,
            hidden=excluded.hidden,
            scan_id=excluded.scan_id;
        """
        var upsertStmt: OpaquePointer?
        var delFtsStmt: OpaquePointer?
        var insFtsStmt: OpaquePointer?

        sqlite3_prepare_v2(db, upsertSql, -1, &upsertStmt, nil)
        sqlite3_prepare_v2(db, "DELETE FROM files_fts WHERE path = ?;", -1, &delFtsStmt, nil)
        sqlite3_prepare_v2(db, "INSERT INTO files_fts (path, name) VALUES (?, ?);", -1, &insFtsStmt, nil)

        for row in batch {
            if let s = upsertStmt {
                sqlite3_reset(s)
                sqlite3_bind_text(s, 1, row.path, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 2, row.name, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 3, row.nameLower, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 4, row.parent, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 5, row.ext, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(s, 6, row.kind, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int(s, 7, row.isDir)
                sqlite3_bind_int64(s, 8, row.size)
                sqlite3_bind_double(s, 9, row.mtime)
                sqlite3_bind_double(s, 10, row.ctime)
                sqlite3_bind_int(s, 11, row.hidden)
                sqlite3_bind_int64(s, 12, row.scanId)
                sqlite3_step(s)
            }
            if let d = delFtsStmt {
                sqlite3_reset(d)
                sqlite3_bind_text(d, 1, row.path, -1, SQLITE_TRANSIENT)
                sqlite3_step(d)
            }
            if let ins = insFtsStmt {
                sqlite3_reset(ins)
                sqlite3_bind_text(ins, 1, row.path, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(ins, 2, row.name, -1, SQLITE_TRANSIENT)
                sqlite3_step(ins)
            }
        }

        sqlite3_finalize(upsertStmt)
        sqlite3_finalize(delFtsStmt)
        sqlite3_finalize(insFtsStmt)
        sqlite3_exec(db, "COMMIT;", nil, nil, nil)
    }

    private static func realPath(of path: String) -> String {
        guard let ptr = realpath(path, nil) else { return path }
        defer { free(ptr) }
        return String(cString: ptr)
    }

    private func runScan(forceRebuild: Bool) {
        let started = Date().timeIntervalSince1970
        let scanId = Int64(started * 1000)
        let cfg = configMgr.get()

        guard let db = openDB() else {
            statusLock.lock()
            scanning = false
            statusLock.unlock()
            return
        }
        defer {
            sqlite3_close(db)
            statusLock.lock()
            scanning = false
            currentRoot = ""
            statusLock.unlock()
        }

        if forceRebuild {
            writeLock.lock()
            sqlite3_exec(db, "DELETE FROM files; DELETE FROM files_fts;", nil, nil, nil)
            writeLock.unlock()
        }

        var batch: [BatchRow] = []
        batch.reserveCapacity(1000)
        var seenCount = 0
        var errCount = 0
        var visitedDirs = Set<String>()
        let fm = FileManager.default

        for root in cfg.roots {
            if isStopped() { break }
            var rootIsDir: ObjCBool = false
            guard fm.fileExists(atPath: root, isDirectory: &rootIsDir), rootIsDir.boolValue else {
                continue
            }
            statusLock.lock()
            currentRoot = root
            statusLock.unlock()

            var stack = [URL(fileURLWithPath: root).standardizedFileURL.path]
            while let current = stack.popLast(), !isStopped() {
                let realCur = FileIndexer.realPath(of: current)
                if visitedDirs.contains(realCur) { continue }
                visitedDirs.insert(realCur)

                guard let dir = opendir(current) else {
                    errCount += 1
                    continue
                }
                defer { closedir(dir) }

                while let entPtr = readdir(dir), !isStopped() {
                    var ent = entPtr.pointee
                    let name = withUnsafePointer(to: &ent.d_name) {
                        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                            String(cString: $0)
                        }
                    }
                    if name == "." || name == ".." { continue }

                    let fullPath = current == "/" ? "/\(name)" : "\(current)/\(name)"
                    if shouldSkip(name: name, fullPath: fullPath, excludes: cfg.excludes, includeHidden: cfg.include_hidden) {
                        continue
                    }

                    var st = stat()
                    if lstat(fullPath, &st) != 0 {
                        errCount += 1
                        continue
                    }

                    let mode = st.st_mode & S_IFMT
                    let isDir = (mode == S_IFDIR)
                    let ext = FileTypes.fileExtension(for: name)
                    let kind = FileTypes.classifyKind(ext: ext, isDir: isDir)
                    let hidden: Int32 = name.hasPrefix(".") ? 1 : 0
                    let size: Int64 = isDir ? 0 : Int64(st.st_size)
                    let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
                    let ctime = Double(st.st_ctimespec.tv_sec) + Double(st.st_ctimespec.tv_nsec) / 1e9

                    batch.append(BatchRow(
                        path: fullPath,
                        name: name,
                        nameLower: name.lowercased(),
                        parent: current,
                        ext: ext,
                        kind: kind,
                        isDir: isDir ? 1 : 0,
                        size: size,
                        mtime: mtime,
                        ctime: ctime,
                        hidden: hidden,
                        scanId: scanId
                    ))
                    seenCount += 1

                    if isDir && ext != "app" {
                        stack.append(fullPath)
                    }

                    if batch.count >= 1000 {
                        flushBatch(batch, db: db)
                        batch.removeAll(keepingCapacity: true)
                        statusLock.lock()
                        indexedCount = max(indexedCount, seenCount)
                        errors = errCount
                        statusLock.unlock()
                    }
                }
            }
        }

        if !batch.isEmpty {
            flushBatch(batch, db: db)
            batch.removeAll()
        }

        if !isStopped() {
            writeLock.lock()
            var delFts: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM files_fts WHERE path IN (SELECT path FROM files WHERE scan_id != ?);", -1, &delFts, nil) == SQLITE_OK {
                sqlite3_bind_int64(delFts, 1, scanId)
                sqlite3_step(delFts)
            }
            sqlite3_finalize(delFts)

            var delFiles: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM files WHERE scan_id != ?;", -1, &delFiles, nil) == SQLITE_OK {
                sqlite3_bind_int64(delFiles, 1, scanId)
                sqlite3_step(delFiles)
            }
            sqlite3_finalize(delFiles)
            writeLock.unlock()
        }

        var totalCount = seenCount
        var cntStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM files;", -1, &cntStmt, nil) == SQLITE_OK {
            if sqlite3_step(cntStmt) == SQLITE_ROW {
                totalCount = Int(sqlite3_column_int64(cntStmt, 0))
            }
        }
        sqlite3_finalize(cntStmt)

        statusLock.lock()
        indexedCount = totalCount
        lastIndexedAt = Date().timeIntervalSince1970
        lastDurationSec = (Date().timeIntervalSince1970 - started).rounded(toPlaces: 2)
        errors = errCount
        statusLock.unlock()
    }

    func upsertPath(_ rawPath: String) {
        let absPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        var st = stat()
        if lstat(absPath, &st) != 0 {
            removePath(absPath)
            return
        }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        let url = URL(fileURLWithPath: absPath)
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent().path
        let ext = FileTypes.fileExtension(for: name)
        let kind = FileTypes.classifyKind(ext: ext, isDir: isDir)
        let hidden: Int32 = name.hasPrefix(".") ? 1 : 0
        let size: Int64 = isDir ? 0 : Int64(st.st_size)
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        let ctime = Double(st.st_ctimespec.tv_sec) + Double(st.st_ctimespec.tv_nsec) / 1e9
        let scanId = Int64(Date().timeIntervalSince1970 * 1000)

        guard let db = openDB() else { return }
        defer { sqlite3_close(db) }
        flushBatch([BatchRow(
            path: absPath,
            name: name,
            nameLower: name.lowercased(),
            parent: parent,
            ext: ext,
            kind: kind,
            isDir: isDir ? 1 : 0,
            size: size,
            mtime: mtime,
            ctime: ctime,
            hidden: hidden,
            scanId: scanId
        )], db: db)
        refreshCount()
    }

    func removePath(_ rawPath: String) {
        let absPath = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        let prefix = (absPath == "/" ? "/" : absPath + "/") + "%"
        guard let db = openDB() else { return }
        defer { sqlite3_close(db) }

        writeLock.lock()
        var s1: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM files_fts WHERE path = ? OR path LIKE ?;", -1, &s1, nil) == SQLITE_OK {
            sqlite3_bind_text(s1, 1, absPath, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(s1, 2, prefix, -1, SQLITE_TRANSIENT)
            sqlite3_step(s1)
        }
        sqlite3_finalize(s1)

        var s2: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM files WHERE path = ? OR path LIKE ?;", -1, &s2, nil) == SQLITE_OK {
            sqlite3_bind_text(s2, 1, absPath, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(s2, 2, prefix, -1, SQLITE_TRANSIENT)
            sqlite3_step(s2)
        }
        sqlite3_finalize(s2)
        writeLock.unlock()

        refreshCount()
    }

    private enum SqlParam {
        case text(String)
        case int64(Int64)
        case double(Double)
    }

    private func buildSqlWhere(
        pq: ParsedQuery,
        scope: String,
        currentDir: String?,
        includeHidden: Bool
    ) -> (String, [SqlParam]) {
        var clauses: [String] = []
        var params: [SqlParam] = []

        if !includeHidden {
            clauses.append("f.hidden = 0")
        }

        if let cur = currentDir, !cur.isEmpty {
            let normDir = URL(fileURLWithPath: cur).standardizedFileURL.path
            if scope == "folder" {
                clauses.append("f.parent = ?")
                params.append(.text(normDir))
            } else if scope == "subtree", normDir != "/" {
                clauses.append("(f.parent = ? OR f.parent LIKE ?)")
                params.append(.text(normDir))
                params.append(.text(normDir + "/%"))
            }
        }

        let trigramTerms = pq.includeTerms.filter { $0.count >= 3 }
        let shortTerms = pq.includeTerms.filter { $0.count < 3 }

        if !trigramTerms.isEmpty {
            let expr = trigramTerms
                .map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                .joined(separator: " AND ")
            clauses.append("f.path IN (SELECT path FROM files_fts WHERE files_fts MATCH ?)")
            params.append(.text(expr))
        }

        for term in shortTerms {
            clauses.append("f.name_lower LIKE ?")
            params.append(.text("%\(term.lowercased())%"))
        }

        for exTerm in pq.excludeTerms {
            clauses.append("f.name_lower NOT LIKE ?")
            params.append(.text("%\(exTerm.lowercased())%"))
        }

        if !pq.extensions.isEmpty {
            let ph = pq.extensions.map { _ in "?" }.joined(separator: ",")
            clauses.append("f.ext IN (\(ph))")
            for e in pq.extensions { params.append(.text(e)) }
        }

        if !pq.excludeExtensions.isEmpty {
            let ph = pq.excludeExtensions.map { _ in "?" }.joined(separator: ",")
            clauses.append("f.ext NOT IN (\(ph))")
            for e in pq.excludeExtensions { params.append(.text(e)) }
        }

        if pq.onlyType == "folder" {
            clauses.append("f.is_dir = 1")
        } else if pq.onlyType == "file" {
            clauses.append("f.is_dir = 0")
        }

        if !pq.kinds.isEmpty {
            let ph = pq.kinds.map { _ in "?" }.joined(separator: ",")
            clauses.append("f.kind IN (\(ph))")
            for k in pq.kinds { params.append(.text(k)) }
        }

        for sf in pq.sizeFilters {
            clauses.append("f.is_dir = 0")
            clauses.append("f.size \(sf.op) ?")
            params.append(.int64(sf.value))
        }

        for df in pq.dateFilters {
            clauses.append("f.mtime \(df.op) ?")
            params.append(.double(df.timestamp))
        }

        for pf in pq.pathFilters {
            clauses.append("LOWER(f.parent) LIKE ?")
            params.append(.text("%\(pf)%"))
        }

        let whereSql = clauses.isEmpty ? "1=1" : clauses.joined(separator: " AND ")
        return (whereSql, params)
    }

    private func fileContainsAll(path: String, terms: [String], maxBytes: Int) -> Bool {
        let name = URL(fileURLWithPath: path).lastPathComponent
        let ext = FileTypes.fileExtension(for: name)
        if !ext.isEmpty && !FileTypes.textPreviewExts.contains(ext) && !["txt", "log", "conf", "cfg"].contains(ext) {
            return false
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let fSize = (attrs[.size] as? NSNumber)?.intValue,
              fSize <= maxBytes else {
            return false
        }
        guard let fh = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? fh.close() }
        let data = fh.readData(ofLength: maxBytes)
        if data.prefix(1024).contains(0) { return false }
        let text = String(decoding: data, as: UTF8.self).lowercased()
        return terms.allSatisfy { text.contains($0.lowercased()) }
    }

    func search(
        query: String,
        scope: String = "all",
        currentDir: String? = nil,
        limit: Int = 300,
        includeHidden: Bool? = nil,
        sortBy: String = "relevance",
        sortDir: String = "asc",
        contentSearch: Bool = false
    ) -> [String: Any] {
        let started = Date().timeIntervalSince1970
        let cfg = configMgr.get()
        let showHidden = includeHidden ?? cfg.include_hidden
        let maxContentBytes = cfg.max_content_search_bytes

        let pq = SearchParser.parse(query)
        let hasContentTerms = !pq.contentTerms.isEmpty || (contentSearch && !pq.includeTerms.isEmpty)
        let contentTerms = !pq.contentTerms.isEmpty ? pq.contentTerms : (contentSearch ? pq.includeTerms : [])

        var pqForSql = pq
        if contentSearch && pq.contentTerms.isEmpty && !pq.includeTerms.isEmpty {
            pqForSql = ParsedQuery(
                raw: pq.raw,
                includeTerms: [],
                excludeTerms: pq.excludeTerms,
                extensions: pq.extensions,
                excludeExtensions: pq.excludeExtensions,
                onlyType: "file",
                kinds: pq.kinds,
                sizeFilters: pq.sizeFilters,
                dateFilters: pq.dateFilters,
                pathFilters: pq.pathFilters,
                contentTerms: pq.includeTerms
            )
        }

        var (whereSql, params) = buildSqlWhere(
            pq: pqForSql,
            scope: scope,
            currentDir: currentDir,
            includeHidden: showHidden
        )

        let dirStr = sortDir.lowercased() == "desc" ? "DESC" : "ASC"
        let orderSql: String
        switch sortBy {
        case "name":
            orderSql = "f.is_dir DESC, f.name_lower \(dirStr)"
        case "size":
            orderSql = "f.is_dir DESC, f.size \(dirStr)"
        case "mtime":
            orderSql = "f.is_dir DESC, f.mtime \(dirStr)"
        case "type":
            orderSql = "f.is_dir DESC, f.ext \(dirStr), f.name_lower \(dirStr)"
        default:
            if let first = pqForSql.includeTerms.first?.lowercased() {
                orderSql = "CASE WHEN f.name_lower = ? THEN 0 WHEN f.name_lower LIKE ? THEN 1 ELSE 2 END, f.is_dir DESC, LENGTH(f.name) ASC, f.mtime DESC"
                params.append(.text(first))
                params.append(.text("\(first)%"))
            } else {
                orderSql = "f.is_dir DESC, f.mtime DESC"
            }
        }

        let sqlLimit = hasContentTerms ? min(limit * 4, 2000) : limit
        params.append(.int64(Int64(sqlLimit)))

        let sql = """
        SELECT f.path, f.name, f.parent, f.ext, f.kind, f.is_dir,
               f.size, f.mtime, f.ctime, f.hidden
        FROM files f
        WHERE \(whereSql)
        ORDER BY \(orderSql)
        LIMIT ?;
        """

        var items: [[String: Any]] = []
        if let db = openDB() {
            defer { sqlite3_close(db) }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                for (idx, p) in params.enumerated() {
                    let bindIdx = Int32(idx + 1)
                    switch p {
                    case .text(let s):
                        sqlite3_bind_text(stmt, bindIdx, s, -1, SQLITE_TRANSIENT)
                    case .int64(let n):
                        sqlite3_bind_int64(stmt, bindIdx, n)
                    case .double(let d):
                        sqlite3_bind_double(stmt, bindIdx, d)
                    }
                }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let path = String(cString: sqlite3_column_text(stmt, 0))
                    let name = String(cString: sqlite3_column_text(stmt, 1))
                    let parent = String(cString: sqlite3_column_text(stmt, 2))
                    let ext = String(cString: sqlite3_column_text(stmt, 3))
                    let kind = String(cString: sqlite3_column_text(stmt, 4))
                    let isDir = sqlite3_column_int(stmt, 5) != 0
                    let size = sqlite3_column_int64(stmt, 6)
                    let mtime = sqlite3_column_double(stmt, 7)
                    let ctime = sqlite3_column_double(stmt, 8)
                    let hidden = sqlite3_column_int(stmt, 9) != 0

                    if hasContentTerms {
                        if isDir { continue }
                        if !fileContainsAll(path: path, terms: contentTerms, maxBytes: maxContentBytes) {
                            continue
                        }
                    }

                    items.append(FileEntryPayload(
                        path: path,
                        name: name,
                        parent: parent,
                        ext: ext,
                        kind: kind,
                        typeLabel: FileTypes.humanTypeLabel(ext: ext, isDir: isDir),
                        isDir: isDir,
                        size: size,
                        mtime: mtime,
                        ctime: ctime,
                        hidden: hidden
                    ).toDict())

                    if items.count >= limit { break }
                }
            }
            sqlite3_finalize(stmt)
        }

        var usedLiveFallback = false
        if items.isEmpty, let curDir = currentDir, !curDir.isEmpty, (scope == "folder" || scope == "subtree") {
            items = liveScanSearch(
                currentDir: curDir,
                pq: pqForSql,
                recursive: scope == "subtree",
                includeHidden: showHidden,
                limit: limit,
                contentTerms: hasContentTerms ? contentTerms : [],
                maxContentBytes: maxContentBytes
            )
            usedLiveFallback = true
        }

        let elapsedMs = ((Date().timeIntervalSince1970 - started) * 1000).rounded(toPlaces: 1)
        return [
            "query": query,
            "scope": scope,
            "count": items.count,
            "elapsed_ms": elapsedMs,
            "live_fallback": usedLiveFallback,
            "items": items,
        ]
    }

    private func matchesParsedQuery(
        name: String,
        parent: String,
        ext: String,
        kind: String,
        isDir: Bool,
        size: Int64,
        mtime: Double,
        pq: ParsedQuery
    ) -> Bool {
        let nl = name.lowercased()
        let pl = parent.lowercased()
        if pq.includeTerms.contains(where: { !nl.contains($0.lowercased()) }) { return false }
        if pq.excludeTerms.contains(where: { nl.contains($0.lowercased()) }) { return false }
        if !pq.extensions.isEmpty && !pq.extensions.contains(ext) { return false }
        if !pq.excludeExtensions.isEmpty && pq.excludeExtensions.contains(ext) { return false }
        if pq.onlyType == "folder" && !isDir { return false }
        if pq.onlyType == "file" && isDir { return false }
        if !pq.kinds.isEmpty && !pq.kinds.contains(kind) { return false }
        if !pq.pathFilters.isEmpty && pq.pathFilters.contains(where: { !pl.contains($0) }) { return false }

        for sf in pq.sizeFilters {
            if isDir { return false }
            switch sf.op {
            case ">": if !(size > sf.value) { return false }
            case ">=": if !(size >= sf.value) { return false }
            case "<": if !(size < sf.value) { return false }
            case "<=": if !(size <= sf.value) { return false }
            case "=": if !(size == sf.value) { return false }
            default: break
            }
        }
        for df in pq.dateFilters {
            switch df.op {
            case ">": if !(mtime > df.timestamp) { return false }
            case ">=": if !(mtime >= df.timestamp) { return false }
            case "<": if !(mtime < df.timestamp) { return false }
            case "<=": if !(mtime <= df.timestamp) { return false }
            default: break
            }
        }
        return true
    }

    private func liveScanSearch(
        currentDir: String,
        pq: ParsedQuery,
        recursive: Bool,
        includeHidden: Bool,
        limit: Int,
        contentTerms: [String],
        maxContentBytes: Int
    ) -> [[String: Any]] {
        var results: [[String: Any]] = []
        var stack = [URL(fileURLWithPath: currentDir).standardizedFileURL.path]
        var visited = Set<String>()
        var scanned = 0
        let maxLiveEntries = 25000

        while let cur = stack.popLast(), results.count < limit, scanned < maxLiveEntries {
            let real = FileIndexer.realPath(of: cur)
            if visited.contains(real) { continue }
            visited.insert(real)

            guard let dir = opendir(cur) else { continue }
            defer { closedir(dir) }

            while let entPtr = readdir(dir), results.count < limit, scanned < maxLiveEntries {
                scanned += 1
                var ent = entPtr.pointee
                let name = withUnsafePointer(to: &ent.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                        String(cString: $0)
                    }
                }
                if name == "." || name == ".." { continue }
                if !includeHidden && name.hasPrefix(".") { continue }

                let fullPath = cur == "/" ? "/\(name)" : "\(cur)/\(name)"
                var st = stat()
                if lstat(fullPath, &st) != 0 { continue }

                let isDir = (st.st_mode & S_IFMT) == S_IFDIR
                let ext = FileTypes.fileExtension(for: name)
                let kind = FileTypes.classifyKind(ext: ext, isDir: isDir)
                let size: Int64 = isDir ? 0 : Int64(st.st_size)
                let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
                let ctime = Double(st.st_ctimespec.tv_sec) + Double(st.st_ctimespec.tv_nsec) / 1e9

                if recursive && isDir && ext != "app" {
                    stack.append(fullPath)
                }

                if !matchesParsedQuery(
                    name: name, parent: cur, ext: ext, kind: kind,
                    isDir: isDir, size: size, mtime: mtime, pq: pq
                ) {
                    continue
                }

                if !contentTerms.isEmpty {
                    if isDir || !fileContainsAll(path: fullPath, terms: contentTerms, maxBytes: maxContentBytes) {
                        continue
                    }
                }

                results.append(FileEntryPayload(
                    path: fullPath,
                    name: name,
                    parent: cur,
                    ext: ext,
                    kind: kind,
                    typeLabel: FileTypes.humanTypeLabel(ext: ext, isDir: isDir),
                    isDir: isDir,
                    size: size,
                    mtime: mtime,
                    ctime: ctime,
                    hidden: name.hasPrefix(".")
                ).toDict())
            }
        }
        return results
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let divisor = pow(10.0, Double(places))
        return (self * divisor).rounded() / divisor
    }
}

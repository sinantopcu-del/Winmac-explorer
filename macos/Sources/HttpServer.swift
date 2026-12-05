import Darwin
import Foundation

final class HttpServer {
    private let configMgr: ConfigManager
    private let indexer: FileIndexer
    private let staticDir: URL
    private var serverFd: Int32 = -1
    private(set) var port: UInt16 = 0
    private var running = false
    private let queue = DispatchQueue(label: "winmac.http.accept", qos: .userInitiated)

    init(configMgr: ConfigManager, indexer: FileIndexer, staticDir: URL) {
        self.configMgr = configMgr
        self.indexer = indexer
        self.staticDir = staticDir
    }

    func start() throws -> UInt16 {
        signal(SIGPIPE, SIG_IGN)

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: "HttpServer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Socket oluşturulamadı"])
        }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // Ephemeral port
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            Darwin.close(fd)
            throw NSError(domain: "HttpServer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Bind başarısız"])
        }

        guard Darwin.listen(fd, 64) == 0 else {
            Darwin.close(fd)
            throw NSError(domain: "HttpServer", code: 3, userInfo: [NSLocalizedDescriptionKey: "Listen başarısız"])
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(fd, $0, &len)
            }
        }

        self.serverFd = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)
        self.running = true

        queue.async { [weak self] in
            self?.acceptLoop()
        }
        return self.port
    }

    func stop() {
        running = false
        if serverFd >= 0 {
            Darwin.close(serverFd)
            serverFd = -1
        }
    }

    private func acceptLoop() {
        while running && serverFd >= 0 {
            var clientAddr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFd = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(serverFd, $0, &addrLen)
                }
            }
            if clientFd < 0 {
                if !running { break }
                continue
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(clientFd)
            }
        }
    }

    private func handleClient(_ fd: Int32) {
        defer { Darwin.close(fd) }

        var nosig: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))

        guard let req = readRequest(fd: fd) else { return }

        guard let urlComps = URLComponents(string: req.target) else {
            sendErrorJson(fd: fd, status: 400, message: "Geçersiz URL")
            return
        }
        let route = urlComps.path
        var qs: [String: String] = [:]
        for item in urlComps.queryItems ?? [] {
            qs[item.name] = item.value ?? ""
        }

        func qbool(_ key: String, defaultVal: Bool) -> Bool {
            guard let v = qs[key], !v.isEmpty else { return defaultVal }
            return ["1", "true", "yes", "on"].contains(v.lowercased())
        }

        do {
            if req.method == "GET" {
                switch route {
                case "/api/init":
                    let cfgDict = configToDict(configMgr.get())
                    sendJson(fd: fd, payload: [
                        "home": FileManager.default.homeDirectoryForCurrentUser.path,
                        "config": cfgDict,
                        "drives": FsOps.listDrives(),
                        "index_status": indexer.getStatus(),
                    ])
                case "/api/list":
                    let target = qs["path"] ?? FileManager.default.homeDirectoryForCurrentUser.path
                    let hidden = qbool("include_hidden", defaultVal: configMgr.get().include_hidden)
                    let data = try FsOps.listDirectory(
                        path: target,
                        includeHidden: hidden,
                        sortBy: qs["sort_by"] ?? "name",
                        sortDir: qs["sort_dir"] ?? "asc"
                    )
                    sendJson(fd: fd, payload: data)
                case "/api/tree":
                    let target = qs["path"] ?? "/"
                    let hidden = qbool("include_hidden", defaultVal: configMgr.get().include_hidden)
                    let folders = try FsOps.listSubfolders(path: target, includeHidden: hidden)
                    sendJson(fd: fd, payload: ["path": target, "folders": folders])
                case "/api/drives":
                    sendJson(fd: fd, payload: ["drives": FsOps.listDrives()])
                case "/api/search":
                    let q = qs["q"] ?? ""
                    let scope = qs["scope"] ?? "all"
                    let dir = (qs["dir"]?.isEmpty == false) ? qs["dir"] : nil
                    let limit = max(1, min(1000, Int(qs["limit"] ?? "300") ?? 300))
                    let hidden = qbool("include_hidden", defaultVal: configMgr.get().include_hidden)
                    let res = indexer.search(
                        query: q,
                        scope: scope,
                        currentDir: dir,
                        limit: limit,
                        includeHidden: hidden,
                        sortBy: qs["sort_by"] ?? "relevance",
                        sortDir: qs["sort_dir"] ?? "asc",
                        contentSearch: qbool("content_search", defaultVal: false)
                    )
                    sendJson(fd: fd, payload: res)
                case "/api/preview":
                    guard let path = qs["path"], !path.isEmpty else {
                        sendErrorJson(fd: fd, status: 400, message: "path parametresi gerekli")
                        return
                    }
                    sendJson(fd: fd, payload: try FsOps.getPreview(path: path))
                case "/api/raw":
                    guard let path = qs["path"], !path.isEmpty else {
                        sendText(fd: fd, status: 400, text: "Missing path")
                        return
                    }
                    serveRawFile(fd: fd, rawPath: path, rangeHeader: req.headers["range"])
                case "/api/index/status":
                    sendJson(fd: fd, payload: indexer.getStatus())
                case "/api/config":
                    sendJson(fd: fd, payload: configToDict(configMgr.get()))
                default:
                    if route.hasPrefix("/api/") {
                        sendErrorJson(fd: fd, status: 404, message: "Bilinmeyen endpoint")
                    } else {
                        serveStatic(fd: fd, route: route)
                    }
                }
            } else if req.method == "POST" {
                let body = parseJsonBody(req.body)
                switch route {
                case "/api/index/scan":
                    let rebuild = (body["rebuild"] as? Bool) ?? false
                    let started = indexer.startScan(forceRebuild: rebuild)
                    sendJson(fd: fd, payload: ["started": started, "status": indexer.getStatus()])
                case "/api/index/stop":
                    indexer.stopScan()
                    sendJson(fd: fd, payload: ["status": indexer.getStatus()])
                case "/api/config":
                    let updated = configMgr.update(patch: body)
                    if (body["rescan"] as? Bool) == true {
                        indexer.startScan(forceRebuild: false)
                    }
                    sendJson(fd: fd, payload: configToDict(updated))
                case "/api/fs/mkdir":
                    let res = try FsOps.createFolder(
                        parentDir: body["parent"] as? String ?? "",
                        name: body["name"] as? String ?? "",
                        indexer: indexer
                    )
                    sendJson(fd: fd, payload: res)
                case "/api/fs/mkfile":
                    let res = try FsOps.createFile(
                        parentDir: body["parent"] as? String ?? "",
                        name: body["name"] as? String ?? "",
                        indexer: indexer
                    )
                    sendJson(fd: fd, payload: res)
                case "/api/fs/rename":
                    let res = try FsOps.renameItem(
                        path: body["path"] as? String ?? "",
                        newName: body["new_name"] as? String ?? "",
                        indexer: indexer
                    )
                    sendJson(fd: fd, payload: res)
                case "/api/fs/copy":
                    let paths = body["paths"] as? [String] ?? []
                    let created = try FsOps.copyItems(
                        paths: paths,
                        destDir: body["dest_dir"] as? String ?? "",
                        indexer: indexer
                    )
                    sendJson(fd: fd, payload: ["created": created])
                case "/api/fs/move":
                    let paths = body["paths"] as? [String] ?? []
                    let moved = try FsOps.moveItems(
                        paths: paths,
                        destDir: body["dest_dir"] as? String ?? "",
                        indexer: indexer
                    )
                    sendJson(fd: fd, payload: ["moved": moved])
                case "/api/fs/trash":
                    let paths = body["paths"] as? [String] ?? []
                    let trashed = try FsOps.trashItems(paths: paths, indexer: indexer)
                    sendJson(fd: fd, payload: ["trashed": trashed])
                case "/api/fs/open":
                    try FsOps.openInMacOS(
                        path: body["path"] as? String ?? "",
                        action: body["action"] as? String ?? "open"
                    )
                    sendJson(fd: fd, payload: ["ok": true])
                default:
                    sendErrorJson(fd: fd, status: 404, message: "Bilinmeyen endpoint")
                }
            } else {
                sendText(fd: fd, status: 405, text: "Method Not Allowed")
            }
        } catch let err as FsError {
            sendErrorJson(fd: fd, status: err.httpStatus, message: err.localizedDescription)
        } catch {
            sendErrorJson(fd: fd, status: 500, message: error.localizedDescription)
        }
    }

    private struct HttpRequest {
        let method: String
        let target: String
        let headers: [String: String]
        let body: Data
    }

    private func readRequest(fd: Int32) -> HttpRequest? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        let sep = Data([13, 10, 13, 10]) // \r\n\r\n

        var headerEndRange: Range<Data.Index>? = nil
        while headerEndRange == nil {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
            headerEndRange = buffer.range(of: sep)
            if buffer.count > 1024 * 64 && headerEndRange == nil { return nil }
        }

        guard let range = headerEndRange else { return nil }
        let headerData = buffer[..<range.lowerBound]
        var bodyData = Data(buffer[range.upperBound...])

        guard let headerStr = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let target = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let idx = line.firstIndex(of: ":") {
                let k = String(line[..<idx]).trimmingCharacters(in: .whitespaces).lowercased()
                let v = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        while bodyData.count < contentLength {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            bodyData.append(contentsOf: chunk[0..<n])
        }
        if bodyData.count > contentLength {
            bodyData = bodyData.prefix(contentLength)
        }

        return HttpRequest(method: method, target: target, headers: headers, body: bodyData)
    }

    private func parseJsonBody(_ data: Data) -> [String: Any] {
        guard !data.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return obj
    }

    private func configToDict(_ cfg: AppConfig) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(cfg),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    private func writeAll(fd: Int32, data: Data) -> Bool {
        return data.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return true }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    private func statusText(_ code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 416: return "Range Not Satisfiable"
        default: return "Internal Server Error"
        }
    }

    private func sendResponse(fd: Int32, status: Int, headers: [String: String], body: Data) {
        var headerStr = "HTTP/1.1 \(status) \(statusText(status))\r\n"
        for (k, v) in headers {
            headerStr += "\(k): \(v)\r\n"
        }
        headerStr += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        if let hData = headerStr.data(using: .utf8) {
            _ = writeAll(fd: fd, data: hData)
            if !body.isEmpty {
                _ = writeAll(fd: fd, data: body)
            }
        }
    }

    private func sendJson(fd: Int32, status: Int = 200, payload: Any) {
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        sendResponse(
            fd: fd,
            status: status,
            headers: [
                "Content-Type": "application/json; charset=utf-8",
                "Cache-Control": "no-store",
            ],
            body: data
        )
    }

    private func sendErrorJson(fd: Int32, status: Int, message: String) {
        sendJson(fd: fd, status: status, payload: ["error": message])
    }

    private func sendText(fd: Int32, status: Int, text: String) {
        sendResponse(
            fd: fd,
            status: status,
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(text.utf8)
        )
    }

    private func serveStatic(fd: Int32, route: String) {
        let clean = route.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let rel = clean.isEmpty ? "index.html" : clean
        let target = staticDir.appendingPathComponent(rel).standardizedFileURL
        guard target.path.hasPrefix(staticDir.standardizedFileURL.path),
              let data = try? Data(contentsOf: target) else {
            sendText(fd: fd, status: 404, text: "Not Found")
            return
        }
        sendResponse(
            fd: fd,
            status: 200,
            headers: [
                "Content-Type": FsOps.mimeType(for: target.path),
                "Cache-Control": "no-store",
            ],
            body: data
        )
    }

    private func serveRawFile(fd: Int32, rawPath: String, rangeHeader: String?) {
        let target = FsOps.normalizePath(rawPath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target, isDirectory: &isDir), !isDir.boolValue,
              let attrs = try? FileManager.default.attributesOfItem(atPath: target),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
              let fh = FileHandle(forReadingAtPath: target) else {
            sendText(fd: fd, status: 404, text: "File not found")
            return
        }
        defer { try? fh.close() }
        let mime = FsOps.mimeType(for: target)

        if let range = rangeHeader, range.hasPrefix("bytes=") {
            let spec = String(range.dropFirst(6)).split(separator: ",").first.map(String.init) ?? ""
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            let start = Int64(bounds.first ?? "") ?? 0
            let endRaw = bounds.count > 1 ? Int64(bounds[1]) : nil
            let end = min(endRaw ?? (fileSize - 1), fileSize - 1)
            if start < 0 || start > end || fileSize == 0 {
                sendText(fd: fd, status: 416, text: "Range Not Satisfiable")
                return
            }
            let chunkLen = end - start + 1
            let header = "HTTP/1.1 206 Partial Content\r\nContent-Type: \(mime)\r\nContent-Range: bytes \(start)-\(end)/\(fileSize)\r\nAccept-Ranges: bytes\r\nContent-Length: \(chunkLen)\r\nConnection: close\r\n\r\n"
            guard let hData = header.data(using: .utf8), writeAll(fd: fd, data: hData) else { return }
            try? fh.seek(toOffset: UInt64(start))
            var remaining = chunkLen
            while remaining > 0 {
                let toRead = Int(min(65536, remaining))
                let buf = fh.readData(ofLength: toRead)
                if buf.isEmpty { break }
                if !writeAll(fd: fd, data: buf) { break }
                remaining -= Int64(buf.count)
            }
        } else {
            let header = "HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nAccept-Ranges: bytes\r\nContent-Length: \(fileSize)\r\nConnection: close\r\n\r\n"
            guard let hData = header.data(using: .utf8), writeAll(fd: fd, data: hData) else { return }
            while true {
                let buf = fh.readData(ofLength: 65536)
                if buf.isEmpty { break }
                if !writeAll(fd: fd, data: buf) { break }
            }
        }
    }
}

import Foundation

struct SizeFilter {
    let op: String // ">", ">=", "<", "<=", "="
    let value: Int64
}

struct DateFilter {
    let op: String // ">=", "<=", ">", "<"
    let timestamp: Double
}

struct ParsedQuery {
    let raw: String
    var includeTerms: [String] = []
    var excludeTerms: [String] = []
    var extensions: [String] = []
    var excludeExtensions: [String] = []
    var onlyType: String? = nil // "folder" or "file"
    var kinds: [String] = []
    var sizeFilters: [SizeFilter] = []
    var dateFilters: [DateFilter] = []
    var pathFilters: [String] = []
    var contentTerms: [String] = []
}

enum SearchParser {
    private static let sizeUnits: [String: Double] = [
        "b": 1,
        "kb": 1024, "k": 1024,
        "mb": 1024 * 1024, "m": 1024 * 1024,
        "gb": 1024 * 1024 * 1024, "g": 1024 * 1024 * 1024,
        "tb": 1024 * 1024 * 1024 * 1024, "t": 1024 * 1024 * 1024 * 1024,
    ]

    private static let kindAliases: [String: String] = [
        "image": "image", "images": "image", "pic": "image", "pics": "image", "photo": "image", "resim": "image",
        "video": "video", "videos": "video", "movie": "video",
        "audio": "audio", "music": "audio", "ses": "audio",
        "doc": "doc", "docs": "doc", "document": "doc", "documents": "doc", "belge": "doc",
        "code": "code", "kod": "code",
        "archive": "archive", "zip": "archive", "arsiv": "archive",
        "app": "app", "apps": "app", "uygulama": "app",
    ]

    private static func tokenize(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        var quoteChar: Character = "\""

        for ch in raw {
            if inQuotes {
                if ch == quoteChar {
                    inQuotes = false
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                inQuotes = true
                quoteChar = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func parseSizeToken(_ spec: String) -> [SizeFilter] {
        let s = spec.trimmingCharacters(in: .whitespaces).lowercased()
        switch s {
        case "empty", "bos":
            return [SizeFilter(op: "=", value: 0)]
        case "tiny":
            return [SizeFilter(op: ">", value: 0), SizeFilter(op: "<=", value: 16 * 1024)]
        case "small", "kucuk":
            return [SizeFilter(op: "<", value: 100 * 1024)]
        case "medium", "orta":
            return [SizeFilter(op: ">=", value: 100 * 1024), SizeFilter(op: "<=", value: 10 * 1024 * 1024)]
        case "large", "buyuk":
            return [SizeFilter(op: ">", value: 10 * 1024 * 1024)]
        case "huge":
            return [SizeFilter(op: ">", value: 100 * 1024 * 1024)]
        default:
            break
        }

        let pattern = #"^(>=|<=|>|<|=)?\s*(\d+(?:\.\d+)?)\s*([kmgt]?b?)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else {
            return []
        }
        func group(_ idx: Int) -> String? {
            let r = match.range(at: idx)
            guard r.location != NSNotFound, let sr = Range(r, in: s) else { return nil }
            return String(s[sr])
        }
        let op = group(1) ?? ">="
        guard let numStr = group(2), let num = Double(numStr) else { return [] }
        let unit = (group(3) ?? "b").lowercased()
        let mult = sizeUnits[unit] ?? 1.0
        return [SizeFilter(op: op, value: Int64(num * mult))]
    }

    private static func parseDateToken(_ spec: String, nowTs: Double? = nil) -> [DateFilter] {
        let s = spec.trimmingCharacters(in: .whitespaces).lowercased()
        let nowDate = Date(timeIntervalSince1970: nowTs ?? Date().timeIntervalSince1970)
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: nowDate)

        switch s {
        case "today", "bugun":
            return [DateFilter(op: ">=", timestamp: startOfToday.timeIntervalSince1970)]
        case "yesterday", "dun":
            if let yest = cal.date(byAdding: .day, value: -1, to: startOfToday) {
                return [
                    DateFilter(op: ">=", timestamp: yest.timeIntervalSince1970),
                    DateFilter(op: "<", timestamp: startOfToday.timeIntervalSince1970),
                ]
            }
        case "week", "thisweek", "hafta", "7d":
            if let d = cal.date(byAdding: .day, value: -7, to: startOfToday) {
                return [DateFilter(op: ">=", timestamp: d.timeIntervalSince1970)]
            }
        case "month", "thismonth", "ay", "30d":
            if let d = cal.date(byAdding: .day, value: -30, to: startOfToday) {
                return [DateFilter(op: ">=", timestamp: d.timeIntervalSince1970)]
            }
        case "year", "thisyear", "yil":
            let comps = cal.dateComponents([.year], from: nowDate)
            if let d = cal.date(from: comps) {
                return [DateFilter(op: ">=", timestamp: d.timeIntervalSince1970)]
            }
        default:
            break
        }

        let pattern = #"^(>=|<=|>|<|=)?\s*(\d{4}-\d{2}-\d{2})$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else {
            return []
        }
        func group(_ idx: Int) -> String? {
            let r = match.range(at: idx)
            guard r.location != NSNotFound, let sr = Range(r, in: s) else { return nil }
            return String(s[sr])
        }
        let op = group(1) ?? ">="
        guard let dateStr = group(2) else { return [] }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.timeZone = TimeZone.current
        guard let dt = df.date(from: dateStr) else { return [] }
        if op == "=" {
            let nextDay = cal.date(byAdding: .day, value: 1, to: dt) ?? dt.addingTimeInterval(86400)
            return [
                DateFilter(op: ">=", timestamp: dt.timeIntervalSince1970),
                DateFilter(op: "<", timestamp: nextDay.timeIntervalSince1970),
            ]
        }
        return [DateFilter(op: op, timestamp: dt.timeIntervalSince1970)]
    }

    static func parse(_ raw: String, nowTs: Double? = nil) -> ParsedQuery {
        var pq = ParsedQuery(raw: raw)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return pq }

        for token in tokenize(trimmed) {
            let negated = token.hasPrefix("-") && token.count > 1
            let body = negated ? String(token.dropFirst()) : token

            if body.hasPrefix("*.") && body.count > 2 && !body.contains("/") {
                let exts = body.dropFirst(2)
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
                    .filter { !$0.isEmpty }
                if negated {
                    pq.excludeExtensions.append(contentsOf: exts)
                } else {
                    pq.extensions.append(contentsOf: exts)
                }
                continue
            }

            if let colonIdx = body.firstIndex(of: ":") {
                let keyL = String(body[..<colonIdx]).lowercased()
                let valClean = String(body[body.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
                if !valClean.isEmpty {
                    switch keyL {
                    case "ext", "extension", "uzanti":
                        let exts = valClean.split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespaces).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "*.")) }
                            .filter { !$0.isEmpty }
                        if negated {
                            pq.excludeExtensions.append(contentsOf: exts)
                        } else {
                            pq.extensions.append(contentsOf: exts)
                        }
                        continue
                    case "type", "is", "tip":
                        let vl = valClean.lowercased()
                        if ["folder", "dir", "directory", "klasor"].contains(vl) {
                            pq.onlyType = "folder"
                        } else if ["file", "dosya"].contains(vl) {
                            pq.onlyType = "file"
                        }
                        continue
                    case "kind", "tur":
                        for part in valClean.split(separator: ",") {
                            let k = part.trimmingCharacters(in: .whitespaces).lowercased()
                            if let mapped = kindAliases[k], FileTypes.kindExtensions[mapped] != nil {
                                pq.kinds.append(mapped)
                            }
                        }
                        continue
                    case "size", "boyut":
                        pq.sizeFilters.append(contentsOf: parseSizeToken(valClean))
                        continue
                    case "modified", "date", "datemodified", "tarih":
                        pq.dateFilters.append(contentsOf: parseDateToken(valClean, nowTs: nowTs))
                        continue
                    case "in", "path", "folder", "yol":
                        pq.pathFilters.append(valClean.lowercased())
                        continue
                    case "content", "text", "icerik":
                        pq.contentTerms.append(valClean)
                        continue
                    default:
                        break
                    }
                }
            }

            if negated {
                pq.excludeTerms.append(body.lowercased())
            } else {
                pq.includeTerms.append(body)
            }
        }
        return pq
    }
}

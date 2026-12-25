import Foundation

enum Lyrics {
    private static let AMLL = "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/"
    private static let store = MemoStore(cap: 256)
    private static let lock = NSLock()
    private static var songbookCache: [String: String]?
    private static var songbookAt = Date(timeIntervalSince1970: 0)

    static func encode(_ v: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.*")
        let enc = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
        return enc.replacingOccurrences(of: "%20", with: "+")
    }

    static func qs(_ kv: Any...) -> String {
        var parts: [String] = []
        var i = 0
        while i + 1 < kv.count {
            parts.append("\(kv[i])=\(encode(J.s(kv[i + 1])))")
            i += 2
        }
        return parts.joined(separator: "&")
    }

    static func getJson(_ url: String) throws -> JObj {
        let text = try Net.getText(url, readTimeout: 7, cap: 2_000_000)
        guard let parsed = J.decode(text), let out = parsed as? JObj else {
            throw SWError("Bad JSON")
        }
        return out
    }

    static func normalize(_ value: String?) -> String {
        guard let value = value else { return "" }
        let low = value.lowercased()
        var out = ""
        for scalar in low.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    static func matches(_ song: String, _ artists: [String], _ ms: Int64, _ title: String, _ name: String, _ duration: Int) -> Bool {
        if abs(Double(ms) / 1000.0 - Double(duration)) >= 4 { return false }
        if normalize(song) != normalize(title) { return false }
        let n = normalize(name)
        for a in artists where normalize(a) == n { return true }
        return false
    }

    static func lyrics(_ title: String, _ name: String, _ duration: Double) throws -> [Any] {
        let key = "lrclib:" + title + "|" + name + "|" + "\(duration)"
        if let hit = store.get(key, 86400 * 365) as? [Any] { return hit }
        let url = "https://lrclib.net/api/search?" + qs("track_name", title, "artist_name", name)
        var results: [Any] = []
        do {
            let data = try Net.get(url, readTimeout: 17, cap: 4_000_000)
            results = (J.decode(data) as? [Any]) ?? []
        } catch {
            throw SWError("lrclib unavailable")
        }
        var best: JObj?
        var bestDiff = Double.greatestFiniteMagnitude
        for raw in results {
            guard let x = raw as? JObj else { continue }
            let d = (x["duration"] as? NSNumber)?.doubleValue ?? Double.nan
            let synced = J.s(x["syncedLyrics"])
            if d.isNaN || synced.isEmpty { continue }
            let diff = abs(d - duration)
            if diff < 5 && diff < bestDiff {
                bestDiff = diff
                best = x
            }
        }
        var out: [Any] = []
        if let best = best {
            let raw = J.s(best["syncedLyrics"])
            if let regex = try? NSRegularExpression(pattern: "\\[(\\d+):([\\d.]+)\\](.*)") {
                let ns = raw as NSString
                let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
                for m in matches {
                    let minutes = Double(ns.substring(with: m.range(at: 1))) ?? 0
                    let seconds = Double(ns.substring(with: m.range(at: 2))) ?? 0
                    let text = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let at = ((minutes * 60 + seconds) * 1000.0).rounded() / 1000.0
                    out.append(["at": at, "text": text] as JObj)
                }
            }
        }
        store.put(key, out)
        return out
    }

    static func better(_ source: String, _ title: String, _ name: String, _ duration: Int, _ album: String) throws -> JObj {
        let r = try getJson("https://api.betterlyrics.org/" + source + "/getLyrics?" + qs("s", title, "a", name, "d", duration, "al", album))
        let text: Any = r["lyrics"] ?? NSNull()
        return ["text": text]
    }

    static func kugou(_ title: String, _ name: String, _ duration: Int, _ album: String) -> JObj? {
        let host = "https://lyrics.kugou.com/"
        do {
            let data = try getJson(host + "search?" + qs("ver", 1, "man", "yes", "client", "pc", "keyword", name + " - " + title, "duration", Int64(duration) * 1000))
            if let cands = data["candidates"] as? [Any] {
                for raw in cands {
                    guard let t = raw as? JObj else { continue }
                    let singer = J.s(t["singer"])
                    let cleaned = singer
                        .replacingOccurrences(of: "、", with: ",")
                        .replacingOccurrences(of: " & ", with: ",")
                    let list = cleaned.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    let ms = Int64(J.num(t["duration"]))
                    if !matches(J.s(t["song"]), list, ms, title, name, duration) { continue }
                    let dl = try getJson(host + "download?" + qs("ver", 1, "client", "pc", "id", J.s(t["id"]), "accesskey", J.s(t["accesskey"]), "fmt", "lrc", "charset", "utf8"))
                    let content = J.s(dl["content"])
                    if !content.isEmpty, let bytes = Data(base64Encoded: content), var text = String(data: bytes, encoding: .utf8) {
                        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
                        return ["text": text]
                    }
                }
            }
        } catch {
        }
        do {
            return try better("kugou", title, name, duration, album)
        } catch {
            return nil
        }
    }

    static func yrc(_ text: String?) -> [Any] {
        var rows: [Any] = []
        guard let text = text else { return rows }
        guard let lineRegex = try? NSRegularExpression(pattern: "^\\[(\\d+),(\\d+)]"),
              let wordRegex = try? NSRegularExpression(pattern: "\\((\\d+),(\\d+),\\d+\\)([^()]*)") else { return rows }
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.replacingOccurrences(of: "\r", with: "")
            let ns = line as NSString
            guard let m = lineRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let start = Int64(ns.substring(with: m.range(at: 1))) ?? 0
            let span = Int64(ns.substring(with: m.range(at: 2))) ?? 0
            var words: [Any] = []
            var joined = ""
            let wMatches = wordRegex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            for w in wMatches {
                let word = ns.substring(with: w.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
                if word.isEmpty { continue }
                let at = Int64(ns.substring(with: w.range(at: 1))) ?? 0
                let len = Int64(ns.substring(with: w.range(at: 2))) ?? 0
                words.append(["at": Double(at) / 1000.0, "end": Double(at + len) / 1000.0, "text": word] as JObj)
                if !joined.isEmpty { joined += " " }
                joined += word
            }
            if !words.isEmpty {
                rows.append(["at": Double(start) / 1000.0, "end": Double(start + span) / 1000.0, "text": joined, "words": words] as JObj)
            }
        }
        return rows
    }

    static func netease(_ title: String, _ name: String, _ duration: Int) -> JObj? {
        let host = "https://music.163.com/api/"
        do {
            let results = try getJson(host + "search/get?" + qs("s", name + " " + title, "type", 1, "limit", 8))
            let songs = J.obj(results, ["result"])?["songs"] as? [Any]
            if let songs = songs {
                for raw in songs {
                    guard let t = raw as? JObj else { continue }
                    var names: [String] = []
                    if let aa = t["artists"] as? [Any] {
                        for a in aa { names.append(J.s((a as? JObj)?["name"])) }
                    }
                    let ms = Int64(J.num(t["duration"]))
                    if !matches(J.s(t["name"]), names, ms, title, name, duration) { continue }
                    let data = try getJson(host + "song/lyric?" + qs("id", J.s(t["id"]), "lv", -1, "kv", -1, "tv", -1, "yv", -1))
                    let yrcObj = data["yrc"] as? JObj
                    let rows = yrc(yrcObj != nil ? J.s(yrcObj!["lyric"]) : "")
                    var multi = 0
                    for r in rows {
                        if let row = r as? JObj, let words = row["words"] as? [Any], words.count > 1 { multi += 1 }
                    }
                    if multi >= 3 { return ["lines": rows] }
                    let lrcObj = data["lrc"] as? JObj
                    let text: Any = lrcObj?["lyric"] ?? NSNull()
                    return ["text": text]
                }
            }
        } catch {
        }
        return nil
    }

    static func lookup(_ provider: String?, _ video: String, _ title: String, _ name: String, _ duration: Int, _ album: String) -> JObj? {
        guard let provider = provider else { return nil }
        if provider == "ttml" || provider == "qq" {
            do {
                return try better(provider, title, name, duration, album)
            } catch {
                return nil
            }
        }
        if provider == "kugou" { return kugou(title, name, duration, album) }
        if provider == "netease" { return netease(title, name, duration) }
        if provider == "ovh" {
            do {
                let data = try getJson("https://api.lyrics.ovh/v1/" + encode(name) + "/" + encode(title))
                let lyr: Any = data["lyrics"] ?? NSNull()
                return ["text": lyr, "plain": true]
            } catch {
                return nil
            }
        }
        return nil
    }

    static func songbook() -> [String: String] {
        lock.lock()
        if let book = songbookCache, Date().timeIntervalSince(songbookAt) < 86400 { lock.unlock(); return book }
        lock.unlock()
        var index: [String: String] = [:]
        do {
            let body = try Net.getText(AMLL + "metadata/raw-lyrics-index.jsonl", readTimeout: 10, cap: 40_000_000)
            for row in body.components(separatedBy: "\n") {
                if row.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                guard let parsed = J.decode(row), let item = parsed as? JObj else { continue }
                guard let meta = item["metadata"] as? JObj else { continue }
                let filename = J.s(item["rawLyricFile"])
                if filename.range(of: "^[\\w-]+\\.ttml$", options: .regularExpression) == nil { continue }
                guard let titles = meta["musicName"] as? [Any], let artists = meta["artists"] as? [Any] else { continue }
                for t in titles {
                    for a in artists {
                        index[normalize(J.s(t)) + ":" + normalize(J.s(a))] = filename
                    }
                }
            }
            lock.lock()
            songbookCache = index
            songbookAt = Date()
            lock.unlock()
            return index
        } catch {
            lock.lock()
            defer { lock.unlock() }
            if let book = songbookCache { return book }
            songbookCache = index
            return index
        }
    }

    static func score(_ title: String, _ artist: String) -> String? {
        guard let filename = songbook()[normalize(title) + ":" + normalize(artist)] else { return nil }
        do {
            return try Net.getText(AMLL + "raw-lyrics/" + filename, readTimeout: 8, cap: 512_000)
        } catch {
            return nil
        }
    }
}

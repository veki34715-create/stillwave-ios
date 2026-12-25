import Foundation

enum Imports {
    static let IMPORT_ERROR = "Couldn\u{2019}t read this playlist. Use the full HTTPS link to a public Spotify, YouTube, Apple Music or SoundCloud playlist."
    private static let BROWSER_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"
    private static let MAX_TRACKS = 500

    struct Result {
        let name: String
        let tracks: [JObj]
    }

    private static func rx(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: options)
    }

    private static let spotifyRe = rx("^/(?:intl-[\\w-]+/)?(?:embed/)?playlist/([a-zA-Z0-9]{22})/?$")
    private static let appleRe = rx("^/(?:[a-z]{2}/)?playlist/(?:[^/?#\\\\]+/)?pl\\.[\\w.-]+/?$")
    private static let soundcloudSetRe = rx("^/[\\w-]+/sets/[\\w-]+/?$")
    private static let shortRe = rx("^/[\\w-]+/?$")
    private static let listIdRe = rx("^[a-zA-Z0-9_-]{10,100}$")
    private static let videoIdRe = rx("^[a-zA-Z0-9_-]{11}$")

    private static func fullMatch(_ re: NSRegularExpression?, _ s: String) -> Bool {
        guard let re = re else { return false }
        let r = NSRange(s.startIndex..<s.endIndex, in: s)
        guard let m = re.firstMatch(in: s, options: [], range: r) else { return false }
        return m.range == r
    }

    private static func firstGroup(_ pattern: String, _ s: String, dotAll: Bool = false) -> String? {
        guard let re = rx(pattern, dotAll ? [.dotMatchesLineSeparators] : []) else { return nil }
        let r = NSRange(s.startIndex..<s.endIndex, in: s)
        guard let m = re.firstMatch(in: s, options: [], range: r), m.numberOfRanges > 1,
              let rr = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[rr])
    }

    private static func replace(_ s: String, _ pattern: String, _ with: String) -> String {
        guard let re = rx(pattern) else { return s }
        let r = NSRange(s.startIndex..<s.endIndex, in: s)
        return re.stringByReplacingMatches(in: s, options: [], range: r, withTemplate: with)
    }

    static func importUrl(_ url: String?) throws -> JObj {
        let trimmed = (url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.count > 2048 { throw SWError("Bad link") }
        let res = try parse(trimmed, 0)
        if res.tracks.isEmpty { throw SWError(IMPORT_ERROR) }
        let rows: [Any] = res.tracks.prefix(MAX_TRACKS).map { $0 as Any }
        return ["name": res.name, "tracks": rows]
    }

    private static func parse(_ url: String, _ depth: Int) throws -> Result {
        guard depth <= 3, let c = URLComponents(string: url),
              let scheme = c.scheme?.lowercased(), scheme == "https",
              let rawHost = c.host, !rawHost.isEmpty,
              c.port == nil, c.user == nil, c.password == nil
        else { throw SWError("Bad link") }
        let host = rawHost.lowercased()
        let path = c.path

        if (host == "spotify.link" || host == "spotify.app.link" || host == "on.soundcloud.com" || host == "apple.co")
            && fullMatch(shortRe, path) {
            guard let loc = try redirect(url) else { throw SWError("Bad link") }
            let next = URL(string: loc, relativeTo: URL(string: url))?.absoluteURL.absoluteString ?? loc
            return try parse(next, depth + 1)
        }
        if (host == "youtube.com" || host == "www.youtube.com" || host == "music.youtube.com") && path == "/playlist" {
            let list = c.queryItems?.first(where: { $0.name == "list" })?.value ?? ""
            guard fullMatch(listIdRe, list) else { throw SWError("Bad playlist id") }
            return try youTubePlaylist(list)
        }
        if host == "open.spotify.com", let m = firstGroup("^/(?:intl-[\\w-]+/)?(?:embed/)?playlist/([a-zA-Z0-9]{22})/?$", path) {
            return try spotify(page("https://open.spotify.com/embed/playlist/" + m))
        }
        if host == "music.apple.com" && fullMatch(appleRe, path) {
            return try apple(page("https://music.apple.com" + path))
        }
        if (host == "soundcloud.com" || host == "www.soundcloud.com" || host == "m.soundcloud.com")
            && fullMatch(soundcloudSetRe, path) {
            let clean = replace(path, "/+$", "")
            return try soundcloud(page("https://soundcloud.com" + clean))
        }
        throw SWError("Unsupported link")
    }

    private static func browserHeaders() -> [String: String] {
        [
            "User-Agent": BROWSER_UA,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "en-US,en;q=0.9",
        ]
    }

    private static final class RedirectCapture: NSObject, URLSessionTaskDelegate {
        var location: String?

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            location = response.value(forHTTPHeaderField: "Location")
            completionHandler(nil)
        }
    }

    private struct FetchResult {
        let status: Int
        let body: Data
        let location: String?
        let url: String
    }

    private static func fetch(_ url: String, headers: [String: String], timeout: Double, maxRedirects: Int, cap: Int) throws -> FetchResult {
        var current = url
        var hop = 0
        while true {
            guard let u = URL(string: current) else { throw SWError("Bad link") }
            var req = URLRequest(url: u)
            req.httpMethod = "GET"
            req.timeoutInterval = timeout
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.urlCache = nil
            let del = RedirectCapture()
            let session = URLSession(configuration: cfg, delegate: del, delegateQueue: nil)
            var outData: Data?
            var outResp: HTTPURLResponse?
            var outErr: Error?
            let sem = DispatchSemaphore(value: 0)
            let task = session.dataTask(with: req) { d, r, e in
                outData = d
                outResp = r as? HTTPURLResponse
                outErr = e
                sem.signal()
            }
            task.resume()
            sem.wait()
            session.finishTasksAndInvalidate()
            if let e = outErr { throw SWError(e.localizedDescription) }
            guard let resp = outResp else { throw SWError("No response") }
            let code = resp.statusCode
            if code >= 300 && code < 400 {
                let loc = del.location ?? resp.value(forHTTPHeaderField: "Location")
                if hop >= maxRedirects {
                    if maxRedirects == 0 { return FetchResult(status: code, body: Data(), location: loc, url: current) }
                    if loc == nil { throw SWError("HTTP \(code)") }
                    throw SWError("Too many redirects")
                }
                guard let l = loc else { throw SWError("HTTP \(code)") }
                current = URL(string: l, relativeTo: u)?.absoluteURL.absoluteString ?? l
                hop += 1
                continue
            }
            let data = outData ?? Data()
            if data.count > cap { throw SWError("Too large") }
            return FetchResult(status: code, body: data, location: nil, url: current)
        }
    }

    private static func redirect(_ url: String) throws -> String? {
        let r = try fetch(url, headers: browserHeaders(), timeout: 12, maxRedirects: 0, cap: 1_000_000)
        if r.status >= 300 && r.status < 400 { return r.location }
        return nil
    }

    private static func page(_ url: String) throws -> String {
        let r = try fetch(url, headers: browserHeaders(), timeout: 15, maxRedirects: 4, cap: 8_000_000)
        if r.status < 200 || r.status >= 300 { throw SWError("HTTP \(r.status)") }
        return String(data: r.body, encoding: .utf8) ?? String(decoding: r.body, as: UTF8.self)
    }

    private static func script(_ html: String, _ attrPattern: String) -> String? {
        firstGroup("<script[^>]+" + attrPattern + "[^>]*>(.*?)</script>", html, dotAll: true)
    }

    private static func source(_ title: String?, _ artist: String?, _ seconds: Double) -> JObj {
        let t = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let a = (artist ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            "title": t.count > 250 ? String(t.prefix(250)) : t,
            "artist": a.count > 200 ? String(a.prefix(200)) : a,
            "seconds": seconds > 0 ? seconds : 0,
        ]
    }

    private static func spotify(_ html: String) throws -> Result {
        guard let body = script(html, "id=\"__NEXT_DATA__\""), let root = J.decode(body) as? JObj,
              let entity = J.obj(root, ["props", "pageProps", "state", "data", "entity"]) else { throw SWError("No data") }
        var out: [JObj] = []
        if let list = entity["trackList"] as? [Any] {
            for x in list where out.count < MAX_TRACKS {
                guard let x = x as? JObj else { continue }
                let title = J.s(x["title"])
                if title.isEmpty { continue }
                out.append(source(title, J.s(x["subtitle"]), J.num(x["duration"]) / 1000.0))
            }
        }
        let name = J.s(entity["name"])
        return Result(name: name.isEmpty ? "Playlist" : name, tracks: out)
    }

    private static func apple(_ html: String) throws -> Result {
        var rows: [JObj] = []
        if let body = script(html, "id=\"serialized-server-data\""), let data = J.decode(body) {
            walkApple(data, &rows)
        }
        guard let schemaText = script(html, "type=\"application/ld\\+json\""), let schema = J.decode(schemaText) as? JObj else {
            throw SWError("No data")
        }
        if rows.isEmpty, let tracks = schema["track"] as? [Any] {
            for t in tracks where rows.count < MAX_TRACKS {
                guard let t = t as? JObj else { continue }
                let by = t["byArtist"] as? JObj
                let title = J.s(t["name"])
                if title.isEmpty { continue }
                rows.append(source(title, by == nil ? "" : J.s(by?["name"]), 0))
            }
        }
        let name = J.s(schema["name"])
        return Result(name: name.isEmpty ? "Playlist" : name, tracks: rows)
    }

    private static func walkApple(_ o: Any, _ out: inout [JObj]) {
        if out.count >= MAX_TRACKS { return }
        if let a = o as? [Any] {
            for e in a {
                if out.count >= MAX_TRACKS { break }
                walkApple(e, &out)
            }
            return
        }
        guard let j = o as? JObj else { return }
        let id = J.s(j["id"])
        let title = J.s(j["title"])
        if id.hasPrefix("track-lockup") && !title.isEmpty {
            var artist = J.s(j["artistName"])
            if artist.isEmpty, let links = j["subtitleLinks"] as? [Any] {
                var parts: [String] = []
                for l in links {
                    guard let l = l as? JObj else { continue }
                    let t = J.s(l["title"])
                    if t.isEmpty { continue }
                    parts.append(t)
                }
                artist = parts.joined(separator: ", ")
            }
            let d = J.num(j["duration"])
            out.append(source(title, artist, d > 10000 ? d / 1000.0 : d))
            return
        }
        for (_, v) in j {
            if out.count >= MAX_TRACKS { break }
            walkApple(v, &out)
        }
    }

    private static func soundcloud(_ html: String) throws -> Result {
        guard let m = firstGroup("window\\.__sc_hydration\\s*=\\s*(\\[.*?\\]);", html, dotAll: true),
              let arr = J.decode(m) as? [Any] else { throw SWError("No data") }
        var data: JObj?
        for it in arr {
            guard let item = it as? JObj else { continue }
            if J.s(item["hydratable"]) == "playlist", let d = item["data"] as? JObj {
                data = d
                break
            }
        }
        guard let data = data else { throw SWError("No playlist") }
        var out: [JObj] = []
        if let list = data["tracks"] as? [Any] {
            for x in list where out.count < MAX_TRACKS {
                guard let x = x as? JObj else { continue }
                var title = J.s(x["title"])
                if title.isEmpty { continue }
                var artist = J.s((x["publisher_metadata"] as? JObj)?["artist"])
                if artist.isEmpty { artist = J.s((x["user"] as? JObj)?["username"]) }
                if let r = title.range(of: " - ") {
                    artist = String(title[..<r.lowerBound])
                    title = String(title[r.upperBound...])
                }
                var dur = J.num(x["full_duration"])
                if dur <= 0 { dur = J.num(x["duration"]) }
                dur = dur / 1000.0
                if dur <= 30 { dur = 0 }
                out.append(source(title, artist, dur))
            }
        }
        let name = J.s(data["title"])
        return Result(name: name.isEmpty ? "Playlist" : name, tracks: out)
    }

    private static func youTubePlaylist(_ listId: String) throws -> Result {
        var res = try YT.api("browse", ["browseId": "VL" + listId])
        var header = YT.find(res, "musicDetailHeaderRenderer")
            ?? YT.find(res, "musicEditablePlaylistDetailHeaderRenderer")
            ?? YT.find(res, "musicResponsiveHeaderRenderer")
        var name = YT.joined(header?["title"] as? JObj) ?? ""
        if name.isEmpty, let meta = res["metadata"] as? JObj {
            name = J.str(meta, "playlistMetadataRenderer", "title")
        }
        if name.isEmpty { name = "Playlist" }
        var out: [JObj] = []
        let shelf = YT.find(res, "musicPlaylistShelfRenderer")
        var token = continuation(shelf)
        collectShelf(shelf?["contents"] as? [Any], &out)
        var pages = 0
        while !token.isEmpty && out.count < MAX_TRACKS && pages < 30 {
            pages += 1
            res = try YT.api("browse", ["continuation": token])
            guard let cont = YT.find(res, "musicPlaylistShelfContinuation") else { break }
            collectShelf(cont["contents"] as? [Any], &out)
            let next = continuation(cont)
            if next == token { break }
            token = next
        }
        return Result(name: name, tracks: out)
    }

    private static func continuation(_ holder: JObj?) -> String {
        guard let c = holder?["continuations"] as? [Any], let first = YT.at(c, 0) else { return "" }
        if let d = first["nextContinuationData"] as? JObj { return J.s(d["continuation"]) }
        if let d = first["nextRadioContinuationData"] as? JObj { return J.s(d["continuation"]) }
        return ""
    }

    private static func collectShelf(_ items: [Any]?, _ out: inout [JObj]) {
        guard let items = items else { return }
        for item in items where out.count < MAX_TRACKS {
            guard let it = item as? JObj, let row = it["musicResponsiveListItemRenderer"] as? JObj else { continue }
            guard let song = YT.parseSong(row, nil) else { continue }
            if !fullMatch(videoIdRe, J.s(song["id"])) { continue }
            let src = source(J.s(song["name"]), firstArtist(song), parseSeconds(J.s(song["duration"])))
            out.append(src)
        }
    }

    static func match(_ title: String?, _ artist: String?, _ seconds: Double, _ similar: Bool = false) throws -> JObj {
        let t = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let a = (artist ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let artistName = firstArtistPart(a)
        var queries: [String] = []
        if similar && !artistName.isEmpty {
            addQuery(&queries, artistName)
        } else {
            addQuery(&queries, (t + " " + a).trimmingCharacters(in: .whitespaces))
            let clean = cleanTitle(t)
            if !clean.isEmpty && norm(clean) != norm(t) {
                addQuery(&queries, (clean + " " + a).trimmingCharacters(in: .whitespaces))
            }
            if !a.isEmpty { addQuery(&queries, clean.isEmpty ? t : clean) }
            if !artistName.isEmpty { addQuery(&queries, artistName) }
        }
        var pool: [JObj] = []
        var seen = Set<String>()
        var failure: Error?
        var ranked = Ranked(exact: false, options: [], score: 0)
        for (qi, q0) in queries.enumerated() {
            let lastResort = qi == queries.count - 1 && !artistName.isEmpty
            if lastResort && !pool.isEmpty { break }
            var query = q0
            if query.count > 150 { query = String(query.prefix(150)) }
            do {
                let found = try YT.searchSongsCached(query)
                for f in found {
                    guard let x = f as? JObj else { continue }
                    let id = J.s(x["id"])
                    let key = !id.isEmpty ? id : norm(J.s(x["name"])) + "|" + norm(firstArtist(x))
                    if seen.insert(key).inserted { pool.append(x) }
                }
            } catch {
                failure = error
            }
            if !pool.isEmpty {
                ranked = rank(t, a, seconds, pool)
                if ranked.exact { break }
                if qi < queries.count - 1 && ranked.score >= 0.8 { break }
            }
        }
        if pool.isEmpty, let failure = failure { throw failure }
        return ["exact": ranked.exact, "options": ranked.options]
    }

    private struct Ranked {
        let exact: Bool
        let options: [JObj]
        let score: Double
    }

    private static func rank(_ t: String, _ a: String, _ seconds: Double, _ tracks: [JObj]) -> Ranked {
        let nTitle = norm(t)
        let nClean = norm(cleanTitle(t))
        let nArtist = norm(firstArtistPart(a))
        let n = tracks.count
        var order = Array(0..<n)
        var score = [Double](repeating: 0, count: n)
        var exact = [Bool](repeating: false, count: n)
        for i in 0..<n {
            let x = tracks[i]
            let rawName = J.s(x["name"])
            let nName = norm(rawName)
            let nCleanName = norm(cleanTitle(rawName))
            let dur = parseSeconds(J.s(x["duration"]))
            let delta = (seconds > 0 && dur > 0) ? abs(seconds - dur) : 0
            let hasArtist = artistMatches(nArtist, x["artists"] as? [Any], nName)
            exact[i] = !nArtist.isEmpty && !nTitle.isEmpty && nTitle == nName && hasArtist && delta <= 6
            var sim = similarity(nTitle, nName)
            if !nClean.isEmpty && !nCleanName.isEmpty { sim = max(sim, similarity(nClean, nCleanName)) }
            score[i] = sim + (hasArtist ? 0.55 : 0) - min(delta / 200.0, 0.3)
        }
        order.sort { i1, i2 in
            if exact[i1] != exact[i2] { return exact[i1] && !exact[i2] }
            return score[i1] > score[i2]
        }
        var options: [JObj] = []
        var seen = Set<String>()
        for idx in order {
            if options.count >= 6 { break }
            let x = tracks[idx]
            var key = norm(J.s(x["name"]))
            if let artists = x["artists"] as? [Any] {
                for aj in artists {
                    key += "|" + norm(J.s((aj as? JObj)?["name"]))
                }
            }
            if seen.insert(key).inserted { options.append(x) }
        }
        let top = order.first.map { exact[$0] } ?? false
        let best = order.first.map { score[$0] } ?? 0
        return Ranked(exact: top, options: options, score: best)
    }

    private static func addQuery(_ list: inout [String], _ q: String) {
        let v = q.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { return }
        let key = norm(v)
        if list.contains(where: { norm($0) == key }) { return }
        list.append(v)
    }

    private static func firstArtistPart(_ artist: String) -> String {
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return "" }
        if let r = a.range(of: ", | & | feat\\.? | ft\\.? | x ", options: .regularExpression) {
            return String(a[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return a
    }

    private static func firstArtist(_ song: JObj) -> String {
        guard let a = YT.at(song["artists"] as? [Any], 0) else { return "" }
        return J.s(a["name"])
    }

    private static func parseSeconds(_ duration: String) -> Double {
        if duration.isEmpty { return 0 }
        var seconds: Double = 0
        for part in duration.split(separator: ":") {
            let p = part.trimmingCharacters(in: .whitespaces)
            if !p.isEmpty, let v = Double(p) { seconds = seconds * 60 + v }
        }
        return seconds
    }

    private static func artistMatches(_ nArtist: String, _ artists: [Any]?, _ nName: String) -> Bool {
        if nArtist.isEmpty { return false }
        if let artists = artists {
            for aj in artists {
                guard let aj = aj as? JObj else { continue }
                let n = norm(J.s(aj["name"]))
                if n.isEmpty { continue }
                if n == nArtist || n.contains(nArtist) || (n.count >= 3 && nArtist.contains(n)) { return true }
            }
        }
        return nName.hasPrefix(nArtist + " ") || nName.contains(" " + nArtist + " ")
    }

    private static func cleanTitle(_ s: String?) -> String {
        var out = s ?? ""
        out = replace(out, "(?i)\\s*[\\[(][^\\])]*(?:feat\\.?|ft\\.?|with |remaster|live|radio edit|single version|album version|edit|mono|stereo|deluxe|bonus|explicit|clean|acoustic|demo|instrumental|extended|version)[^\\])]*[\\])]", " ")
        out = replace(out, "(?i)\\s+-\\s+(?:\\d{4}\\s+)?(?:remaster(?:ed)?|live|radio edit|single version|album version|edit|mono|stereo|deluxe|bonus|explicit|clean|acoustic|demo|instrumental|extended|version|feat\\.?.{0,60}|ft\\.?.{0,60})$", " ")
        out = replace(out, "(?i)\\s+(?:feat\\.|ft\\.)\\s+[^()\\[\\]]+$", " ")
        out = out.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func norm(_ s: String?) -> String {
        guard let s = s, !s.isEmpty else { return "" }
        let folded = s.lowercased().folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        guard let re = rx("[\\p{L}\\p{N}_]+") else { return folded }
        var parts: [String] = []
        re.enumerateMatches(in: folded, options: [], range: NSRange(folded.startIndex..<folded.endIndex, in: folded)) { m, _, _ in
            if let m = m, let r = Range(m.range, in: folded) { parts.append(String(folded[r])) }
        }
        return parts.joined(separator: " ")
    }

    private static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a)
        let y = Array(b)
        let maxLen = max(x.count, y.count)
        if maxLen == 0 { return 0 }
        if x.count == 0 || y.count == 0 { return 0 }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            let t = prev
            prev = cur
            cur = t
        }
        return 1.0 - Double(prev[y.count]) / Double(maxLen)
    }
}

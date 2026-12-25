import Foundation

final class ResultsBox {
    private let lock = NSLock()
    private var values: [Any?]

    init(_ count: Int) {
        values = Array(repeating: nil, count: count)
    }

    var count: Int { values.count }

    func set(_ i: Int, _ v: Any) {
        lock.lock()
        values[i] = v
        lock.unlock()
    }

    func get(_ i: Int) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        return values[i]
    }
}

enum YT {
    private static let BASE = "https://music.youtube.com/youtubei/v1/"
    private static let P_SONGS = "EgWKAQIIAWoMEA4QChADEAQQCRAF"
    private static let P_ARTISTS = "EgWKAQIgAWoMEA4QChADEAQQCRAF"
    private static let P_ALBUMS = "EgWKAQIYAWoMEA4QChADEAQQCRAF"

    static let PICKS = [
        "Save Your Tears The Weeknd", "Birds of a Feather Billie Eilish", "Pink + White Frank Ocean",
        "Good Days SZA", "Nights Like This The Kid Laroi", "Espresso Sabrina Carpenter",
        "Die With A Smile Lady Gaga", "Ivy Frank Ocean", "Supercut Lorde", "Saturn SZA",
        "Midnight City M83", "As It Was Harry Styles",
    ]
    static let NAMES = [
        "SZA", "Sabrina Carpenter", "The Weeknd", "Kendrick Lamar", "Rihanna", "Billie Eilish",
        "Lana Del Rey", "Drake", "Ariana Grande", "Tyler The Creator", "Bruno Mars", "Olivia Rodrigo",
    ]

    private static let store = MemoStore(cap: 64)
    private static let homeFlight = SingleFlight()
    private static let context: JObj = [
        "client": ["clientName": "WEB_REMIX", "clientVersion": "1.20261224.01.00", "hl": "en"],
        "user": [String: Any](),
    ]

    private static func memo(_ key: String, _ ttl: TimeInterval, _ fn: () throws -> Any) throws -> Any {
        if let hit = store.get(key, ttl) { return hit }
        return try homeFlight.run(key) {
            if let hit = store.get(key, ttl) { return hit }
            let value = try fn()
            store.put(key, value)
            return value
        }
    }

    static func api(_ action: String, _ body: JObj) throws -> JObj {
        var last: Error?
        for attempt in 0..<3 {
            var payload = body
            payload["context"] = context
            do {
                let data = try Net.post("\(BASE)\(action)?alt=json&prettyPrint=false", json: payload)
                guard let parsed = J.decode(data), let out = parsed as? JObj else {
                    throw SWError("Bad response")
                }
                return out
            } catch {
                last = error
                if !isTransient(error) || attempt == 2 { throw error }
                Thread.sleep(forTimeInterval: 0.3 * Double(attempt + 1))
            }
        }
        throw last ?? SWError("Request failed")
    }

    static func obj(_ root: Any?, _ keys: String...) -> JObj? { J.obj(root, keys) }

    static func arr(_ root: Any?, _ keys: String...) -> [Any]? { J.arr(root, keys) }

    static func str(_ root: Any?, _ keys: String...) -> String { J.str(root, keys) }

    static func at(_ a: [Any]?, _ i: Int) -> JObj? { J.at(a, i) }

    static func s(_ o: Any?) -> String { J.s(o) }

    static func find(_ root: JObj?, _ key: String) -> JObj? {
        guard let root = root else { return nil }
        var queue: [JObj] = [root]
        var head = 0
        var seen = 0
        while head < queue.count && seen < 200000 {
            seen += 1
            let cur = queue[head]
            head += 1
            if let v = cur[key] as? JObj { return v }
            for (_, c) in cur {
                if let d = c as? JObj { queue.append(d) }
                else if let a = c as? [Any] { pushAll(&queue, a) }
            }
        }
        return nil
    }

    private static func pushAll(_ queue: inout [JObj], _ a: [Any]) {
        for e in a {
            if let d = e as? JObj { queue.append(d) }
            else if let nested = e as? [Any] { pushAll(&queue, nested) }
        }
    }

    static func runs(_ text: JObj?) -> [Any]? {
        guard let text = text else { return nil }
        return text["runs"] as? [Any]
    }

    static func joined(_ text: JObj?) -> String? {
        guard let text = text else { return nil }
        if let r = runs(text) {
            var sb = ""
            for case let run as JObj in r { sb += str(run, "text") }
            return sb
        }
        if let st = text["simpleText"] as? String { return st }
        return nil
    }

    static func photo(_ thumbs: [Any]?, _ size: Int) -> String {
        guard let thumbs = thumbs, let last = thumbs.last as? JObj else { return "" }
        let url = str(last, "url")
        if url.isEmpty { return "" }
        return url.replacingOccurrences(of: "=w\\d+-h\\d+", with: "=w\(size)-h\(size)", options: .regularExpression)
    }

    static func thumbsOf(_ item: JObj?) -> [Any]? {
        guard let item = item else { return nil }
        if let a = arr(item, "thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails") { return a }
        if let a = arr(item, "thumbnail", "thumbnails") { return a }
        if let a = arr(item, "thumbnailRenderer", "musicThumbnailRenderer", "thumbnail", "thumbnails") { return a }
        if let a = arr(item, "thumbnailRenderer", "thumbnail", "thumbnails") { return a }
        if let a = item["thumbnail"] as? [Any] { return a }
        if let a = arr(item, "thumbnails") { return a }
        return nil
    }

    private static func photoOf(_ item: JObj?, _ size: Int) -> String {
        photo(thumbsOf(item), size)
    }

    static func browseId(_ o: JObj?) -> String {
        str(o, "browseEndpoint", "browseId")
    }

    static func pageType(_ run: JObj?) -> String {
        str(run, "navigationEndpoint", "browseEndpoint", "browseEndpointContextSupportedConfigs", "browseEndpointContextMusicConfig", "pageType")
    }

    static func flexRuns(_ item: JObj?, _ col: Int) -> [Any]? {
        guard let item = item, let fc = item["flexColumns"] as? [Any], col >= 0, col < fc.count else { return nil }
        let c = fc[col] as? JObj
        return runs(obj(c, "musicResponsiveListItemFlexColumnRenderer", "text"))
    }

    private static func fixedText(_ item: JObj) -> String {
        let fc = item["fixedColumns"] as? [Any]
        let col = at(fc, 0)
        let r = obj(col, "musicResponsiveListItemFixedColumnRenderer")
        let t = joined(obj(r, "text"))
        return (t ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isDuration(_ text: String) -> Bool {
        text.range(of: "^\\d+:\\d+$", options: .regularExpression) != nil
    }

    private static func isYear(_ text: String) -> Bool {
        text.range(of: "^\\d{4}$", options: .regularExpression) != nil
    }

    static func artistRef(_ id: String, _ name: String?) -> JObj {
        ["id": id, "name": name ?? ""]
    }

    static func parseSong(_ item: JObj?, _ parent: JObj?) -> JObj? {
        guard let item = item else { return nil }
        if let avail = item["isAvailable"], !(avail is NSNull) {
            if !(avail as? Bool ?? false) { return nil }
        }
        let f0 = flexRuns(item, 0)
        let first = at(f0, 0)
        let title = str(first, "text")
        var vid = str(item, "playlistItemData", "videoId")
        if vid.isEmpty { vid = str(first, "navigationEndpoint", "watchEndpoint", "videoId") }
        if vid.isEmpty || title.isEmpty { return nil }

        var artists: [(String, String)] = []
        var seenArtists = Set<String>()
        var album: JObj?
        var dur: String?
        let cols = (item["flexColumns"] as? [Any])?.count ?? 0
        if cols > 1 {
            for c in 1..<cols {
                guard let runs = flexRuns(item, c) else { continue }
                for case let run as JObj in runs {
                    let text = str(run, "text")
                    let type = pageType(run)
                    let id = browseId(obj(run, "navigationEndpoint"))
                    if type.hasSuffix("MUSIC_PAGE_TYPE_ARTIST") && !id.isEmpty {
                        if !seenArtists.contains(id) {
                            seenArtists.insert(id)
                            artists.append((id, text))
                        }
                    } else if type.hasSuffix("MUSIC_PAGE_TYPE_ALBUM") && !id.isEmpty && album == nil {
                        album = ["name": text, "id": id]
                    } else if dur == nil && isDuration(text.trimmingCharacters(in: .whitespaces)) {
                        dur = text.trimmingCharacters(in: .whitespaces)
                    }
                }
            }
        }
        if dur == nil {
            let fx = fixedText(item)
            if isDuration(fx) { dur = fx }
        }

        var artistArr: [Any]
        if artists.isEmpty {
            artistArr = (parent?["artists"] as? [Any]) ?? []
        } else {
            artistArr = artists.map { artistRef($0.0, $0.1) }
        }

        var img = photoOf(item, 480)
        if img.isEmpty, let p = parent { img = str(p, "img") }

        var albumOut: Any = NSNull()
        if let a = album {
            albumOut = a
        } else if let p = parent, let pa = p["album"], !(pa is NSNull) {
            albumOut = pa
        }

        let durOut: Any = dur != nil ? dur! : NSNull()
        let song: JObj = [
            "id": vid,
            "name": title,
            "artists": artistArr,
            "img": img,
            "duration": durOut,
            "album": albumOut,
        ]
        return song
    }

    private static func searchRaw(_ q: String, _ params: String) throws -> [Any] {
        let res = try api("search", ["query": q, "params": params])
        let shelf = find(res, "musicShelfRenderer")
        let items = shelf?["contents"] as? [Any]
        return items ?? []
    }

    private static func parseList(_ items: [Any], _ artistKind: Bool, _ albumKind: Bool) -> [Any] {
        var out: [Any] = []
        for raw in items {
            guard let rawObj = raw as? JObj, let it = obj(rawObj, "musicResponsiveListItemRenderer") else { continue }
            let f0 = flexRuns(it, 0)
            guard let first = at(f0, 0) else { continue }
            let name = str(first, "text")
            var id = browseId(obj(first, "navigationEndpoint"))
            if id.isEmpty { id = browseId(obj(it, "navigationEndpoint")) }
            if id.isEmpty { continue }
            var row: JObj = ["id": id, "name": name, "img": photoOf(it, 480)]
            if albumKind {
                var sub: String?
                let cols = (it["flexColumns"] as? [Any])?.count ?? 0
                if cols > 1 {
                    for c in 1..<cols {
                        guard sub == nil else { break }
                        guard let runs = flexRuns(it, c) else { continue }
                        for case let run as JObj in runs {
                            let t = str(run, "text").trimmingCharacters(in: .whitespaces)
                            if isYear(t) {
                                sub = t
                                break
                            }
                        }
                    }
                }
                row["sub"] = sub ?? NSNull()
            }
            out.append(row)
        }
        return out
    }

    static func searchSongs(_ q: String) throws -> [Any] {
        let items = try searchRaw(q, P_SONGS)
        var out: [Any] = []
        for raw in items {
            let it = obj(raw as? JObj, "musicResponsiveListItemRenderer")
            if let song = parseSong(it, nil) { out.append(song) }
        }
        return out
    }

    static func searchArtists(_ q: String) throws -> [Any] {
        parseList(try searchRaw(q, P_ARTISTS), true, false)
    }

    static func searchAlbums(_ q: String) throws -> [Any] {
        parseList(try searchRaw(q, P_ALBUMS), false, true)
    }

    static func searchSongsCached(_ q: String) throws -> [Any] {
        let v = try memo("songs:" + q, 6 * 3600) { try searchSongs(q) }
        return (v as? [Any]) ?? []
    }

    static func searchArtistsCached(_ q: String) throws -> [Any] {
        let v = try memo("artists:" + q, 6 * 3600) { try searchArtists(q) }
        return (v as? [Any]) ?? []
    }

    static func searchAlbumsCached(_ q: String) throws -> [Any] {
        let v = try memo("albums:" + q, 6 * 3600) { try searchAlbums(q) }
        return (v as? [Any]) ?? []
    }

    static func search(_ q: String) throws -> JObj {
        let v = try memo("search:" + q, 6 * 3600) {
            let group = DispatchGroup()
            let lock = NSLock()
            var songs: Any?
            var artists: Any?
            var albums: Any?
            var firstErr: Error?
            func launch(_ kind: Int) {
                group.enter()
                DispatchQueue.global().async {
                    defer { group.leave() }
                    do {
                        let result: Any
                        switch kind {
                        case 0: result = try searchSongsCached(q)
                        case 1: result = try searchArtistsCached(q)
                        default: result = try searchAlbumsCached(q)
                        }
                        lock.lock()
                        switch kind {
                        case 0: songs = result
                        case 1: artists = result
                        default: albums = result
                        }
                        lock.unlock()
                    } catch {
                        lock.lock()
                        if firstErr == nil { firstErr = error }
                        lock.unlock()
                    }
                }
            }
            launch(0)
            launch(1)
            launch(2)
            group.wait()
            if let e = firstErr { throw e }
            let out: JObj = [
                "songs": songs ?? [Any](),
                "artists": artists ?? [Any](),
                "albums": albums ?? [Any](),
            ]
            return out
        }
        guard let out = v as? JObj else { throw SWError("Bad search") }
        return out
    }

    static func radio(_ id: String) throws -> [Any] {
        let v = try memo("radio:" + id, 6 * 3600) {
            let body: JObj = [
                "enablePersistentPlaylistPanel": true,
                "isAudioOnly": true,
                "tunerSettingValue": "AUTOMIX_SETTING_NORMAL",
                "videoId": id,
                "playlistId": "RDAMVM" + id,
                "params": "wAEB",
            ]
            let res = try api("next", body)
            let tabs = arr(res, "contents", "singleColumnMusicWatchNextResultsRenderer", "tabbedRenderer", "watchNextTabbedResultsRenderer", "tabs")
            var panel = obj(at(tabs, 0), "tabRenderer", "content", "musicQueueRenderer", "content", "playlistPanelRenderer")
            if panel == nil { panel = find(res, "playlistPanelRenderer") }
            var out: [Any] = []
            if let items = panel?["contents"] as? [Any] {
                for raw in items {
                    let c = raw as? JObj
                    var v = obj(c, "playlistPanelVideoRenderer")
                    if v == nil { v = find(c, "playlistPanelVideoRenderer") }
                    guard let vv = v else { continue }
                    let vid = str(vv, "videoId")
                    if vid.isEmpty { continue }
                    var artists: [Any] = []
                    var album: JObj?
                    if let by = runs(obj(vv, "longBylineText")) {
                        for case let run as JObj in by {
                            let type = pageType(run)
                            let rid = browseId(obj(run, "navigationEndpoint"))
                            if type.hasSuffix("MUSIC_PAGE_TYPE_ARTIST") && !rid.isEmpty {
                                artists.append(artistRef(rid, str(run, "text")))
                            } else if type.hasSuffix("MUSIC_PAGE_TYPE_ALBUM") && !rid.isEmpty && album == nil {
                                album = ["name": str(run, "text"), "id": rid]
                            }
                        }
                    }
                    let albumOut: Any = album != nil ? album! : NSNull()
                    let row: JObj = [
                        "id": vid,
                        "name": joined(obj(vv, "title")) ?? "",
                        "artists": artists,
                        "img": "",
                        "duration": NSNull(),
                        "album": albumOut,
                    ]
                    out.append(row)
                }
            }
            return out
        }
        return (v as? [Any]) ?? []
    }

    private static func playlistSongs(_ browseId: String, _ artistId: String, _ artistName: String) throws -> [Any] {
        let bid = browseId.hasPrefix("VL") ? browseId : "VL" + browseId
        let res = try api("browse", ["browseId": bid])
        let parent: JObj = ["artists": [artistRef(artistId, artistName)]]
        guard let shelf = find(res, "musicPlaylistShelfRenderer"), let items = shelf["contents"] as? [Any] else { return [] }
        var out: [Any] = []
        for raw in items {
            let it = obj(raw as? JObj, "musicResponsiveListItemRenderer")
            if let song = parseSong(it, parent) { out.append(song) }
        }
        return out
    }

    static func artistDetail(_ id: String) throws -> JObj {
        let v = try memo("artist:" + id, 6 * 3600) {
            let res = try api("browse", ["browseId": id])
            var hdr = find(res, "musicImmersiveHeaderRenderer")
            if hdr == nil { hdr = find(res, "musicVisualHeaderRenderer") }
            if hdr == nil { hdr = find(res, "musicResponsiveHeaderRenderer") }
            let name = joined(obj(hdr, "title")) ?? ""
            var thumbs = arr(hdr, "thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails")
            if thumbs == nil { thumbs = thumbsOf(hdr) }
            let bio = joined(obj(hdr, "description"))
            let sub = joined(obj(hdr, "subscriptionButton", "subscribeButtonRenderer", "subscriberCountText"))

            let tabs = arr(res, "contents", "singleColumnBrowseResultsRenderer", "tabs")
            let sections = arr(at(tabs, 0), "tabRenderer", "content", "sectionListRenderer", "contents")
            var top: [Any] = []
            var playlist: String?
            var albums: [Any] = []
            var related: [Any] = []
            if let sections = sections {
                for raw in sections {
                    guard let sec = raw as? JObj else { continue }
                    if let shelf = obj(sec, "musicShelfRenderer") {
                        let st = joined(obj(shelf, "title"))
                        if let st = st, st.lowercased().contains("top songs") {
                            if let items = shelf["contents"] as? [Any] {
                                let parent: JObj = ["artists": [artistRef(id, name)]]
                                for item in items {
                                    let it = obj(item as? JObj, "musicResponsiveListItemRenderer")
                                    if let song = parseSong(it, parent) { top.append(song) }
                                }
                            }
                            let p = str(shelf, "bottomEndpoint", "browseEndpoint", "browseId")
                            if !p.isEmpty { playlist = p }
                        }
                        continue
                    }
                    guard let car = obj(sec, "musicCarouselShelfRenderer") else { continue }
                    let ct = joined(obj(car, "header", "musicCarouselShelfBasicHeaderRenderer", "title")) ?? ""
                    let low = ct.lowercased()
                    let isAlbums = low == "albums" || low.hasPrefix("singles")
                    let isArtists = low.contains("fans might also like") || low.contains("similar artists")
                    if !isAlbums && !isArtists { continue }
                    guard let items = car["contents"] as? [Any] else { continue }
                    for rawItem in items {
                        guard let two = obj(rawItem as? JObj, "musicTwoRowItemRenderer") else { continue }
                        let rid = str(two, "navigationEndpoint", "browseEndpoint", "browseId")
                        if rid.isEmpty { continue }
                        let tr = runs(obj(two, "title"))
                        var tname = ""
                        if let tr = tr, let firstRun = at(tr, 0) { tname = str(firstRun, "text") }
                        let img = photoOf(two, 480)
                        if isAlbums {
                            var year: String?
                            var firstSub: String?
                            if let sr = runs(obj(two, "subtitle")) {
                                for case let run as JObj in sr {
                                    let t = str(run, "text").trimmingCharacters(in: .whitespaces)
                                    if firstSub == nil && !t.isEmpty { firstSub = t }
                                    if isYear(t) { year = t }
                                }
                            }
                            let asub = year ?? firstSub
                            let subOut: Any = asub != nil ? asub! : NSNull()
                            albums.append(["id": rid, "name": tname, "img": img, "sub": subOut] as JObj)
                        } else {
                            related.append(["id": rid, "name": tname, "img": img] as JObj)
                        }
                    }
                }
            }
            if let playlist = playlist {
                if let pl = try? playlistSongs(playlist, id, name), !pl.isEmpty { top = pl }
            }
            let bioOut: Any = bio != nil ? bio! : NSNull()
            let subOut: Any = sub != nil ? sub! : NSNull()
            let out: JObj = [
                "id": id,
                "name": name,
                "img": photo(thumbs, 480),
                "bio": bioOut,
                "sub": subOut,
                "songs": top,
                "albums": albums,
                "artists": related,
            ]
            return out
        }
        guard let out = v as? JObj else { throw SWError("Bad artist") }
        return out
    }

    static func albumDetail(_ id: String) throws -> JObj {
        let v = try memo("album:" + id, 6 * 3600) {
            let res = try api("browse", ["browseId": id])
            let hdr = find(res, "musicResponsiveHeaderRenderer")
            let name = joined(obj(hdr, "title")) ?? ""
            let thumbs = thumbsOf(hdr)
            let img720 = photo(thumbs, 720)
            let img480 = photo(thumbs, 480)
            var year: String?
            if let sr = runs(obj(hdr, "subtitle")) {
                for case let run as JObj in sr {
                    let t = str(run, "text").trimmingCharacters(in: .whitespaces)
                    if isYear(t) {
                        year = t
                        break
                    }
                }
            }
            var artists: [Any] = []
            if let strap = runs(obj(hdr, "straplineTextOne")) {
                for case let run as JObj in strap {
                    let aid = browseId(obj(run, "navigationEndpoint"))
                    if !aid.isEmpty { artists.append(artistRef(aid, str(run, "text"))) }
                }
            }
            let parent: JObj = ["artists": artists, "img": img480, "album": name]
            var songs: [Any] = []
            let shelf = find(res, "musicShelfRenderer")
            if let items = shelf?["contents"] as? [Any] {
                for raw in items {
                    let it = obj(raw as? JObj, "musicResponsiveListItemRenderer")
                    if let song = parseSong(it, parent) { songs.append(song) }
                }
            }
            let yearOut: Any = year != nil ? year! : NSNull()
            let out: JObj = [
                "id": id,
                "name": name,
                "img": img720,
                "sub": yearOut,
                "artists": artists,
                "songs": songs,
            ]
            return out
        }
        guard let out = v as? JObj else { throw SWError("Bad album") }
        return out
    }

    static func home() throws -> JObj {
        if let cached = store.get("home", 3600) as? JObj { return cached }
        if let partial = store.get("homep", 120) as? JObj { return partial }
        let v = try homeFlight.run("home:flight") {
            let out = try loadHome()
            if complete(out) { store.put("home", out) } else { store.put("homep", out) }
            return out
        }
        guard let out = v as? JObj else { throw SWError("Bad home feed") }
        return out
    }

    private static func complete(_ feed: JObj) -> Bool {
        let artists = feed["artists"] as? [Any]
        let songs = feed["songs"] as? [Any]
        return artists?.count == NAMES.count && songs?.count == PICKS.count
    }

    private static func loadHome() throws -> JObj {
        let total = NAMES.count + PICKS.count
        let box = ResultsBox(total)
        let group = DispatchGroup()
        for idx in 0..<total {
            group.enter()
            DispatchQueue.global().async {
                Net.setFast(connect: 5000, read: 6000)
                defer {
                    Net.clearFast()
                    group.leave()
                }
                do {
                    let value: Any?
                    if idx < NAMES.count {
                        value = try firstRetry { try searchArtists(NAMES[idx]) }
                    } else {
                        value = try firstRetry { try searchSongs(PICKS[idx - NAMES.count]) }
                    }
                    if let value = value { box.set(idx, value) }
                } catch {
                }
            }
        }
        let finished = group.wait(timeout: .now() + 9.0) == .success
        let out = try buildHome(box)
        if !finished {
            Thread.detachNewThread {
                group.wait()
                if let full = try? buildHome(box), complete(full) { store.put("home", full) }
            }
        }
        return out
    }

    private static func buildHome(_ box: ResultsBox) throws -> JObj {
        var artists: [Any] = []
        var songs: [Any] = []
        for i in 0..<box.count {
            guard let v = box.get(i) else { continue }
            if i < NAMES.count { artists.append(v) } else { songs.append(v) }
        }
        if artists.isEmpty || songs.isEmpty {
            throw SWError("Home feed incomplete: \(artists.count) artists, \(songs.count) songs")
        }
        return ["artists": artists, "songs": songs]
    }

    private static func firstRetry(_ fetch: () throws -> [Any]) throws -> Any? {
        var last: Error?
        for attempt in 0..<2 {
            do {
                if let v = first(try fetch()) { return v }
            } catch {
                last = error
            }
            Thread.sleep(forTimeInterval: 0.4 * Double(attempt + 1))
        }
        throw last ?? SWError("No results")
    }

    private static func first(_ a: [Any]?) -> Any? {
        guard let a = a, let v = a.first else { return nil }
        if v is NSNull { return nil }
        return v
    }
}

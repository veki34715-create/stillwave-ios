import Foundation

final class AudioStore {
    static let shared = AudioStore()

    final class Download {
        let id: String
        var file: URL
        let part: URL
        var ext: String = "m4a"
        var received: Int64 = 0
        var total: Int64 = 0
        var done = false
        var failed = false
        var error: String = ""

        init(id: String, file: URL, part: URL) {
            self.id = id
            self.file = file
            self.part = part
        }
    }

    enum ServeOutcome {
        case fail(Int, String)
        case unsatisfiable(Int64)
        case stream(ServeStream)
    }

    final class ServeStream {
        let store: AudioStore
        let download: Download
        let status: Int
        let headers: [(String, String)]
        let start: Int64
        let end: Int64
        let head: Bool

        init(store: AudioStore, download: Download, status: Int, headers: [(String, String)], start: Int64, end: Int64, head: Bool) {
            self.store = store
            self.download = download
            self.status = status
            self.headers = headers
            self.start = start
            self.end = end
            self.head = head
        }

        func close() {
            store.release(download.id)
        }

        func copy(to write: (Data) throws -> Void) throws {
            defer { close() }
            if head { return }
            let d = download
            let store = self.store
            var stall = Date().timeIntervalSince1970 + 60
            var pos = start
            var fh: FileHandle?
            defer { try? fh?.close() }
            var emptyReads = 0
            while pos <= end {
                store.lock.lock()
                var finished = false
                var avail: Int64 = 0
                var failed = false
                while true {
                    if d.failed { failed = true; break }
                    finished = d.done
                    avail = finished ? max(d.total, d.received) : d.received
                    if avail > pos || finished { break }
                    let left = stall - Date().timeIntervalSince1970
                    if left <= 0 { store.lock.unlock(); throw SWError("Stalled") }
                    _ = store.lock.wait(until: Date(timeIntervalSinceNow: min(left, 0.5)))
                }
                if failed { store.lock.unlock(); throw SWError("Source failed") }
                let src = d.done ? d.file : d.part
                store.lock.unlock()
                if pos >= avail { break }
                if fh == nil {
                    guard let h = FileHandle(forReadingAtPath: src.path) else { throw SWError("Audio unavailable") }
                    fh = h
                }
                let want = min(Int64(65_536), min(avail, end + 1) - pos)
                if want <= 0 { break }
                try fh!.seek(toOffset: UInt64(pos))
                let data = try fh!.read(upToCount: Int(want)) ?? Data()
                if !data.isEmpty {
                    try write(data)
                    pos += Int64(data.count)
                    emptyReads = 0
                    stall = Date().timeIntervalSince1970 + 60
                    continue
                }
                if finished && pos >= avail { break }
                emptyReads += 1
                if emptyReads > 200 { throw SWError("Read failed") }
                usleep(10_000)
            }
        }
    }

    private struct Forbidden: Error {}

    let lock = NSCondition()
    private var tasks: [String: Download] = [:]
    private var active = Set<String>()
    private let dir: URL
    private let idRe = try! NSRegularExpression(pattern: "^[a-zA-Z0-9_-]{1,64}$")

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        dir = base.appendingPathComponent("audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func valid(_ id: String) -> Bool {
        let r = NSRange(id.startIndex..<id.endIndex, in: id)
        guard let m = idRe.firstMatch(in: id, options: [], range: r) else { return false }
        return m.range == r
    }

    private func fileSize(_ url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func cachedFile(_ id: String) -> (url: URL, ext: String)? {
        for ext in ["m4a", "webm"] {
            let u = dir.appendingPathComponent(id + "." + ext)
            if fileSize(u) > 0, FileManager.default.fileExists(atPath: u.path) { return (u, ext) }
        }
        return nil
    }

    private func ensure(_ id: String) -> Download {
        lock.lock()
        defer { lock.unlock() }
        if let d = tasks[id] {
            if (!d.failed && !d.done) || (d.done && fileSize(d.file) > 0) { return d }
            tasks.removeValue(forKey: id)
        }
        if let existing = cachedFile(id) {
            let sz = fileSize(existing.url)
            let d = Download(id: id, file: existing.url, part: dir.appendingPathComponent(id + ".part"))
            d.ext = existing.ext
            d.received = sz
            d.total = sz
            d.done = true
            tasks[id] = d
            return d
        }
        let d = Download(id: id, file: dir.appendingPathComponent(id + ".m4a"), part: dir.appendingPathComponent(id + ".part"))
        tasks[id] = d
        Thread.detachNewThread { [weak self] in self?.run(d) }
        return d
    }

    func warm(_ id: String) -> Bool {
        if !valid(id) { return false }
        let d = ensure(id)
        lock.lock()
        let failed = d.failed
        lock.unlock()
        return !failed
    }

    func release(_ id: String) {
        lock.lock()
        active.remove(id)
        lock.unlock()
    }

    func plan(_ id: String, _ rangeHeader: String?, _ head: Bool) -> ServeOutcome {
        if !valid(id) { return .fail(400, "Bad id") }
        lock.lock()
        active.insert(id)
        lock.unlock()
        let d = ensure(id)
        let deadline = Date().timeIntervalSince1970 + 120
        var unavailable = false
        var timedOut = false
        lock.lock()
        while true {
            if d.failed { unavailable = true; break }
            if d.done { break }
            let t = d.total
            if t > 0 && (head || d.received >= min(t, 12_288)) { break }
            let left = deadline - Date().timeIntervalSince1970
            if left <= 0 { timedOut = true; break }
            _ = lock.wait(until: Date(timeIntervalSinceNow: min(left, 0.5)))
        }
        let total = d.total
        let ext = d.ext
        lock.unlock()
        if unavailable {
            release(id)
            return .fail(502, unavailableText(d))
        }
        if timedOut {
            release(id)
            return .fail(504, "Timeout")
        }
        if total <= 0 {
            release(id)
            return .fail(502, unavailableText(d))
        }
        var start: Int64 = 0
        var end: Int64 = total - 1
        var hasRange = false
        var unsatisfiable = false
        if let raw = rangeHeader {
            let h = raw.trimmingCharacters(in: .whitespaces)
            if h.lowercased().hasPrefix("bytes=") {
                var spec = String(h.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                if let comma = spec.firstIndex(of: ",") { spec = String(spec[..<comma]).trimmingCharacters(in: .whitespaces) }
                if let dash = spec.firstIndex(of: "-") {
                    let a = String(spec[..<dash]).trimmingCharacters(in: .whitespaces)
                    let b = String(spec[spec.index(after: dash)...]).trimmingCharacters(in: .whitespaces)
                    if a.isEmpty {
                        if !b.isEmpty {
                            if let n = Int64(b), n > 0 {
                                start = max(0, total - n)
                                end = total - 1
                                hasRange = true
                            } else {
                                unsatisfiable = true
                            }
                        }
                    } else if let s = Int64(a) {
                        start = s
                        if !b.isEmpty, let e = Int64(b) { end = min(total - 1, e) } else { end = total - 1 }
                        hasRange = true
                    }
                }
            }
        }
        if hasRange && (start < 0 || start >= total || start > end) { unsatisfiable = true }
        if unsatisfiable {
            release(id)
            return .unsatisfiable(total)
        }
        let len = end - start + 1
        var hdrs: [(String, String)] = []
        hdrs.append(("Content-Type", mime(ext)))
        hdrs.append(("Accept-Ranges", "bytes"))
        hdrs.append(("Content-Length", String(len)))
        if hasRange {
            hdrs.append(("Content-Range", "bytes \(start)-\(end)/\(total)"))
        }
        hdrs.append(("Cache-Control", "no-store"))
        hdrs.append(("Connection", "close"))
        let stream = ServeStream(store: self, download: d, status: hasRange ? 206 : 200, headers: hdrs, start: start, end: end, head: head)
        return .stream(stream)
    }

    private func run(_ d: Download) {
        var last = "Audio unavailable"
        for attempt in 0..<2 {
            do {
                try fetch(d)
                return
            } catch is Forbidden {
                Resolver.shared.invalidate(d.id)
                last = "Audio unavailable"
                if attempt == 0 { usleep(300_000) }
            } catch {
                last = errorText(error)
                if attempt == 0 { usleep(400_000) }
            }
        }
        lock.lock()
        d.failed = true
        d.error = last.isEmpty ? "Audio unavailable" : last
        lock.broadcast()
        lock.unlock()
    }

    private func append(_ url: URL, _ data: Data) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            if !fm.createFile(atPath: url.path, contents: nil) { throw SWError("Cannot write cache") }
        }
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }
        try fh.seekToEnd()
        try fh.write(contentsOf: data)
    }

    private func fetch(_ d: Download) throws {
        let r = try Resolver.shared.resolve(d.id)
        if r.url.isEmpty { throw SWError("No audio") }
        let ua = r.headers["User-Agent"] ?? Net.ua
        let ext = r.ext.isEmpty ? "m4a" : r.ext
        lock.lock()
        d.ext = ext
        if r.size > 0 && d.total == 0 { d.total = r.size }
        lock.unlock()

        for _ in 0..<128 {
            let existing = fileSize(d.part)
            lock.lock()
            let tot = d.total
            lock.unlock()
            if tot > 0 && existing >= tot {
                try complete(d, existing)
                return
            }
            let chunk: Int64 = existing == 0 ? 262_144 : 1_048_576
            let headers = [
                "User-Agent": ua,
                "Accept-Encoding": "identity",
                "Range": "bytes=\(existing)-\(existing + chunk - 1)",
            ]
            let res = try Net.request("GET", r.url, headers: headers, readTimeout: 30, cap: 16 * 1024 * 1024)
            if res.status == 403 || res.status == 410 { throw Forbidden() }
            if res.status != 200 && res.status != 206 { throw SWError("HTTP \(res.status)") }
            let data = res.data
            var total: Int64 = tot
            if let cr = res.header("Content-Range"), let t = contentRangeTotal(cr) {
                if t > 0 { total = t }
            }
            if res.status == 200 && total <= 0 { total = Int64(data.count) }

            var skip = 0
            if res.status == 206 {
                if let cr = res.header("Content-Range"), let s = contentRangeStart(cr), s != existing {
                    if s > existing { throw SWError("Range did not advance") }
                    skip = Int(existing - s)
                }
            } else {
                skip = Int(existing)
            }
            if skip > data.count { throw SWError("Response shorter than existing data") }
            if res.status == 200 && skip > 0 && data.count == skip {
                if total <= 0 || total == existing {
                    try complete(d, existing)
                    return
                }
                throw SWError("Range did not advance")
            }
            let body = data.dropFirst(skip)
            if body.isEmpty {
                if total > 0 && existing >= total {
                    try complete(d, existing)
                    return
                }
                throw SWError("Range did not advance")
            }
            if total <= 0 { throw SWError("No length") }
            try append(d.part, Data(body))
            let received = existing + Int64(body.count)
            lock.lock()
            d.total = total
            d.received = received
            lock.broadcast()
            lock.unlock()
            if received >= total {
                try complete(d, received)
                return
            }
        }
        throw SWError("Download too long")
    }

    private func complete(_ d: Download, _ pos: Int64) throws {
        if pos <= 0 { throw SWError("Empty audio") }
        let fm = FileManager.default
        lock.lock()
        let finalURL = dir.appendingPathComponent(d.id + "." + d.ext)
        var ok = false
        if fm.fileExists(atPath: finalURL.path) {
            if (try? fm.removeItem(at: finalURL)) != nil { ok = true } else { ok = false }
        } else {
            ok = true
        }
        if ok && fm.fileExists(atPath: d.part.path) {
            do {
                try fm.moveItem(at: d.part, to: finalURL)
            } catch {
                lock.unlock()
                throw SWError("Rename failed")
            }
        }
        if !fm.fileExists(atPath: finalURL.path) {
            lock.unlock()
            throw SWError("Rename failed")
        }
        d.file = finalURL
        d.received = pos
        d.total = pos
        d.done = true
        lock.broadcast()
        lock.unlock()
        prune(d.id)
    }

    private func contentRangeStart(_ h: String) -> Int64? {
        guard let r = h.range(of: "bytes ") else { return nil }
        let rest = h[r.upperBound...]
        guard let dash = rest.firstIndex(of: "-") else { return nil }
        return Int64(rest[..<dash].trimmingCharacters(in: .whitespaces))
    }

    private func contentRangeTotal(_ h: String) -> Int64? {
        guard let slash = h.lastIndex(of: "/") else { return nil }
        let t = h[h.index(after: slash)...].trimmingCharacters(in: .whitespaces)
        return Int64(t)
    }

    private func mime(_ ext: String) -> String {
        switch ext.lowercased() {
        case "webm": return "audio/webm"
        case "ogg", "opus", "oga": return "audio/ogg"
        case "mp3": return "audio/mpeg"
        default: return "audio/mp4"
        }
    }

    private func unavailableText(_ d: Download) -> String {
        lock.lock()
        let why = d.error
        lock.unlock()
        if why.isEmpty { return "Audio unavailable" }
        let t = why.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cut = t.count > 200 ? String(t.prefix(200)) : t
        return "Audio unavailable: " + cut
    }

    func info() -> JObj {
        var bytes: Int64 = 0
        var songs = 0
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files {
                let n = f.lastPathComponent
                if n.hasSuffix(".m4a") || n.hasSuffix(".webm") {
                    bytes += fileSize(f)
                    songs += 1
                }
            }
        }
        return ["bytes": bytes, "songs": songs]
    }

    func clear(_ keep: String) -> JObj {
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files {
                let n = f.lastPathComponent
                guard n.hasSuffix(".m4a") || n.hasSuffix(".webm") || n.hasSuffix(".part") else { continue }
                guard let dot = n.lastIndex(of: ".") else { continue }
                let stem = String(n[..<dot])
                lock.lock()
                var busy = stem == keep || active.contains(stem)
                if let d = tasks[stem], !d.done && !d.failed { busy = true }
                lock.unlock()
                if busy { continue }
                try? FileManager.default.removeItem(at: f)
                lock.lock()
                tasks.removeValue(forKey: stem)
                lock.unlock()
            }
        }
        return info()
    }

    private func prune(_ keep: String) {
        let limit: Int64 = 1536 * 1024 * 1024
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        var audio: [(url: URL, size: Int64, mod: Date)] = []
        var total: Int64 = 0
        for f in files {
            let n = f.lastPathComponent
            if n.hasSuffix(".m4a") || n.hasSuffix(".webm") {
                let sz = fileSize(f)
                let mod = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date.distantPast
                audio.append((f, sz, mod))
                total += sz
            }
        }
        if total <= limit { return }
        audio.sort { $0.mod < $1.mod }
        for item in audio {
            if total <= limit { break }
            let n = item.url.lastPathComponent
            guard let dot = n.lastIndex(of: ".") else { continue }
            let stem = String(n[..<dot])
            lock.lock()
            var busy = stem == keep || active.contains(stem)
            if let d = tasks[stem], !d.done && !d.failed { busy = true }
            lock.unlock()
            if busy { continue }
            if (try? FileManager.default.removeItem(at: item.url)) != nil {
                total -= item.size
                lock.lock()
                tasks.removeValue(forKey: stem)
                lock.unlock()
            }
        }
    }
}

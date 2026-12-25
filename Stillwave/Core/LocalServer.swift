import Foundation
import Darwin

final class LocalServer {
    static let shared = LocalServer()

    private let stateLock = NSLock()
    private var listenFd: Int32 = -1
    private var acceptThread: Thread?
    private var running = false
    private var _port = 0

    private let workers = DispatchSemaphore(value: 32)
    private let MAX_LINE = 16384
    private let MAX_HEADERS = 128
    private let MAX_TARGET = 8192
    private let MAX_BODY = 65536
    private let MAX_DRAIN: Int64 = 1024 * 1024
    private let REQUEST_TIMEOUT = 30

    var port: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _port
    }

    private init() {}

    func start() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        if _port > 0 { return _port }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return 0 }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if bound != 0 {
            close(fd)
            return 0
        }
        if listen(fd, 64) != 0 {
            close(fd)
            return 0
        }
        var got = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &got) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &len)
            }
        }
        if ok != 0 {
            close(fd)
            return 0
        }
        _port = Int(UInt16(bigEndian: got.sin_port))
        listenFd = fd
        running = true
        let t = Thread { [weak self] in self?.acceptLoop() }
        t.name = "stillwave-accept"
        acceptThread = t
        t.start()
        return _port
    }

    func stop() {
        stateLock.lock()
        running = false
        let fd = listenFd
        listenFd = -1
        _port = 0
        stateLock.unlock()
        if fd >= 0 { shutdown(fd, SHUT_RDWR); close(fd) }
    }

    private var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    private func acceptLoop() {
        while isRunning {
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &addr) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    accept(listenFd, sa, &len)
                }
            }
            if cfd < 0 {
                if !isRunning { break }
                if errno == EINTR || errno == ECONNABORTED { continue }
                if errno == EBADF { break }
                usleep(20_000)
                continue
            }
            var one: Int32 = 1
            setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var tv = timeval(tv_sec: REQUEST_TIMEOUT, tv_usec: 0)
            setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            if workers.wait(timeout: .now()) == .timedOut {
                let fd = cfd
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    if let self = self { self.sendText(fd, 503, "Server busy") }
                    close(fd)
                }
                continue
            }
            let fd = cfd
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                autoreleasepool {
                    if let self = self {
                        let out = Out(fd)
                        self.handle(fd, out)
                    }
                }
                close(fd)
                self?.workers.signal()
            }
        }
    }

    // MARK: - Connection I/O

    final class Out {
        let fd: Int32
        var started = false
        init(_ fd: Int32) { self.fd = fd }
    }

    final class Sock {
        let fd: Int32
        private var buf = [UInt8]()
        private var pos = 0
        private var eof = false

        init(_ fd: Int32) { self.fd = fd }

        private func compact() {
            if pos > 0 {
                if pos >= buf.count {
                    buf.removeAll(keepingCapacity: true)
                } else if pos > 4096 {
                    buf.removeFirst(pos)
                } else {
                    return
                }
                pos = 0
            }
        }

        private func fill() -> Bool {
            if eof { return false }
            compact()
            var tmp = [UInt8](repeating: 0, count: 16384)
            while true {
                let n = recv(fd, &tmp, tmp.count, 0)
                if n > 0 {
                    buf.append(contentsOf: tmp[0..<n])
                    return true
                }
                if n == 0 { eof = true; return false }
                if errno == EINTR { continue }
                eof = true
                return false
            }
        }

        enum LineResult {
            case line(String)
            case eof
            case tooLong
        }

        func readLine(_ max: Int) -> LineResult {
            var bytes = [UInt8]()
            var gotAny = false
            while true {
                if pos >= buf.count {
                    if !fill() { break }
                }
                var found = false
                while pos < buf.count {
                    gotAny = true
                    let c = buf[pos]
                    pos += 1
                    if c == 10 { found = true; break }
                    if c == 13 { continue }
                    if bytes.count >= max { return .tooLong }
                    bytes.append(c)
                }
                if found { break }
            }
            if !gotAny && bytes.isEmpty { return .eof }
            return .line(String(decoding: bytes, as: UTF8.self))
        }

        func readExact(_ count: Int) -> Data {
            var out = Data()
            var left = count
            while left > 0 {
                if pos >= buf.count {
                    if !fill() { break }
                }
                let take = min(left, buf.count - pos)
                out.append(contentsOf: buf[pos..<(pos + take)])
                pos += take
                left -= take
            }
            return out
        }

        func drain(_ count: Int64) -> Bool {
            var left = count
            var tmp = [UInt8](repeating: 0, count: 16384)
            while left > 0 {
                if pos < buf.count {
                    let take = Int(min(Int64(buf.count - pos), left))
                    pos += take
                    left -= Int64(take)
                    continue
                }
                let n = recv(fd, &tmp, tmp.count, 0)
                if n > 0 {
                    left -= Int64(min(Int64(n), left))
                    continue
                }
                if n < 0 && errno == EINTR { continue }
                return false
            }
            return true
        }
    }

    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        if data.isEmpty { return true }
        var ok = true
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var off = 0
            let total = raw.count
            while off < total {
                let n = Darwin.send(fd, base + off, total - off, 0)
                if n > 0 { off += n; continue }
                if n < 0 && errno == EINTR { continue }
                ok = false
                return
            }
        }
        return ok
    }

    private func send(_ out: Out, _ code: Int, _ type: String, _ body: Data) {
        out.started = true
        let h = "HTTP/1.1 \(code) \(reason(code))\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        if writeAll(out.fd, Data(h.utf8)) && code != 204 && !body.isEmpty {
            _ = writeAll(out.fd, body)
        }
    }

    private func sendData(_ out: Out, _ code: Int, json: Any) {
        let data: Data
        if let s = json as? String {
            data = Data(J.jsonQuote(s).utf8)
        } else {
            data = J.encode(json)
        }
        send(out, code, "application/json; charset=utf-8", data)
    }

    private func sendText(_ fd: Int32, _ code: Int, _ text: String) {
        let body = Data(text.utf8)
        let h = "HTTP/1.1 \(code) \(reason(code))\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        if writeAll(fd, Data(h.utf8)) { _ = writeAll(fd, body) }
    }

    private func sendText(_ out: Out, _ code: Int, _ text: String) {
        send(out, code, "text/plain; charset=utf-8", Data(text.utf8))
    }

    private func reason(_ code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 202: return "Accepted"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 414: return "URI Too Long"
        case 416: return "Range Not Satisfiable"
        case 422: return "Unprocessable Entity"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        case 504: return "Gateway Timeout"
        default: return "Error"
        }
    }

    // MARK: - Request handling

    private func handle(_ fd: Int32, _ out: Out) {
        let sock = Sock(fd)
        do {
            try handleInner(sock, out)
        } catch {
            if !out.started {
                sendData(out, 502, json: ["detail": "Bad Gateway"])
            }
        }
    }

    private func handleInner(_ sock: Sock, _ out: Out) throws {
        let first: String
        switch sock.readLine(MAX_LINE) {
        case .line(let l): first = l
        case .eof, .tooLong: return
        }
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return }
        let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        if parts.count < 2 {
            sendText(out, 400, "Bad Request")
            return
        }
        let method = parts[0].uppercased()
        var target = parts[1]
        if target.count > MAX_TARGET {
            sendText(out, 414, "URI Too Long")
            return
        }
        var headers: [String: String] = [:]
        var count = 0
        while true {
            let hl: String
            switch sock.readLine(MAX_LINE) {
            case .line(let l): hl = l
            case .eof: hl = ""
            case .tooLong:
                sendText(out, 400, "Bad Request")
                return
            }
            if hl.isEmpty { break }
            count += 1
            if count > MAX_HEADERS {
                sendText(out, 400, "Bad Request")
                return
            }
            guard let colon = hl.firstIndex(of: ":") else { continue }
            let key = hl[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = hl[hl.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key.isEmpty { continue }
            if let prev = headers[key] {
                if key != "range" { headers[key] = prev + ", " + val }
            } else {
                headers[key] = val
            }
        }
        if method != "GET" && method != "HEAD" && method != "POST" {
            sendText(out, 405, "Method Not Allowed")
            return
        }
        if isAbsoluteTarget(target) { target = originPath(target) }
        let body = readBody(sock, headers)
        let qIndex = target.firstIndex(of: "?")
        let path = qIndex != nil ? String(target[..<qIndex!]) : target
        let query = parseQuery(qIndex != nil ? String(target[target.index(after: qIndex!)...]) : "")
        if path.hasPrefix("/api/") {
            var route = String(path.dropFirst(5))
            while route.count > 1 && route.hasSuffix("/") { route.removeLast() }
            do {
                try api(method, route, query, headers, body, out)
            } catch {
                if !out.started {
                    sendData(out, 502, json: ["detail": errorText(error)])
                }
            }
            return
        }
        staticFile(method, path, out)
    }

    private func api(_ method: String, _ route: String, _ q: [String: String], _ headers: [String: String], _ body: Data, _ out: Out) throws {
        if route == "version" {
            sendData(out, 200, json: ["version": "1.4.0"])
            return
        }
        if route == "search" {
            let query = (q["q"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if query.isEmpty {
                sendData(out, 200, json: ["songs": [Any](), "artists": [Any](), "albums": [Any]()])
                return
            }
            if q["songs"] == "1" {
                sendData(out, 200, json: ["songs": try YT.searchSongsCached(query)])
                return
            }
            sendData(out, 200, json: try YT.search(query))
            return
        }
        if route == "home" {
            sendData(out, 200, json: try YT.home())
            return
        }
        if route.hasPrefix("detail/") {
            let rest = String(route.dropFirst(7))
            if let slash = rest.firstIndex(of: "/"), slash != rest.startIndex {
                let kind = String(rest[..<slash])
                let id = decodePath(String(rest[rest.index(after: slash)...]))
                if kind == "artist" {
                    sendData(out, 200, json: try YT.artistDetail(id))
                    return
                }
                if kind == "album" {
                    sendData(out, 200, json: try YT.albumDetail(id))
                    return
                }
            }
        }
        if route.hasPrefix("radio/") {
            sendData(out, 200, json: try YT.radio(decodePath(String(route.dropFirst(6)))))
            return
        }
        if route.hasPrefix("lyrics/") {
            let title = q["title"]
            let name = q["name"]
            var lines: [Any] = []
            if let t = title, let n = name, !t.isEmpty {
                lines = try Lyrics.lyrics(t, n, num(q["duration"]))
            }
            sendData(out, 200, json: ["lines": lines, "pending": false])
            return
        }
        if route.hasPrefix("provider/") {
            let rest = String(route.dropFirst(9))
            var res: JObj?
            if let slash = rest.firstIndex(of: "/"), slash != rest.startIndex {
                let prov = String(rest[..<slash])
                res = Lyrics.lookup(prov, decodePath(String(rest[rest.index(after: slash)...])), q["title"] ?? "", q["name"] ?? "", Int(num(q["duration"])), q["album"] ?? "")
            }
            sendData(out, 200, json: res ?? JObj())
            return
        }
        if route == "score" {
            let text = Lyrics.score(q["title"] ?? "", q["name"] ?? "")
            let val: Any = text ?? NSNull()
            sendData(out, 200, json: ["text": val])
            return
        }
        if route == "storage" {
            sendData(out, 200, json: AudioStore.shared.info())
            return
        }
        if route == "storage/clear" {
            sendData(out, 200, json: AudioStore.shared.clear(q["keep"] ?? ""))
            return
        }
        if route.hasPrefix("audio/") {
            let id = decodePath(String(route.dropFirst(6)))
            if !AudioStore.shared.valid(id) {
                sendData(out, 400, json: ["detail": "Bad id"])
                return
            }
            switch AudioStore.shared.plan(id, headers["range"], method == "HEAD") {
            case .fail(let code, let msg):
                sendData(out, code, json: ["detail": msg])
            case .unsatisfiable(let total):
                sendRaw(out, 416, [("Content-Type", "text/plain; charset=utf-8"), ("Content-Range", "bytes */\(total)")], Data("Range Not Satisfiable".utf8))
            case .stream(let stream):
                var h = "HTTP/1.1 \(stream.status) \(reason(stream.status))\r\n"
                for (k, v) in stream.headers { h += "\(k): \(v)\r\n" }
                h += "\r\n"
                out.started = true
                if !writeAll(out.fd, Data(h.utf8)) {
                    stream.close()
                    return
                }
                if method == "HEAD" {
                    stream.close()
                    return
                }
                do {
                    try stream.copy { chunk in
                        if !writeAll(out.fd, chunk) { throw SWError("Client closed") }
                    }
                } catch {
                    // response already started; closing the socket ends the transfer
                }
            }
            return
        }
        if route.hasPrefix("warm/") || route.hasPrefix("next/") {
            let id = decodePath(String(route.drop(while: { $0 != "/" }).dropFirst()))
            let accepted = AudioStore.shared.valid(id) && AudioStore.shared.warm(id)
            sendData(out, 200, json: ["accepted": accepted])
            return
        }
        if route == "import" && method == "POST" {
            let parsed = J.decode(body) as? JObj
            let url = parsed?["url"] as? String ?? ""
            do {
                let res = try Imports.importUrl(url)
                sendData(out, 200, json: res)
            } catch {
                sendData(out, 422, json: ["detail": Imports.IMPORT_ERROR])
            }
            return
        }
        if route == "match" && method == "POST" {
            let req = (J.decode(body) as? JObj) ?? JObj()
            let title = (req["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = (req["artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty {
                sendData(out, 422, json: ["detail": "Title is required"])
                return
            }
            let res = try Imports.match(title, artist, J.num(req["seconds"]), J.bool(req["similar"]))
            sendData(out, 200, json: res)
            return
        }
        if route == "presence" {
            sendData(out, 200, json: ["ok": true])
            return
        }
        sendData(out, 404, json: ["detail": "Not Found"])
    }

    private func sendRaw(_ out: Out, _ code: Int, _ headers: [(String, String)], _ body: Data) {
        out.started = true
        var h = "HTTP/1.1 \(code) \(reason(code))\r\n"
        for (k, v) in headers { h += "\(k): \(v)\r\n" }
        h += "Content-Length: \(body.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        if writeAll(out.fd, Data(h.utf8)) && code != 204 && !body.isEmpty {
            _ = writeAll(out.fd, body)
        }
    }

    private func staticFile(_ method: String, _ path: String, _ out: Out) {
        var rel: String
        if path == "/" {
            rel = "index.html"
        } else if path.hasPrefix("/") {
            rel = decodePath(String(path.dropFirst()))
        } else {
            rel = ""
        }
        if !safeRelative(rel) {
            sendText(out, 400, "Bad path")
            return
        }
        let found = asset(rel) ?? (!rel.contains(".") ? asset("index.html") : nil)
        guard let body = found else {
            sendText(out, 404, "Not Found")
            return
        }
        out.started = true
        let cache = rel.hasPrefix("assets/") ? "public, max-age=86400" : "no-cache"
        let h = "HTTP/1.1 200 OK\r\nContent-Type: \(mime(rel))\r\nContent-Length: \(body.count)\r\nCache-Control: \(cache)\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        if writeAll(out.fd, Data(h.utf8)) && method != "HEAD" {
            _ = writeAll(out.fd, body)
        }
    }

    private static let assetsRoot: URL? = {
        let fm = FileManager.default
        if let res = Bundle.main.resourceURL {
            let web = res.appendingPathComponent("WebAssets", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: web.path, isDirectory: &isDir), isDir.boolValue { return web }
            return res
        }
        return nil
    }()

    private func asset(_ rel: String) -> Data? {
        guard let root = LocalServer.assetsRoot else { return nil }
        let url = root.appendingPathComponent(rel)
        let std = url.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        guard std == rootPath || std.hasPrefix(rootPath + "/") else { return nil }
        return try? Data(contentsOf: url)
    }

    private func safeRelative(_ rel: String) -> Bool {
        if rel.isEmpty { return false }
        if rel.hasPrefix("/") || rel.contains("\\") || rel.contains("\0") { return false }
        if rel.contains("..") { return false }
        return true
    }

    private func mime(_ rel: String) -> String {
        let low = rel.lowercased()
        if low.hasSuffix(".html") { return "text/html; charset=utf-8" }
        if low.hasSuffix(".js") || low.hasSuffix(".mjs") { return "text/javascript; charset=utf-8" }
        if low.hasSuffix(".css") { return "text/css; charset=utf-8" }
        if low.hasSuffix(".svg") { return "image/svg+xml" }
        if low.hasSuffix(".png") { return "image/png" }
        if low.hasSuffix(".jpg") || low.hasSuffix(".jpeg") { return "image/jpeg" }
        if low.hasSuffix(".webp") { return "image/webp" }
        if low.hasSuffix(".ico") { return "image/x-icon" }
        if low.hasSuffix(".json") || low.hasSuffix(".webmanifest") { return "application/json; charset=utf-8" }
        if low.hasSuffix(".woff2") { return "font/woff2" }
        if low.hasSuffix(".woff") { return "font/woff" }
        if low.hasSuffix(".mp3") { return "audio/mpeg" }
        if low.hasSuffix(".m4a") { return "audio/mp4" }
        return "application/octet-stream"
    }

    private func readBody(_ sock: Sock, _ headers: [String: String]) -> Data {
        if let te = headers["transfer-encoding"], te.lowercased().contains("chunked") { return Data() }
        let clen = Int64((headers["content-length"] ?? "").trimmingCharacters(in: .whitespaces)) ?? 0
        if clen <= 0 { return Data() }
        if clen <= Int64(MAX_BODY) {
            return sock.readExact(Int(clen))
        }
        _ = sock.drain(min(clen, MAX_DRAIN))
        return Data()
    }

    private func isAbsoluteTarget(_ target: String) -> Bool {
        let low = target.lowercased()
        return low.hasPrefix("http://") || low.hasPrefix("https://")
    }

    private func originPath(_ target: String) -> String {
        guard let scheme = target.range(of: "://") else { return target }
        let rest = target[scheme.upperBound...]
        if let slash = rest.firstIndex(of: "/") {
            return String(rest[slash...])
        }
        return "/"
    }

    private func parseQuery(_ s: String) -> [String: String] {
        var m: [String: String] = [:]
        if s.isEmpty { return m }
        for pair in s.split(separator: "&", omittingEmptySubsequences: true) {
            let p = String(pair)
            if let eq = p.firstIndex(of: "=") {
                let k = String(p[..<eq])
                let v = String(p[p.index(after: eq)...])
                m[decode(k)] = decode(v)
            } else {
                m[decode(p)] = ""
            }
        }
        return m
    }

    private func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? s
    }

    private func decodePath(_ s: String) -> String {
        if !s.contains("%") && !s.contains("+") { return s }
        let protected = s.replacingOccurrences(of: "+", with: "%2B")
        return protected.removingPercentEncoding ?? s
    }

    private func num(_ s: String?) -> Double {
        guard let s = s else { return 0 }
        return Double(s.trimmingCharacters(in: .whitespaces)) ?? 0
    }
}

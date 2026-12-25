import Foundation

final class Resolver {
    struct Resolved {
        var url: String
        var headers: [String: String]
        var size: Int64
        var ext: String
    }

    static let shared = Resolver()

    private let lock = NSLock()
    private var cache: [String: (value: Resolved, expires: TimeInterval)] = [:]

    private static let PLAYER_URL = "https://music.youtube.com/youtubei/v1/player"
    private static let VR_UA = "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
    private static let PRODUCER_UA = "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
    private static let VISIONOS_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    private struct ClientSpec {
        let name: String
        let version: String
        let ua: String
        let osName: String
        let osVersion: String
        let deviceMake: String
        let deviceModel: String
    }

    private static let CLIENTS: [ClientSpec] = [
        ClientSpec(name: "IOS_PRODUCER", version: "0.147.945", ua: PRODUCER_UA, osName: "iPhone", osVersion: "18.3.2.22D82", deviceMake: "Apple", deviceModel: "iPhone16,2"),
        ClientSpec(name: "VISIONOS", version: "1.02", ua: VISIONOS_UA, osName: "visionOS", osVersion: "26.5.23O471", deviceMake: "Apple", deviceModel: "RealityDevice17,1"),
        ClientSpec(name: "ANDROID_VR", version: "1.62.27", ua: VR_UA, osName: "Android", osVersion: "12", deviceMake: "Oculus", deviceModel: "Quest 3"),
    ]

    func resolve(_ videoId: String) throws -> Resolved {
        if let hit = cached(videoId) { return hit }
        var last = "no client worked"
        for c in Resolver.CLIENTS {
            do {
                if let r = try Resolver.tryFast(videoId, c) {
                    store(videoId, r)
                    return r
                }
            } catch {
                last = errorText(error)
            }
        }
        throw SWError("Audio unavailable: \(last)")
    }

    func invalidate(_ videoId: String) {
        lock.lock()
        cache.removeValue(forKey: videoId)
        lock.unlock()
    }

    private func cached(_ id: String) -> Resolved? {
        lock.lock()
        defer { lock.unlock() }
        guard let e = cache[id] else { return nil }
        if Date().timeIntervalSince1970 >= e.expires {
            cache.removeValue(forKey: id)
            return nil
        }
        return e.value
    }

    private func store(_ id: String, _ r: Resolved) {
        let now = Date().timeIntervalSince1970
        var exp = now + 15 * 60
        if let range = r.url.range(of: "expire=") {
            let rest = r.url[range.upperBound...]
            var digits = ""
            for ch in rest {
                if ch.isNumber && ch.isASCII { digits.append(ch) } else { break }
            }
            if let v = Double(digits), v > 0 {
                let limit = v - 120
                if limit < exp { exp = limit }
            }
        }
        if exp <= now { return }
        lock.lock()
        if cache.count >= 32 { cache.removeAll() }
        cache[id] = (r, exp)
        lock.unlock()
    }

    private static func tryFast(_ videoId: String, _ c: ClientSpec) throws -> Resolved? {
        var client: JObj = [
            "clientName": c.name,
            "clientVersion": c.version,
            "hl": "en",
            "gl": "US",
            "userAgent": c.ua,
            "osName": c.osName,
            "osVersion": c.osVersion,
            "deviceMake": c.deviceMake,
            "deviceModel": c.deviceModel,
        ]
        if c.name == "ANDROID_VR" { client["androidSdkVersion"] = 32 }
        let body: JObj = [
            "context": ["client": client],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        let headers = [
            "Content-Type": "application/json",
            "User-Agent": c.ua,
            "Origin": "https://music.youtube.com",
            "Referer": "https://music.youtube.com/",
        ]
        let res = try Net.request("POST", PLAYER_URL, body: J.encode(body), headers: headers, readTimeout: 12, cap: 2_000_000)
        if res.status < 200 || res.status >= 300 { throw SWError("\(c.name) HTTP \(res.status)") }
        guard let root = J.decode(res.data) as? JObj else { throw SWError("\(c.name) bad response") }
        let ps = root["playabilityStatus"] as? JObj
        let status = J.s(ps?["status"])
        if status != "OK" { throw SWError("\(c.name) status \(status) \(J.s(ps?["reason"]))") }
        let st = root["streamingData"] as? JObj
        guard let formats = st?["adaptiveFormats"] as? [Any] else { throw SWError("\(c.name) no formats") }
        var bestM4a: JObj?
        var bestOther: JObj?
        for item in formats {
            guard let f = item as? JObj else { continue }
            let url = J.s(f["url"])
            if url.isEmpty || f["signatureCipher"] != nil || f["cipher"] != nil { continue }
            let mime = J.s(f["mimeType"])
            if mime.hasPrefix("audio/mp4") {
                if bestM4a == nil || J.num(f["bitrate"]) > J.num(bestM4a?["bitrate"]) { bestM4a = f }
            } else if mime.hasPrefix("audio/webm") {
                if bestOther == nil || J.num(f["bitrate"]) > J.num(bestOther?["bitrate"]) { bestOther = f }
            }
        }
        guard let chosen = bestM4a ?? bestOther else { throw SWError("\(c.name) no direct audio") }
        let url = J.s(chosen["url"])
        if url.contains("&n=") || url.contains("?n=") { throw SWError("\(c.name) throttled url") }
        let r = Resolved(
            url: url,
            headers: ["User-Agent": c.ua],
            size: Int64(J.num(chosen["contentLength"])),
            ext: bestM4a != nil ? "m4a" : "webm"
        )
        if !verify(r.url, r.headers, r.size) { throw SWError("\(c.name) stream rejected") }
        return r
    }

    static func verify(_ url: String, _ headers: [String: String], _ size: Int64) -> Bool {
        let head = rangeCode(url, headers, "bytes=0-1")
        if head != 200 && head != 206 { return false }
        if size > 2_000_000 {
            let off = size / 2
            let mid = rangeCode(url, headers, "bytes=\(off)-\(off + 1)")
            if mid != 200 && mid != 206 && mid != 416 { return false }
        }
        return true
    }

    private static func rangeCode(_ url: String, _ headers: [String: String], _ range: String) -> Int {
        if url.isEmpty { return -1 }
        var h: [String: String] = [:]
        for (k, v) in headers {
            let lk = k.lowercased()
            if lk == "range" || lk == "accept-encoding" || lk == "connection" { continue }
            h[k] = v
        }
        h["Range"] = range
        h["Accept-Encoding"] = "identity"
        guard let u = URL(string: url) else { return -1 }
        var req = URLRequest(url: u)
        req.httpMethod = "GET"
        req.timeoutInterval = 8
        for (k, v) in h { req.setValue(v, forHTTPHeaderField: k) }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        let probe = StatusProbe()
        let session = URLSession(configuration: cfg, delegate: probe, delegateQueue: nil)
        let task = session.dataTask(with: req)
        task.resume()
        _ = probe.done.wait(timeout: .now() + 9)
        session.invalidateAndCancel()
        return probe.status
    }

    private final class StatusProbe: NSObject, URLSessionDataDelegate {
        var status: Int = -1
        let done = DispatchSemaphore(value: 0)

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            status = (response as? HTTPURLResponse)?.statusCode ?? -1
            completionHandler(.cancel)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            done.signal()
        }
    }
}

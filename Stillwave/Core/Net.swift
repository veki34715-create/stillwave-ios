import Foundation

struct HTTPResponse {
    let status: Int
    let headers: [String: String]
    let data: Data

    func header(_ name: String) -> String? {
        let low = name.lowercased()
        for (k, v) in headers where k.lowercased() == low { return v }
        return nil
    }
}

enum NetError: Error, LocalizedError {
    case http(Int)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .http(let code): return "HTTP \(code)"
        case .message(let text): return text
        }
    }
}

enum Net {
    static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 Firefox/133.0"

    private static let fastKey = "stillwave.fast"
    private static let lock = NSLock()
    private static var sessions: [Int: URLSession] = [:]

    static func setFast(connect: Double, read: Double) {
        Thread.current.threadDictionary[fastKey] = [connect, read]
    }

    static func clearFast() {
        Thread.current.threadDictionary.removeObject(forKey: fastKey)
    }

    private static var fastRead: Double? {
        if let pair = Thread.current.threadDictionary[fastKey] as? [Double], pair.count > 1 { return pair[1] }
        return nil
    }

    private static func session(readTimeout: Double) -> URLSession {
        let key = Int((readTimeout * 1000).rounded())
        lock.lock()
        defer { lock.unlock() }
        if let existing = sessions[key] { return existing }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = readTimeout
        cfg.timeoutIntervalForResource = max(30, readTimeout * 4)
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 12
        cfg.urlCache = nil
        let created = URLSession(configuration: cfg)
        sessions[key] = created
        return created
    }

    static func request(_ method: String, _ urlString: String, body: Data? = nil, headers: [String: String] = [:], readTimeout: Double? = nil, cap: Int = 20 * 1024 * 1024) throws -> HTTPResponse {
        guard let url = URL(string: urlString) else { throw NetError.message("Bad URL") }
        let timeout = readTimeout ?? fastRead ?? 20
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body = body { req.httpBody = body }

        let sem = DispatchSemaphore(value: 0)
        var result: HTTPResponse?
        var failure: Error?
        let task = session(readTimeout: timeout).dataTask(with: req) { data, response, error in
            if let error = error {
                failure = error
            } else {
                let http = response as? HTTPURLResponse
                var hdrs: [String: String] = [:]
                if let raw = http?.allHeaderFields {
                    for (k, v) in raw {
                        if let key = k as? String { hdrs[key] = String(describing: v) }
                    }
                }
                result = HTTPResponse(status: http?.statusCode ?? 0, headers: hdrs, data: data ?? Data())
            }
            sem.signal()
        }
        task.resume()
        sem.wait()

        if let error = failure { throw NetError.message(error.localizedDescription) }
        guard let res = result else { throw NetError.message("No response") }
        if res.data.count > cap { throw NetError.message("Response too large") }
        return res
    }

    static func get(_ url: String, readTimeout: Double? = nil, cap: Int = 20 * 1024 * 1024, headers: [String: String] = [:]) throws -> Data {
        let res = try request("GET", url, headers: headers, readTimeout: readTimeout, cap: cap)
        if res.status >= 400 { throw NetError.http(res.status) }
        return res.data
    }

    static func getText(_ url: String, readTimeout: Double? = nil, cap: Int = 20 * 1024 * 1024, headers: [String: String] = [:]) throws -> String {
        let data = try get(url, readTimeout: readTimeout, cap: cap, headers: headers)
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func post(_ url: String, json: Any, readTimeout: Double? = nil, cap: Int = 20 * 1024 * 1024, headers: [String: String] = [:]) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: json, options: [])
        var all = headers
        if all["Content-Type"] == nil { all["Content-Type"] = "application/json" }
        let res = try request("POST", url, body: data, headers: all, readTimeout: readTimeout, cap: cap)
        if res.status >= 400 { throw NetError.http(res.status) }
        return res.data
    }
}

func errorText(_ error: Error) -> String {
    if let e = error as? LocalizedError, let d = e.errorDescription { return d }
    return (error as NSError).localizedDescription
}

func isTransient(_ error: Error) -> Bool {
    if let ne = error as? NetError {
        switch ne {
        case .http(let code): return code >= 500 || code == 429
        case .message: return true
        }
    }
    return false
}

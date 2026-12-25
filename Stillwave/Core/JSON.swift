import Foundation

typealias JObj = [String: Any]

struct SWError: Error, LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

enum J {
    static func s(_ o: Any?) -> String {
        guard let o = o else { return "" }
        if o is NSNull { return "" }
        if let str = o as? String { return str }
        if let n = o as? NSNumber { return n.stringValue }
        return "\(o)"
    }

    static func obj(_ root: Any?, _ keys: [String]) -> JObj? {
        var cur: Any? = root
        for k in keys {
            guard let d = cur as? JObj else { return nil }
            cur = d[k]
        }
        return cur as? JObj
    }

    static func arr(_ root: Any?, _ keys: [String]) -> [Any]? {
        var cur: Any? = root
        for k in keys {
            guard let d = cur as? JObj else { return nil }
            cur = d[k]
        }
        return cur as? [Any]
    }

    static func str(_ root: Any?, _ keys: [String]) -> String {
        var cur: Any? = root
        for k in keys {
            guard let d = cur as? JObj else { return "" }
            cur = d[k]
        }
        return s(cur)
    }

    static func at(_ a: [Any]?, _ i: Int) -> JObj? {
        guard let a = a, i >= 0, i < a.count else { return nil }
        return a[i] as? JObj
    }

    static func num(_ v: Any?) -> Double {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) ?? 0 }
        return 0
    }

    static func bool(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        return false
    }

    static func encode(_ value: Any) -> Data {
        if let data = try? JSONSerialization.data(withJSONObject: value, options: []) {
            return data
        }
        return Data("{}".utf8)
    }

    static func encodeString(_ value: Any) -> String {
        String(data: encode(value), encoding: .utf8) ?? "{}"
    }

    static func decode(_ data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: [])
    }

    static func decode(_ text: String) -> Any? {
        guard let data = text.data(using: .utf8) else { return nil }
        return decode(data)
    }

    static func jsonQuote(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [])) ?? Data("[\"\"]".utf8)
        let arr = String(data: data, encoding: .utf8) ?? "[\"\"]"
        if arr.count >= 2 {
            let start = arr.index(after: arr.startIndex)
            let end = arr.index(before: arr.endIndex)
            return String(arr[start..<end])
        }
        return "\"\""
    }
}

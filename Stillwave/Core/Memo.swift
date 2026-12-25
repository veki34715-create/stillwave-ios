import Foundation

final class MemoStore {
    private let lock = NSLock()
    private var items: [String: (time: Date, value: Any)] = [:]
    private var order: [String] = []
    private let cap: Int

    init(cap: Int = 256) {
        self.cap = cap
    }

    func get(_ key: String, _ ttl: TimeInterval) -> Any? {
        lock.lock()
        defer { lock.unlock() }
        guard let hit = items[key], Date().timeIntervalSince(hit.time) < ttl else { return nil }
        return hit.value
    }

    func put(_ key: String, _ value: Any) {
        lock.lock()
        defer { lock.unlock() }
        if items[key] == nil { order.append(key) }
        items[key] = (Date(), value)
        while order.count > cap {
            let old = order.removeFirst()
            items.removeValue(forKey: old)
        }
    }

    func remove(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        items.removeValue(forKey: key)
        order.removeAll { $0 == key }
    }
}

final class Flight {
    private let cond = NSCondition()
    private var done = false
    private var value: Any?
    private var error: Error?

    func finish(_ v: Any?, _ e: Error?) {
        cond.lock()
        value = v
        error = e
        done = true
        cond.broadcast()
        cond.unlock()
    }

    func await() throws -> Any {
        cond.lock()
        while !done { cond.wait() }
        let e = error
        let v = value
        cond.unlock()
        if let e = e { throw e }
        return v as Any
    }
}

final class SingleFlight {
    private let lock = NSLock()
    private var flights: [String: Flight] = [:]

    func run(_ key: String, _ fn: () throws -> Any) throws -> Any {
        var flight = Flight()
        var owner = false
        lock.lock()
        if let existing = flights[key] {
            flight = existing
        } else {
            flights[key] = flight
            owner = true
        }
        lock.unlock()
        if !owner { return try flight.await() }
        defer {
            lock.lock()
            flights.removeValue(forKey: key)
            lock.unlock()
        }
        do {
            let value = try fn()
            flight.finish(value, nil)
            return value
        } catch {
            flight.finish(nil, error)
            throw error
        }
    }
}

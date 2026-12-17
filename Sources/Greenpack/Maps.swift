/// String equality and hashing here preserve the exact UTF-8 bytes. Swift
/// String equality alone would merge canonically equivalent Unicode keys.
public enum MapKey: Hashable {
    case string(String), int(Int64), uint(UInt64)

    public static func == (lhs: MapKey, rhs: MapKey) -> Bool {
        switch (lhs, rhs) {
        case (.string(let a), .string(let b)): return a.utf8.elementsEqual(b.utf8)
        case (.int(let a), .int(let b)): return a == b
        case (.uint(let a), .uint(let b)): return a == b
        default: return false
        }
    }

    public func hash(into h: inout Hasher) {
        switch self {
        case .string(let s):
            h.combine(0)
            for c in s.utf8 { h.combine(c) }
        case .int(let v): h.combine(1); h.combine(v)
        case .uint(let v): h.combine(2); h.combine(v)
        }
    }

    func before(_ other: MapKey) -> Bool {
        switch (self, other) {
        case (.string(let a), .string(let b)): return a.utf8.lexicographicallyPrecedes(b.utf8)
        case (.int(let a), .int(let b)): return a < b
        case (.uint(let a), .uint(let b)): return a < b
        case (.int(let a), .uint(let b)): return a < b
        case (.uint(let a), .int(let b)): return a < b
        default: return false
        }
    }
}

enum KeyType: Equatable {
    case string, int(Int), uint(Int)
    init(_ name: Substring) {
        if name == "string" { self = .string }
        else if name == "byte" { self = .uint(8) }
        else if name.hasPrefix("int") { self = .int(Int(name.dropFirst(3)) ?? 64) }
        else { self = .uint(Int(name.dropFirst(4)) ?? 64) }
    }
    var cost: Int {
        switch self {
        case .string: return 16
        case .int(let bits), .uint(let bits): return bits / 8
        }
    }
}

func signedWidth(_ v: Int64) -> Int {
    switch v {
    case -32...127: return 0
    case -128 ... -33: return 1
    case -32768...32767: return 2
    case -2147483648...2147483647: return 4
    default: return 8
    }
}

extension Writer {
    mutating func mapKey(_ t: KeyType, _ key: MapKey) throws {
        switch (t, key) {
        case (.string, .string(let s)) where s.utf8.count <= UInt32.max: string(s)
        case (.uint(let bits), .uint(let n)) where n >> bits == 0:
            let w = uintWidth(n)
            bytes.append(w == 0 ? UInt8(n) : UInt8(204 + w.trailingZeroBitCount))
            be(n, w)
        case (.int(let bits), .int(let n)) where (n << (64-bits)) >> (64-bits) == n:
            let w = signedWidth(n)
            bytes.append(w == 0 ? UInt8(truncatingIfNeeded: n) : UInt8(208 + w.trailingZeroBitCount))
            be(UInt64(bitPattern: n), w)
        default: throw Failure("Type", bytes.count)
        }
    }
}

extension Reader {
    func readMapKey(_ type: KeyType) throws -> MapKey {
        let at = pos, lead = try peek()
        if lead == 192 {
            if strict { throw Failure("Nil", at) }
            pos += 1
            switch type {
            case .string: return .string("")
            case .int: return .int(0)
            case .uint: return .uint(0)
            }
        }
        switch type {
        case .string:
            let n = try count(.str)
            pos += n
            let raw = b[(pos-n)..<pos]
            let text = String(decoding: raw, as: UTF8.self)
            guard text.utf8.elementsEqual(raw) else { throw Failure("Utf8", at) }
            return .string(text)
        case .uint(let bits): return .uint(try uint(bits))
        case .int(let bits):
            pos += 1
            if lead < 128 || lead >= 224 { return .int(Int64(Int8(bitPattern: b[at]))) }
            guard (208...211).contains(lead) else { throw Failure("Type", at) }
            let width = 1 << (lead - 208), shift = 64 - 8 * width
            let n = (Int64(bitPattern: try be(width, at)) << shift) >> shift
            try canonical(signedWidth(n) == width, at)
            guard (n << (64-bits)) >> (64-bits) == n else { throw Failure("Overflow", at) }
            return .int(n)
        }
    }

    func map(_ keyType: KeyType, _ elem: FieldType, _ depth: Int) throws -> Value {
        guard depth < (strict ? 64 : 512) else { throw Failure("Depth", pos) }
        let at = pos, count = try self.count(.map)
        let charge = 16 + keyType.cost + codec.cost(elem)
        guard count <= budget / charge else { throw Failure("TooLarge", at) }
        budget -= count * charge
        var result = [MapKey: Value]()
        var prev: MapKey?
        for _ in 0..<count {
            let start = pos, key = try readMapKey(keyType)
            if strict, let p = prev, !p.before(key) { throw Failure("NonCanonical", start) }
            if badString != nil && result[key] != nil { mayOverwrite = true }
            result[key] = try read(elem, nil, depth + 1)
            prev = key
        }
        return .map(result)
    }

    func skipMap(_ depth: Int, _ ordinary: Bool) throws {
        let start = pos, n = try count(.map)
        var previous: MapKey?
        var family: KeyType?
        for i in 0..<n {
            let at = pos, lead = try peek()
            let type: KeyType
            if Header.str.matches(lead) {
                if let f = family, f != .string { throw Failure("Type", at) }
                if i > 0 && family == nil { throw Failure("Type", at) }
                family = .string
                type = .string
            } else {
                if family == .string { throw Failure("Type", at) }
                if lead >= 224 || (208...211).contains(lead) {
                    if family == .uint(64) { throw Failure("Type", at) }
                    family = .int(64)
                } else if (204...207).contains(lead) {
                    if family == .int(64) { throw Failure("Type", at) }
                    family = .uint(64)
                }
                type = family ?? .uint(64)
            }
            let key = try readMapKey(type)
            if i == 0 && !ordinary, case .string(let text) = key,
               (try? zid(b[(pos-text.utf8.count)..<pos], at)) != nil {
                pos = start
                _ = try record(nil, [:], depth)
                return
            }
            if let p = previous, !p.before(key) { throw Failure("NonCanonical", at) }
            previous = key
            try skipStrict(depth + 1)
        }
    }
}

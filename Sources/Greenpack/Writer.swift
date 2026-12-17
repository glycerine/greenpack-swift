struct Header {
    let base, max, b8, b16: Int
    static let map = Header(base: 128, max: 15, b8: -1, b16: 222)
    static let array = Header(base: 144, max: 15, b8: -1, b16: 220)
    static let str = Header(base: 160, max: 31, b8: 217, b16: 218)
    static let bin = Header(base: 0, max: -1, b8: 196, b16: 197)

    func fixed(_ lead: Int) -> Bool { lead >= base && lead <= base + max }
    func matches(_ lead: Int) -> Bool {
        fixed(lead) || lead == b8 || lead == b16 || lead == b16 + 1
    }
    func width(_ n: Int) -> Int {
        if n <= max { return 0 }
        if b8 >= 0 && n <= 255 { return 1 }
        return n <= 65535 ? 2 : 4
    }
}

func uintWidth(_ n: UInt64) -> Int {
    switch n {
    case 0...127: return 0
    case 128...255: return 1
    case 256...65535: return 2
    case 65536...4294967295: return 4
    default: return 8
    }
}

struct Writer {
    var bytes = [UInt8]()
    var strict = false

    mutating func be(_ n: UInt64, _ width: Int) {
        for i in (0..<width).reversed() {
            bytes.append(UInt8(truncatingIfNeeded: n >> (8 * i)))
        }
    }

    mutating func header(_ h: Header, _ n: Int) {
        let width = h.width(n)
        let lead = width == 0 ? h.base + n : width == 1 ? h.b8 : width == 2 ? h.b16 : h.b16 + 1
        bytes.append(UInt8(lead))
        be(UInt64(n), width)
    }

    mutating func string(_ s: String) {
        header(.str, s.utf8.count)
        bytes.append(contentsOf: s.utf8)
    }

    // Validate even omitted fields so an incorrect zero cannot disappear silently.
    func present(_ type: FieldType, _ value: Value) throws -> Bool {
        switch (type, value) {
        case (.fixed(let n), .bytes(let b)) where n == b.count: break
        case (.uint(let bits), .uint(let n)) where n >> bits == 0: break
        case (.time, .time(_, let nanos)) where nanos < 1000000000: break
        case (.map, .map), (.array, .array), (.dur, .duration), (.str, .string),
             (.bin, .bytes), (.record, .record), (.bool, .bool): break
        default: throw Failure("Type", bytes.count)
        }
        return !value.empty
    }

    mutating func write(_ codec: Greenpack, _ t: FieldType, _ v: Value) throws {
        switch (t, v) {
        case (.record(let name), .record(let obj)):
            guard let schema = codec.schemas[name] else { throw Failure("Schema", bytes.count) }
            var fields = [(Field, Value)]()
            for f in schema.fields where f.type != .skip {
                guard let item = obj[f.name] else { throw Failure("Missing", bytes.count) }
                if try present(f.type, item) { fields.append((f, item)) }
            }
            header(.map, fields.count)
            for (f, item) in fields {
                bytes.append(contentsOf: f.encoded)
                try write(codec, f.type, item)
            }
        case (.map(let type, let elem), .map(let m)):
            guard m.count <= UInt32.max else { throw Failure("TooLarge", bytes.count) }
            header(.map, m.count)
            if strict {
                for (key, value) in m.sorted(by: { $0.key.before($1.key) }) {
                    try mapKey(type, key)
                    try write(codec, elem, value)
                }
            } else {
                for (key, value) in m {
                    try mapKey(type, key)
                    try write(codec, elem, value)
                }
            }
        case (.array(let elem), .array(let a)):
            guard a.count <= UInt32.max else { throw Failure("TooLarge", bytes.count) }
            header(.array, a.count)
            for e in a { try write(codec, elem, e) }
        case (.uint(let bits), .uint(let n)) where n >> bits == 0:
            let width = uintWidth(n)
            bytes.append(width == 0 ? UInt8(n) : UInt8(204 + width.trailingZeroBitCount))
            be(n, width)
        case (.str, .string(let s)):
            guard s.utf8.count <= UInt32.max else { throw Failure("TooLarge", bytes.count) }
            string(s)
        case (.bool, .bool(let b)): bytes.append(b ? 195 : 194)
        case (.bin, .bytes(let b)), (.fixed, .bytes(let b)):
            _ = try present(t, v)
            guard b.count <= UInt32.max else { throw Failure("TooLarge", bytes.count) }
            header(.bin, b.count)
            bytes.append(contentsOf: b)
        case (.time, .time(let sec, let ns)) where ns < 1000000000:
            bytes += [199, 12, 5]
            be(UInt64(bitPattern: sec), 8)
            be(UInt64(ns), 4)
        case (.dur, .duration(let ns)):
            bytes += [199, 9, 7, 211]
            be(UInt64(bitPattern: ns), 8)
        default: throw Failure("Type", bytes.count)
        }
    }
}

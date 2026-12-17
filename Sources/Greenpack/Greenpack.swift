public typealias Record = [String: Value]

public enum Value: Equatable {
    case uint(UInt64), bool(Bool), string(String), bytes([UInt8])
    case time(seconds: Int64, nanos: UInt32), duration(Int64)
    case array([Value]), record(Record), map([MapKey: Value])

    public static let zeroTime = Value.time(seconds: -62135596800, nanos: 0)

    var empty: Bool {
        switch self {
        case .uint(0), .bool(false): return true
        case .string(let s): return s.isEmpty
        case .bytes(let b): return b.isEmpty
        case .array(let a): return a.isEmpty
        case .map(let m): return m.isEmpty
        case .time: return self == .zeroTime
        default: return false
        }
    }
}

public struct Failure: Error {
    public let kind: String
    public let offset: Int
    init(_ kind: String, _ offset: Int) {
        self.kind = kind
        self.offset = offset
    }
}

indirect enum FieldType: Equatable {
    case uint(Int), bool, str, bin, fixed(Int), time, dur, skip
    case array(FieldType), record(String), map(KeyType, FieldType)

    init(_ text: Substring) {
        switch text {
        case "bool": self = .bool
        case "str": self = .str
        case "bin": self = .bin
        case "time": self = .time
        case "dur": self = .dur
        case "skip": self = .skip
        default:
            switch text.first {
            case "m":
                let parts = text.dropFirst().split(separator: ";", maxSplits: 1)
                self = .map(KeyType(parts[0]), FieldType(parts[1]))
            case "@": self = .record(String(text.dropFirst()))
            case "#": self = .fixed(Int(text.dropFirst())!)
            case "[": self = .array(FieldType(text.dropFirst(2)))
            case "u": self = .uint(Int(text.dropFirst())!)
            default: preconditionFailure("Bad schema type")
            }
        }
    }
}

struct Field {
    let name: String
    let key: String
    let type: FieldType
    let encoded: [UInt8]
    init(_ text: Substring) {
        let p = text.split(separator: ":", omittingEmptySubsequences: false)
        name = String(p[0])
        key = String(p[1])
        type = FieldType(p[2])
        var w = Writer()
        w.string(key)
        encoded = w.bytes
    }
}

struct Schema {
    let count: Int
    let fields: [Field]
    let index: [String: Int]
    let critical: Bool

    init(_ row: [Substring]) {
        count = Int(row[1])!
        fields = row.dropFirst(2).map(Field.init)
        var keys = [String: Int]()
        for (i, f) in fields.enumerated() where f.type != .skip { keys[f.key] = i }
        index = keys
        let first = fields.first
        critical = count > 0 && first?.name == "Critical" && first?.type == .array(.uint(16))
    }
}

public final class Greenpack {
    let schemas: [String: Schema]

    /// For use by generated schema declarations.
    public init(_ rows: [String]) {
        var table = [String: Schema]()
        for line in rows {
            let parts = line.split(separator: " ")
            table[String(parts[0])] = Schema(parts)
        }
        schemas = table
    }

    public func zero(_ name: String) throws -> Record {
        guard let schema = schemas[name] else { throw Failure("Schema", 0) }
        var value = Record()
        for f in schema.fields where f.type != .skip { value[f.name] = try initial(f.type) }
        return value
    }

    func initial(_ t: FieldType) throws -> Value {
        switch t {
        case .uint: return .uint(0)
        case .bool: return .bool(false)
        case .str: return .string("")
        case .bin: return .bytes([])
        case .fixed(let n): return .bytes(Array(repeating: 0, count: n))
        case .time: return .zeroTime
        case .dur: return .duration(0)
        case .array: return .array([])
        case .map: return .map([:])
        case .record(let name): return .record(try zero(name))
        case .skip: throw Failure("Schema", 0)
        }
    }

    func cost(_ t: FieldType) -> Int {
        switch t {
        case .uint(let bits): return bits / 8
        case .bool: return 1
        case .time: return 16
        case .dur, .map: return 8
        case .fixed(let n): return n
        case .record(let name):
            let n = schemas[name]!.fields.reduce(0) { $0 + cost($1.type) }
            return max(8, (n + 7) & ~7)
        case .skip: return 0
        default: return 24
        }
    }

    public func encode(_ name: String, _ value: Record) throws -> [UInt8] {
        var w = Writer()
        try w.write(self, .record(name), .record(value))
        return w.bytes
    }

    public func encodeStrict(_ name: String, _ value: Record) throws -> [UInt8] {
        var w = Writer()
        w.strict = true
        try w.write(self, .record(name), .record(value))
        return w.bytes
    }

    public func decodeStrict(_ name: String, _ bytes: [UInt8]) throws -> Record {
        let r = Reader(self, bytes, true)
        let v = try r.record(name, [:], 0)
        guard r.pos == bytes.count else { throw Failure("Trailing", r.pos) }
        return v
    }

    public func decodeLenient(_ name: String, _ bytes: [UInt8]) throws -> (value: Record, consumed: Int) {
        let r = Reader(self, bytes, false)
        let v = try r.record(name, [:], 0)
        if let p = r.badString {
            guard r.mayOverwrite else { throw Failure("Utf8", p) }
            // A later key can overwrite bad text. Only on malformed input,
            // replay with a distinct replacement to see if any survived.
            let probe = Reader(self, bytes, false)
            probe.replacement = "x"
            if try probe.record(name, [:], 0) != v { throw Failure("Utf8", p) }
        }
        return (v, r.pos)
    }
}

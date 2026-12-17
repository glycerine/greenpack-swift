
final class Reader {
    let codec: Greenpack
    let b: [UInt8]
    let strict: Bool
    var pos = 0
    var badString: Int?
    var mayOverwrite = false
    var replacement = ""
    var budget: Int

    init(_ codec: Greenpack, _ bytes: [UInt8], _ strict: Bool) {
        self.codec = codec
        b = bytes
        self.strict = strict
        budget = bytes.count * 64 + (1 << 20)
    }

    func require(_ n: Int, _ at: Int) throws {
        if n > b.count - pos { throw Failure("Short", at) }
    }

    func peek() throws -> Int {
        try require(1, pos)
        return Int(b[pos])
    }

    func be(_ width: Int, _ at: Int) throws -> UInt64 {
        try require(width, at)
        var v: UInt64 = 0
        for _ in 0..<width {
            v = v << 8 | UInt64(b[pos])
            pos += 1
        }
        return v
    }

    func canonical(_ ok: Bool, _ at: Int) throws {
        if strict && !ok { throw Failure("NonCanonical", at) }
    }

    func length(_ h: Header) throws -> Int {
        let at = pos, lead = try peek()
        pos += 1
        if h.fixed(lead) { return lead - h.base }
        guard h.matches(lead) else { throw Failure("Type", at) }
        let width = lead == h.b8 ? 1 : lead == h.b16 ? 2 : 4
        let n = Int(try be(width, at))
        try canonical(h.width(n) == width, at)
        return n
    }

    func count(_ h: Header) throws -> Int {
        let at = pos, n = try length(h)
        try require(h.base == Header.map.base ? 2 * n : n, at)
        return n
    }

    func uint(_ bits: Int) throws -> UInt64 {
        let at = pos, lead = try peek()
        pos += 1
        if lead < 128 { return UInt64(lead) }
        guard (204...207).contains(lead) else { throw Failure("Type", at) }
        let width = 1 << (lead - 204)
        let n = try be(width, at)
        try canonical(uintWidth(n) == width, at)
        guard n >> bits == 0 else { throw Failure("Overflow", at) }
        return n
    }

    func string() throws -> String {
        let at = pos, n = try count(.str)
        pos += n
        let source = b[(pos-n)..<pos]
        let s = String(decoding: source, as: UTF8.self)
        if s.utf8.elementsEqual(source) { return s }
        if strict { throw Failure("Utf8", at) }
        if badString == nil { badString = at }
        return replacement
    }

    func time() throws -> Value {
        let at = pos
        try require(15, at)
        guard b[pos] == 199, b[pos+1] == 12 else { throw Failure("Type", at) }
        guard b[pos+2] == 5 else { throw Failure("Ext", at) }
        pos += 3
        let sec = Int64(bitPattern: try be(8, at))
        let ns = Int64(Int32(truncatingIfNeeded: try be(4, at)))
        try canonical(ns >= 0 && ns < 1000000000, at)
        let carry = ns / 1000000000 - (ns % 1000000000 < 0 ? 1 : 0)
        return .time(seconds: sec &+ carry, nanos: UInt32(ns - carry * 1000000000))
    }

    func duration() throws -> Value {
        let at = pos
        try require(4, at)
        let n = Int(b[pos+1])
        guard b[pos] == 199, n <= 9 else { throw Failure("Type", at) }
        try require(3 + n, at)
        guard b[pos+2] == 7 else { throw Failure("Ext", at) }
        pos += 3
        let lead = try peek()
        try canonical(n == 9 && lead == 211, at)
        guard n > 0 else { throw Failure("Short", pos) }
        let value: Int64
        switch lead {
        case 192: value = 0
        case 0...127, 224...255: value = Int64(Int8(bitPattern: b[pos]))
        case 208...211:
            let width = 1 << (lead - 208), shift = 64 - width * 8
            guard width < n else { throw Failure("Short", pos) }
            pos += 1
            value = (Int64(bitPattern: try be(width, at)) << shift) >> shift
        default: throw Failure("Type", pos)
        }
        pos = at + 3 + n
        return .duration(value)
    }

    func read(_ t: FieldType, _ old: Value?, _ depth: Int) throws -> Value {
        let at = pos
        if try peek() == 192 {
            if strict { throw Failure("Nil", at) }
            pos += 1
            return try codec.initial(t)
        }
        switch t {
        case .uint(let bits): return .uint(try uint(bits))
        case .bool:
            guard b[pos] == 194 || b[pos] == 195 else { throw Failure("Type", at) }
            pos += 1
            return .bool(b[at] == 195)
        case .str: return .string(try string())
        case .bin, .fixed:
            let n = try length(.bin)
            if case .fixed(let size) = t, size != n { throw Failure("ArrayLength", at) }
            try require(n, at)
            pos += n
            return .bytes(Array(b[(pos-n)..<pos]))
        case .time: return try time()
        case .dur: return try duration()
        case .record(let name):
            var previous = Record()
            if case .record(let obj)? = old { previous = obj }
            return .record(try record(name, previous, depth))
        case .map(let key, let elem): return try map(key, elem, depth)
        case .array(let elem):
            let n = try count(.array)
            var previous = [Value]()
            if case .array(let a)? = old, a.count >= n { previous = a }
            if previous.count < n {
                let cost = max(1, codec.cost(elem))
                guard n <= budget / cost else { throw Failure("TooLarge", at) }
                budget -= n * cost
            }
            var values = [Value]()
            values.reserveCapacity(n)
            for i in 0..<n {
                values.append(try read(elem, previous.isEmpty ? nil : previous[i], depth))
            }
            return .array(values)
        case .skip: throw Failure("Schema", at)
        }
    }
}

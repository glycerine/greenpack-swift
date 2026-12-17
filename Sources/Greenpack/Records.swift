extension Reader {
    // Parse from the right. An underscore inside a field name is ordinary data.
    func zid(_ key: ArraySlice<UInt8>, _ at: Int) throws -> UInt64? {
        let invalid = Failure("BadKey", at)
        guard key.count >= 6, key[key.endIndex-4] == 95,
              key.suffix(3).allSatisfy({ (97...122).contains($0) || (48...57).contains($0) })
        else { throw invalid }
        let head = key.dropLast(4)
        guard let split = head.lastIndex(of: 95), split > key.startIndex else { throw invalid }
        for ch in head[..<split] {
            switch ch {
            case 48...57, 65...90, 97...122, 95: break
            default: throw invalid
            }
        }
        let suffix = head[(split+1)...]
        if suffix.isEmpty { return nil }
        guard suffix.starts(with: [122, 105, 100]) else { throw invalid }
        let digits = suffix.dropFirst(3)
        guard (2...20).contains(digits.count), digits.count == 2 || digits.first != 48,
              digits.allSatisfy({ (48...57).contains($0) }),
              let id = UInt64(String(decoding: digits, as: UTF8.self)) else { throw invalid }
        return id
    }

    func keyIndex(_ s: Schema?, _ last: inout UInt64?, _ at: Int) throws -> Int? {
        let lead = try peek()
        if !strict && lead == 192 { pos += 1; return nil }
        if strict && !Header.str.matches(lead) { throw Failure("BadKey", at) }
        let n = try count(.str)
        pos += n
        let key = b[(pos-n)..<pos]
        if !strict {
            guard key.allSatisfy({ $0 < 128 }) else { return nil }
            return s?.index[String(decoding: key, as: UTF8.self)]
        }
        let parsed = try zid(key, at)
        let id: UInt64
        let known: Int
        if let schema = s, schema.count < 0 {
            guard let i = schema.index[String(decoding: key, as: UTF8.self)] else {
                throw Failure("BadKey", at)
            }
            id = UInt64(i)
            known = schema.fields.count
        } else {
            guard let z = parsed else { throw Failure("BadKey", at) }
            id = z
            known = s?.count ?? 0
        }
        if let prev = last, id <= prev { throw Failure("NonCanonical", at) }
        last = id
        guard let schema = s, id < UInt64(known) else { return nil }
        let f = schema.fields[Int(id)]
        if f.type == .skip { return nil }
        if !key.elementsEqual(f.key.utf8) { throw Failure("KeyMismatch", at) }
        return Int(id)
    }

    // A missing schema means we are checking a future struct in strict mode.
    func record(_ name: String?, _ old: Record, _ depth: Int) throws -> Record {
        guard depth < (strict ? 64 : 512) else { throw Failure("Depth", pos) }
        let schema = name.flatMap { codec.schemas[$0] }
        if name != nil && schema == nil { throw Failure("Schema", pos) }
        let total: Int
        if try peek() == 192 {
            if strict { throw Failure("Nil", pos) }
            pos += 1
            total = 0
        } else { total = try count(.map) }
        let fields = schema?.fields ?? []
        var result = old
        var seen = Array(repeating: false, count: fields.count)
        var last: UInt64?
        for _ in 0..<total {
            let at = pos
            guard let index = try keyIndex(schema, &last, at) else {
                if strict { try skipStrict(depth + 1, b[at..<pos].suffix(4).elementsEqual("_map".utf8)) }
                else { try skipLenient() }
                continue
            }
            if badString != nil && seen[index] { mayOverwrite = true }
            let f = fields[index]
            let value = try read(f.type, result[f.name], depth + 1)
            try canonical(!value.empty, at)
            result[f.name] = value
            seen[index] = true
        }
        // When reusing a value, Go counts even unknown and repeated keys.
        var missing = old.isEmpty ? fields.count : fields.count - total
        for (i, f) in fields.enumerated() where missing != 0 && !seen[i] && f.type != .skip {
            result[f.name] = try codec.initial(f.type)
            missing -= 1
        }
        if strict, let s = schema, s.critical, case .array(let ids)? = result["Critical"] {
            for case .uint(let id) in ids where id >= UInt64(s.count) { throw Failure("Version", pos) }
        }
        return result
    }

    func skipStrict(_ depth: Int, _ ordinary: Bool = false) throws {
        guard depth < 64 else { throw Failure("Depth", pos) }
        switch try peek() {
        case 0...127, 204...207: _ = try uint(64)
        case 128...143, 222, 223: try skipMap(depth, ordinary)
        case 144...159, 220, 221:
            let n = try count(.array)
            for _ in 0..<n { try skipStrict(depth + 1) }
        case 160...191, 217...219: _ = try string()
        case 192: throw Failure("Nil", pos)
        case 193: throw Failure("InvalidPrefix", pos)
        case 194, 195: pos += 1
        case 196...198:
            let n = try count(.bin)
            pos += n
        case 199:
            guard b.count - pos >= 3 else { throw Failure("Ext", pos) }
            switch (b[pos+1], b[pos+2]) {
            case (12, 5): _ = try time()
            case (9, 7): _ = try duration()
            default: throw Failure("Ext", pos)
            }
        case 200, 201, 212...216: throw Failure("Ext", pos)
        default: throw Failure("Type", pos)
        }
    }

    func skipLenient() throws {
        var pending = 1
        while pending > 0 {
            pending -= 1
            let at = pos, lead = try peek()
            var n = 0
            switch lead {
            case 128...143, 222, 223: pending += 2 * (try length(.map))
            case 144...159, 220, 221: pending += try length(.array)
            case 160...191, 217...219: n = try length(.str)
            case 196...198: n = try length(.bin)
            case 193: throw Failure("InvalidPrefix", at)
            default:
                pos += 1
                switch lead {
                case 199...201: n = 1 + Int(try be(1 << (lead - 199), at))
                case 202, 203: n = 4 << (lead - 202)
                case 204...211: n = 1 << (lead & 3)
                case 212...216: n = 1 + (1 << (lead - 212))
                default: break
                }
            }
            try require(n, at)
            pos += n
        }
    }
}

import Foundation

struct Diagnostic: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

func exported(_ s: String) -> Bool {
    guard let first = s.utf8.first, (65...90).contains(first) else { return false }
    return identifier(s)
}

func identifier(_ s: String) -> Bool {
    !s.isEmpty && s.utf8.allSatisfy {
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
    }
}

// Retain statement boundaries, including the implicit semicolons after Go
// identifiers and closing delimiters. Newlines inside raw tags are data.
func tokens(_ text: String) throws -> [String] {
    let bytes = Array(text.utf8)
    var result = [String]()
    var i = 0, canEnd = false
    func word(_ b: UInt8) -> Bool {
        (65...90).contains(b) || (97...122).contains(b) || (48...57).contains(b) || b == 95
    }
    func newline() {
        if canEnd { result.append(";"); canEnd = false }
    }
    while i < bytes.count {
        let start = i, ch = bytes[i]
        i += 1
        if ch <= 32 {
            if ch == 10 { newline() }
            continue
        }
        if ch == 47 && i < bytes.count {
            if bytes[i] == 47 {
                while i < bytes.count && bytes[i] != 10 { i += 1 }
                continue
            }
            if bytes[i] == 42 {
                i += 1
                while i + 1 < bytes.count && !(bytes[i] == 42 && bytes[i+1] == 47) {
                    if bytes[i] == 10 { newline() }
                    i += 1
                }
                guard i + 1 < bytes.count else { throw Diagnostic("unterminated comment") }
                i += 2
                continue
            }
        }
        if word(ch) {
            while i < bytes.count && word(bytes[i]) { i += 1 }
            canEnd = true
        } else if [34, 39, 96].contains(ch) {
            while i < bytes.count && bytes[i] != ch {
                if ch != 96 && bytes[i] == 92 { i += 1 }
                i += 1
            }
            guard i < bytes.count else { throw Diagnostic("unterminated string") }
            i += 1
            canEnd = true
        } else {
            if i < bytes.count && ((ch == 60 || ch == 62) && bytes[i] == ch || ch == 38 && bytes[i] == 94) {
                i += 1
            }
            canEnd = [41, 93, 125].contains(ch)
        }
        result.append(String(decoding: bytes[start..<i], as: UTF8.self))
    }
    return result
}

func statements(_ ts: [String]) throws -> [[String]] {
    var rows = [[String]](), row = [String](), stack = [String]()
    let pairs = ["(": ")", "{": "}", "[": "]"]
    for t in ts {
        if let close = pairs[t] { stack.append(close) }
        if pairs.values.contains(t) && stack.popLast() != t { throw Diagnostic("unbalanced " + t) }
        if t == ";" && stack.isEmpty {
            if !row.isEmpty { rows.append(row); row = [] }
        } else { row.append(t) }
    }
    if let close = stack.last { throw Diagnostic("expected " + close) }
    if !row.isEmpty { rows.append(row) }
    return rows
}

func unquote(_ text: String) -> String {
    let body = String(text.dropFirst().dropLast())
    if text.first == "`" { return body }
    return body.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
}

struct Constant {
    let type: String
    let expression: [String]
    let iota: UInt64
}

struct Field {
    let name, key, type: String
    let zid: Int
}

struct Wire {
    let type, clue: String
    init(_ type: String, _ clue: String) { self.type = type; self.clue = clue }
}

let primitives = [
    "uint8": Wire("u8", "u08"), "uint16": Wire("u16", "u16"),
    "uint32": Wire("u32", "u32"), "uint64": Wire("u64", "u64"),
    "bool": Wire("bool", "boo"), "byte": Wire("u8", "byt"),
    "string": Wire("str", "str"), "[]byte": Wire("bin", "bin"),
    "struct{}": Wire("skip", "rct")
]

final class Compiler {
    var pkg: String?
    var types = [String: [String]]()
    var typeNames = [String]()
    var constants = [String: Constant]()
    var constantNames = [String]()
    var values = [String: Integer]()
    var time = Set<String>()
    var records = [String: [Field]]()

    func parse(_ text: String) throws {
        let top = try statements(tokens(text))
        guard let first = top.first, first.count == 2, first[0] == "package", identifier(first[1])
        else { throw Diagnostic("expected package declaration") }
        if let p = pkg, p != first[1] { throw Diagnostic("mixed Go packages") }
        pkg = first[1]
        for d in top where ["import", "const", "type"].contains(d[0]) {
            guard d.count > 1 else { throw Diagnostic("incomplete " + d[0]) }
            let group = d[1] == "(" ? try statements(Array(d.dropFirst(2).dropLast())) : [Array(d.dropFirst())]
            var previous: Constant?
            for (i, row) in group.enumerated() {
                let name = row[0]
                switch d[0] {
                case "import":
                    if unquote(row.last!) == "time" { time.insert(row.count == 1 ? "time" : name) }
                case "type":
                    guard row.count > 1, types[name] == nil else { throw Diagnostic("missing or duplicate type " + name) }
                    types[name] = Array(row.dropFirst())
                    typeNames.append(name)
                default:
                    let c: Constant
                    if let eq = row.firstIndex(of: "="), eq > 0 {
                        c = Constant(type: eq == 2 ? row[1] : "", expression: Array(row.dropFirst(eq+1)), iota: UInt64(i))
                    } else if let prev = previous, row.count == 1 {
                        c = Constant(type: prev.type, expression: prev.expression, iota: UInt64(i))
                    } else { throw Diagnostic("invalid const " + name) }
                    previous = c
                    if name != "_" {
                        constants[name] = c
                        constantNames.append(name)
                    }
                }
            }
        }
    }

    func constant(_ name: String, _ depth: Int) throws -> Integer {
        if let n = values[name] { return n }
        guard depth < 64, let c = constants[name] else { throw Diagnostic("unresolved constant " + name) }
        let result = try evaluate(c.expression, c.iota, depth+1)
        values[name] = result
        return result
    }

    // Go integer operators have two precedence levels above comparisons.
    func evaluate(_ ts: [String], _ iota: UInt64, _ depth: Int) throws -> Integer {
        var pos = 0
        let invalid = Diagnostic("invalid integer expression " + ts.joined())
        func eat(_ t: String) -> Bool {
            if pos == ts.count || ts[pos] != t { return false }
            pos += 1
            return true
        }
        func atom() throws -> Integer {
            if eat("+") { return try atom() }
            if eat("-") { return try Integer(0).apply("-", atom()) }
            if eat("^") { return try atom().inverted }
            guard pos < ts.count else { throw invalid }
            let s = ts[pos]
            pos += 1
            if s == "(" || eat("(") {
                let n = try expr(0)
                guard eat(")") else { throw invalid }
                return n
            }
            if s == "iota" { return Integer(iota) }
            if s.first?.isNumber != true { return try constant(s, depth) }
            let digits = s.lowercased().filter { $0 != "_" }
            let base = ["0x": 16, "0b": 2, "0o": 8][String(digits.prefix(2))]
            let radix = base ?? (digits.first == "0" ? 8 : 10)
            let literal = digits.dropFirst(base == nil ? 0 : 2)
            guard !literal.isEmpty else { throw invalid }
            var n = Integer(0)
            for digit in literal {
                guard let value = UInt64(String(digit), radix: radix) else { throw invalid }
                n = try n.apply("*", Integer(UInt64(radix))).apply("+", Integer(value))
            }
            return n
        }
        func expr(_ min: Int) throws -> Integer {
            var a = try atom()
            while pos < ts.count {
                let op = ts[pos]
                let prec: Int
                switch op {
                case "+", "-", "|", "^": prec = 1
                case "*", "/", "%", "<<", ">>", "&", "&^": prec = 2
                default: prec = 0
                }
                if prec <= min { break }
                pos += 1
                let b = try expr(prec)
                a = try a.apply(op, b)
            }
            return a
        }
        let n = try expr(0)
        guard pos == ts.count else { throw invalid }
        return n
    }

    func resolve(_ ts: [String], _ depth: Int = 0) throws -> Wire {
        guard depth <= 32, let first = ts.first else { throw Diagnostic("invalid or recursive type") }
        let text = ts.joined()
        if first == "map" && ts.count >= 5 && ts[1] == "[" && ts[3] == "]" {
            let key = ts[2]
            guard ["string","byte","int","int8","int16","int32","int64","uint","uint8","uint16","uint32","uint64"].contains(key)
            else { throw Diagnostic("unsupported map key " + key) }
            let value = try resolve(Array(ts.dropFirst(4)), depth+1)
            guard value.type != "skip" else { throw Diagnostic("unsupported map value") }
            return Wire("m" + key + ";" + value.type, "map")
        }
        if let w = primitives[text] { return w }
        if ts.count == 3 && time.contains(first) && ts[1] == "." {
            if ts[2] == "Time" { return Wire("time", "tim") }
            if ts[2] == "Duration" { return Wire("dur", "dur") }
        }
        if first == "[" && ts.count >= 3 {
            if ts[1] == "]" {
                let elem = try resolve(Array(ts.dropFirst(2)), depth+1)
                guard text != "[]uint8", elem.type != "skip" else { throw Diagnostic("unsupported " + text) }
                return Wire("[]" + elem.type, "slc")
            }
            if text.hasSuffix("]byte") {
                let size = try evaluate(Array(ts.dropFirst().dropLast(2)), 0, 0)
                guard let n = size.unsigned, n <= Int32.max else { throw Diagnostic("invalid array length") }
                return Wire("#" + String(n), "ary")
            }
        }
        guard let decl = types[text], decl.first != "=" else { throw Diagnostic("unsupported type " + text) }
        if decl.first == "struct" {
            guard exported(text) else { throw Diagnostic("private struct " + text) }
            return Wire(decl.count == 3 ? "skip" : "@" + text, "rct")
        }
        return Wire(try resolve(decl, depth+1).type, "rct")
    }

    func fields(_ name: String, _ body: [String]) throws -> [Field] {
        var result = [Field]()
        var seen = Set<String>()
        for var row in try statements(body) {
            var tags = [String: String]()
            if let last = row.last, last.first == "`" || last.first == "\"" {
                let text = unquote(row.removeLast())
                var rest = text[...]
                while let colon = rest.firstIndex(of: ":") {
                    let key = rest[..<colon].trimmingCharacters(in: .whitespaces)
                    rest = rest[rest.index(after: colon)...]
                    guard rest.first == "\"", let end = rest.dropFirst().firstIndex(of: "\"") else {
                        throw Diagnostic(name + ": malformed struct tag")
                    }
                    if tags[key] == nil {
                        tags[key] = rest[..<end].dropFirst().trimmingCharacters(in: .whitespaces)
                    }
                    rest = rest[rest.index(after: end)...]
                }
            }
            let msg = (tags["msg"] ?? "").components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let excluded = msg[0] == "-" || tags["zid"]?.first == "-"
            let zid: Int
            if excluded { zid = -2 }
            else {
                for opt in msg.dropFirst() where !["", "omitempty", "deprecated"].contains(opt) {
                    throw Diagnostic(name + ": unsupported msg option " + opt)
                }
                if let z = tags["zid"] {
                    guard let id = Int(z) else { throw Diagnostic(name + ": bad zid " + z) }
                    zid = id
                } else { zid = -1 }
            }
            var start = 1
            while start < row.count && row[start] == "," { start += 2 }
            guard start < row.count, start == 1 || zid < 0 else { throw Diagnostic(name + ": invalid field") }
            for i in stride(from: 0, to: start, by: 2) where exported(row[i]) {
                let field = row[i]
                guard seen.insert(field).inserted else { throw Diagnostic(name + ": duplicate " + field) }
                do {
                    let w = excluded ? Wire("skip", "") : try resolve(Array(row.dropFirst(start)))
                    let base = msg[0].isEmpty ? field : msg[0]
                    guard identifier(base) || w.type == "skip" else { throw Diagnostic("invalid wire key") }
                    let id = zid < 0 ? "" : (zid < 10 ? "zid0" : "zid") + String(zid)
                    let key = w.type == "skip" ? "" : base + "_" + id + "_" + w.clue
                    result.append(Field(name: field, key: key, type: w.type, zid: zid))
                } catch { throw Diagnostic(name + "." + field + ": " + String(describing: error)) }
            }
        }
        guard result.count <= 256 else { throw Diagnostic(name + ": more than 256 fields") }
        if result.contains(where: { $0.zid >= 0 }) {
            let live = result.filter { $0.zid != -2 }.sorted { $0.zid < $1.zid }
            for (i, f) in live.enumerated() {
                if f.zid == -1 { throw Diagnostic(name + "." + f.name + " has no zid") }
                if f.zid != i { throw Diagnostic(name + (i == 0 ? ": zids must start at 0" : ": gap or duplicate in zids")) }
            }
            return live + result.filter { $0.zid == -2 }
        }
        return result
    }

    // Only by-value record references participate in zero-value cycles.
    var active = Set<String>(), done = Set<String>()
    func visit(_ name: String) throws {
        if done.contains(name) { return }
        guard active.insert(name).inserted else { throw Diagnostic("recursive value type " + name) }
        guard let fields = records[name] else { throw Diagnostic("unknown struct " + name) }
        for f in fields where f.type.first == "@" { try visit(String(f.type.dropFirst())) }
        active.remove(name)
        done.insert(name)
    }

    func generate(_ target: String) throws -> String {
        guard exported(target), !["Greenpack", "Self", "Any"].contains(target), let pkg = pkg else { throw Diagnostic("invalid target " + target) }
        for n in typeNames where exported(n) {
            guard let ts = types[n], ts.first == "struct" else { continue }
            guard ts.count >= 3, ts[1] == "{", ts.last == "}" else { throw Diagnostic("invalid struct " + n) }
            records[n] = try fields(n, Array(ts.dropFirst(2).dropLast()))
        }
        var out = "// Generated by greenpack from Go package " + pkg + "\nimport Greenpack\npublic enum " + target + " {\n"
        for n in constantNames where exported(n) {
            guard let c = constants[n], !c.type.isEmpty, let w = try? resolve([c.type]),
                  w.type.first == "u", let bits = Int(w.type.dropFirst()) else { continue }
            let result = try constant(n, 0)
            guard let v = result.unsigned, v >> bits == 0 else { throw Diagnostic("out of range: " + n) }
            out += "    public static let " + n + ": UInt64 = 0x" + String(v, radix: 16) + "\n"
        }
        var lines = [String]()
        for n in typeNames {
            guard let fs = records[n] else { continue }
            try visit(n)
            let count = fs.filter { $0.zid >= 0 }.count
            var row = n + " " + String(count == 0 ? -1 : count)
            for f in fs { row += " " + f.name + ":" + f.key + ":" + f.type }
            lines.append("\"" + row + "\"")
        }
        return out + "    public static let codec = Greenpack([\n        " + lines.joined(separator: ",\n        ") + "\n    ])\n}\n"
    }
}

do {
    let args = CommandLine.arguments
    guard args.count >= 3 else { throw Diagnostic("usage: greenpack-gen Wire schema.go ...") }
    let compiler = Compiler()
    for path in args.dropFirst(2) { try compiler.parse(String(contentsOfFile: path, encoding: .utf8)) }
    print(try compiler.generate(args[1]), terminator: "")
} catch {
    FileHandle.standardError.write(Data("greenpack: \(error)\n".utf8))
    exit(1)
}

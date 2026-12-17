// Go expressions can exceed UInt64 before narrowing to a field value, as
// in (1 << 64) - 1. Use two words on toolchains predating Swift.Int128.
struct Integer {
    private var hi: UInt64
    private var lo: UInt64
    private static let overflow = Diagnostic("constant overflow")

    init(_ value: UInt64) {
        hi = 0
        lo = value
    }
    private init(_ upper: UInt64, _ lower: UInt64) {
        hi = upper
        lo = lower
    }
    var unsigned: UInt64? { hi == 0 ? lo : nil }
    private var negative: Bool { hi >> 63 != 0 }
    private var zero: Bool { hi == 0 && lo == 0 }
    private var negated: Integer { Integer(~hi &+ (lo == 0 ? 1 : 0), 0 &- lo) }
    private var magnitude: Integer { negative ? negated : self }
    var inverted: Integer { Integer(~hi, ~lo) }

    private func add(_ b: Integer, subtract: Bool) throws -> Integer {
        let (low, carry) = subtract ? lo.subtractingReportingOverflow(b.lo)
                                    : lo.addingReportingOverflow(b.lo)
        let high = subtract ? hi &- b.hi &- (carry ? 1 : 0) : hi &+ b.hi &+ (carry ? 1 : 0)
        let value = Integer(high, low)
        if (negative == b.negative) != subtract && negative != value.negative { throw Self.overflow }
        return value
    }

    private func multiply(_ b: Integer) throws -> Integer {
        let x = magnitude, y = b.magnitude
        guard x.hi == 0 || y.hi == 0 else { throw Self.overflow }
        let product = x.lo.multipliedFullWidth(by: y.lo)
        let cross = x.hi == 0 ? y.hi.multipliedFullWidth(by: x.lo) : x.hi.multipliedFullWidth(by: y.lo)
        let (high, carry) = product.high.addingReportingOverflow(cross.low)
        guard cross.high == 0 && !carry else { throw Self.overflow }
        let value = Integer(high, product.low)
        let signed = negative == b.negative ? value : value.negated
        if !signed.zero && signed.negative != (negative != b.negative) { throw Self.overflow }
        return signed
    }

    private func left(_ count: Int) -> Integer {
        Integer((hi << count) | (lo >> (64-count)), lo << count)
    }

    private func divide(_ b: Integer, remainder: Bool) throws -> Integer {
        guard !b.zero else { throw Diagnostic("division by zero") }
        let x = magnitude, y = b.magnitude
        var q = Integer(0), r = Integer(0)
        for i in (0..<128).reversed() {
            r = r.left(1)
            r.lo |= ((i >= 64 ? x.hi : x.lo) >> (i % 64)) & 1
            q = q.left(1)
            if r.hi > y.hi || (r.hi == y.hi && r.lo >= y.lo) {
                r.hi = r.hi &- y.hi &- (r.lo < y.lo ? 1 : 0)
                r.lo &-= y.lo
                q.lo |= 1
            }
        }
        if remainder { return negative ? r.negated : r }
        if negative != b.negative { return q.negated }
        if q.negative { throw Self.overflow }
        return q
    }

    func apply(_ op: String, _ b: Integer) throws -> Integer {
        switch op {
        case "+", "-": return try add(b, subtract: op == "-")
        case "*": return try multiply(b)
        case "/", "%": return try divide(b, remainder: op == "%")
        case "&": return Integer(hi & b.hi, lo & b.lo)
        case "&^": return Integer(hi & ~b.hi, lo & ~b.lo)
        case "|": return Integer(hi | b.hi, lo | b.lo)
        case "^": return Integer(hi ^ b.hi, lo ^ b.lo)
        case "<<", ">>":
            guard b.hi == 0 && b.lo < 128 else { throw Diagnostic("invalid shift") }
            let n = Int(b.lo)
            if op == "<<" { return left(n) }
            let upper = Int64(bitPattern: hi)
            let lower = n >= 64 ? UInt64(bitPattern: upper >> (n-64)) : (lo >> n) | (hi << (64-n))
            return Integer(UInt64(bitPattern: upper >> n), lower)
        default: throw Diagnostic("unsupported operator " + op)
        }
    }
}

import Greenpack

func expectFailure(_ kind: String, _ run: () throws -> Void) throws {
    do {
        try run()
        fatalError("expected \(kind)")
    } catch let failure as Failure {
        check(failure.kind == kind, "expected \(kind), got \(failure)")
    }
}

func unitTests() throws {
    let maps = Mapcases.codec
    var table = try maps.zero("Table")
    let counts: [MapKey: Value] = [.string("é"): .uint(1), .string("e\u{301}"): .uint(2)]
    check(counts.count == 2, "UTF-8 key identity")
    table["Counts"] = .map(counts)
    let first = try maps.encode("Table", table)
    check(try maps.decodeLenient("Table", first).value == table, "ordinary map")
    check(try maps.decodeStrict("Table", maps.encodeStrict("Table", table)) == table, "canonical map")
    table["Small"] = .map([.int(-129): .uint(1)])
    try expectFailure("Type") { _ = try maps.encodeStrict("Table", table) }

    let codec = Greenpack(["A 3 X:X_zid00_u64:u64 S:S_zid01_str:str B:B_zid02_bin:bin"])
    var v = try codec.zero("A")
    check(try codec.encode("A", v) == [128], "empty")
    for n: UInt64 in [1, 127, 128, 255, 256, 65535, 65536, 4294967295, 4294967296, .max] {
        v["X"] = .uint(n)
        check(try codec.decodeStrict("A", codec.encode("A", v)) == v, "uint64")
    }
    for n in [0, 1, 31, 32, 255, 256, 65535, 65536] {
        v["S"] = .string(String(repeating: "x", count: n))
        v["B"] = .bytes(Array(repeating: 0, count: n))
        let bytes = try codec.encode("A", v)
        check(try codec.decodeStrict("A", bytes) == v, "length \(n)")
        try expectFailure("Short") { _ = try codec.decodeStrict("A", Array(bytes.dropLast())) }
    }
    v["X"] = .string("")
    try expectFailure("Type") { _ = try codec.encode("A", v) }
    let pair = Gocompat.codec
    try expectFailure("Type") { _ = try pair.encode("Pair", ["A": .uint(256), "S": .string("")]) }
    let times: Record = ["Dur": .duration(.min), "At": .time(seconds: .min, nanos: 999999999)]
    check(try pair.decodeStrict("Times", pair.encode("Times", times)) == times, "extensions")
    var twice = unhex("82ab535f7a696430315f737472a1ffab535f7a696430315f737472a178")
    check(try pair.decodeLenient("Pair", twice).value["S"] == .string("x"), "overwritten")
    try expectFailure("Utf8") { _ = try pair.decodeStrict("Pair", twice) }
    twice[twice.count-1] = 255
    try expectFailure("Utf8") { _ = try pair.decodeLenient("Pair", twice) }
    let later = Greenpack(["A 1 X:X_zid00_u64:u64"])
    let old = Greenpack(["A 0"])
    var msg = try later.encode("A", ["X": .uint(42)])
    check(try old.decodeStrict("A", msg).isEmpty, "future")
    msg.removeLast()
    for lead in UInt8.min...UInt8.max {
        let test = msg + [lead]
        let accepted = lead < 128 || [128, 144, 160, 194, 195].contains(lead)
        do {
            _ = try old.decodeStrict("A", test)
            check(accepted, "strict accepted \(lead)")
        } catch is Failure { check(!accepted, "strict rejected \(lead)") }
        let lenient = accepted || lead == 192 || lead >= 224
        do {
            _ = try old.decodeLenient("A", test)
            check(lenient, "lenient accepted \(lead)")
        } catch is Failure { check(!lenient, "lenient rejected \(lead)") }
    }
    let deep = msg + Array(repeating: UInt8(145), count: 10000) + [0]
    try expectFailure("Depth") { _ = try old.decodeStrict("A", deep) }
    check(try old.decodeLenient("A", deep).consumed == deep.count, "iterative skip")
}

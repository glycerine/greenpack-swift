import Greenpack

func check(_ ok: Bool, _ message: @autoclosure () -> String) {
    if !ok { fatalError(message()) }
}
func unhex(_ text: Substring) -> [UInt8] {
    let bytes = Array(text.utf8)
    func digit(_ c: UInt8) -> UInt8 { c >= 97 ? c - 87 : c - 48 }
    var value = [UInt8]()
    value.reserveCapacity(bytes.count / 2)
    for i in stride(from: 0, to: bytes.count, by: 2) {
        value.append(digit(bytes[i]) << 4 | digit(bytes[i+1]))
    }
    return value
}

func vector(_ line: String, _ number: Int) throws {
    let parts = line.split(separator: "|")
    let row = parts[0].split(separator: " ", omittingEmptySubsequences: false)
    let names = row[0].split(separator: ".")
    let codec = names[0] == "mapcases" ? Mapcases.codec : names[0] == "gocompat" ? Gocompat.codec : Deleg3.codec
    let name = String(names[1])
    let input = unhex(row[1])
    let golden = row.count == 2
    let want = golden ? "ok" : String(row[2])
    let context = "row \(number) \(row[0])"
    do {
        let (value, consumed) = try codec.decodeLenient(name, input)
        check(want == "ok", context + " unexpected lenient acceptance")
        let re = try codec.encodeStrict(name, value)
        check(re == (golden ? input : unhex(row[4])), context + " lenient bytes")
        check(input.count - consumed == (golden ? 0 : Int(row[3])!), context + " rest")
    } catch let e as Failure {
        let got = e.kind == "Utf8" ? "utf8" : "err"
        check(got == want, context + " lenient \(e) expected \(want)")
    }
    do {
        let value = try codec.decodeStrict(name, input)
        let re = try codec.encodeStrict(name, value)
        let strict = parts[1].split(separator: " ")
        check(strict[0] == "ok", context + " strict accepted, expected \(parts[1])")
        check(re == (strict[1] == "=" ? input : unhex(strict[1])), context + " strict bytes")
    } catch let e as Failure {
        let got = "err \(e.kind) \(e.offset)"
        check(got == parts[1], context + " strict \(got) expected \(parts[1])")
    }
}

try unitTests()
var n = 0
while let line = readLine() {
    n += 1
    try vector(line, n)
}
let expected = CommandLine.arguments.dropFirst().first.flatMap { Int($0) } ?? 32034
check(n == expected, "incomplete vectors")
print("\(n) inputs passed both modes")

# greenpack-swift

[greenpack](https://github.com/glycerine/greenpack) for Swift. greenpack is
msgpack2 in which every struct is a map whose keys carry the field name, a
stable field number (zid) and a type clue: `BankID_zid05_ary`. Fields can
be added over time without breaking old readers.

## Swift 5.3+ on 64-bit platforms

The schema tells the codec which fields to write and how to interpret
them. For example, this Go declaration associates the field `Name` with
the wire key `Name_zid00_str` and a string value.

```go
package wire

type Hello struct {
    Name string `zid:"0"`
}
```

You can supply that table directly in Swift with
`let codec = Greenpack(["Hello 1 Name:Name_zid00_str:str"])`.
The row gives the struct name, number of zids and a field entry in
`name:key:type` order.

To share the Go definition, save it as `wire.go` and generate the table
using the Swift compiler. Rerun the generator when the schema changes.

```sh
make generator
.build/greenpack-gen Wire wire.go >Wire.swift
```

Swift Package Manager also provides the executable as `greenpack-gen`.
Include the generated file in your application target and link the
Greenpack library. The runtime uses only the Swift standard library.

```swift
import Greenpack

let codec = Wire.codec
var hello = try codec.zero("Hello")
hello["Name"] = .string("world")
let bytes = try codec.encode("Hello", hello)
let back = try codec.decodeStrict("Hello", bytes)
let first = try codec.decodeLenient("Hello", bytes)
```

Record is a dictionary from Go field names to Value. Use .uint for unsigned
integers, .duration for signed nanoseconds, .time for Unix seconds and nanos,
.bool, .string, .bytes, .array and .record. Start with zero to populate
every field. Codec errors throw Failure with kind and offset.

## Schemas and compatibility

The native generator reads one or more trusted Go source files from a
single package. It parses declarations without running Go. Supported fields match the Rust
and JavaScript ports, including unsigned integers, bool, string, binary,
fixed byte arrays, time.Time, time.Duration, nested structs, named types
slices and maps. Unsupported types such as pointers fail generation.

Strict decoding checks canonical forms, field order, Critical at zid 0,
unknown values and full consumption. Unknown fields are discarded, so
re-encoding with an older schema can lose fields. Lenient decoding accepts
one object and reports bytes consumed. Both modes reject malformed UTF-8
string values in the final record. Lenient mode also limits nesting and slice allocation.

## Maps and canonical encoding

Map fields are supported, including nested maps and maps in slices.
Keys may be strings, `byte`, or signed or unsigned integers of 8, 16,
32 or 64 bits. The ports treat `int` and `uint` as 64-bit keys.
Use explicit widths for portable schemas.

Use `.map([.string("a"): .uint(1)])` for a Go `map[string]uint64`.
`MapKey` supports `.string`, `.int` and `.uint`. Its string equality preserves
different UTF-8 spellings of the same Unicode character. Ordinary
`codec.encode("Table", value)` follows dictionary iteration order.
Use `codec.encodeStrict("Table", value)` to sort keys for canonical output.

Strict mode requires a canonical representation at every nesting level.
String keys sort lexicographically by UTF-8 bytes and integer keys sort
numerically. Strict readers reject duplicate and out-of-order keys.
Lenient readers accept any order and keep the last value for a repeated
key. Empty map fields are omitted. Zero values inside maps are preserved.

For matching Go output, generate the Go codec with `greenpack -strict`.
Ordinary Go generation keeps native map iteration order and avoids sorting.

Run `make test` with gzip installed. The tests regenerate and compare the
schema files, check invalid declarations, run 365 map cases and exercise
32,034 inputs from
greenpack-rs/test_vectors/greenpack (Go, Rust and JavaScript), checking
bytes, lenient results and strict error kinds and offsets. To refresh
the combined fixture from a sibling checkout run
`sh test/vectors.sh | gzip -n >test/vectors.gz`. The generated test schemas
come from greenpack-js/_schemas/{gocompat,deleg3} with class names
Gocompat and Deleg3.

With all five repositories checked out as siblings, run
`bash ../greenpack-rs/compat/all-languages.sh` for the cross-language
suite. It regenerates Go reference data, checks the bundled fixtures,
runs each compatibility suite and compares a second seeded corpus.
The five-language suite requires Go, Cargo, Java 17+, Swift 5.3+ and
Node.js for the JavaScript implementation only.

----------
Copyright (C) 2026 Jason E. Aten, Ph.D.

License: MIT (see the LICENSE file).

/// Little-endian encoding for the command stream, events and effect results.
package enum Wire {
    package static let effectNode = UInt32.max

    package static func putU16(_ bytes: inout [UInt8], _ value: UInt16) {
        put(&bytes, UInt64(value), count: 2)
    }

    package static func putU32(_ bytes: inout [UInt8], _ value: UInt32) {
        put(&bytes, UInt64(value), count: 4)
    }

    package static func putU64(_ bytes: inout [UInt8], _ value: UInt64) {
        put(&bytes, value, count: 8)
    }

    package static func putI64(_ bytes: inout [UInt8], _ value: Int64) {
        putU64(&bytes, UInt64(bitPattern: value))
    }

    package static func putStr(_ bytes: inout [UInt8], _ value: String) {
        let utf8 = value.utf8
        putU32(&bytes, UInt32(utf8.count))
        bytes.append(contentsOf: utf8)
    }

    package static func serviceAnswer(tag: UInt16, _ body: [UInt8], handleCount: Int, last: Bool) -> [UInt8] {
        var bytes: [UInt8] = [32, last ? 1 : 0]
        putU16(&bytes, tag)
        putU32(&bytes, UInt32(handleCount))
        putU32(&bytes, UInt32(body.count))
        bytes.append(contentsOf: body)
        return bytes
    }

    private static func put(_ bytes: inout [UInt8], _ value: UInt64, count: Int) {
        for i in 0..<count {
            bytes.append(UInt8(truncatingIfNeeded: value >> (8 * i)))
        }
    }
}

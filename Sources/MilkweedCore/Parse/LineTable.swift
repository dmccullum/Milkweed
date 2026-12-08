/// Line starts of a UTF-8 buffer, and conversion from byte offsets to UTF-16 offsets.
///
/// Lines end at `\n`, `\r\n` or `\r`, as in cmark. Built in one pass; `utf16Offset(ofByte:)` is O(log lines) on
/// ASCII lines and walks only the bytes of one line otherwise, resuming from its last answer on that line.
struct LineTable {
    /// Byte offset of each line's first byte. Always at least one line.
    private(set) var starts: [Int] = [0]
    /// Byte offset of each line's end, line break excluded.
    private(set) var ends: [Int] = []
    /// UTF-16 offset of each line's first byte.
    private(set) var utf16Starts: [Int] = [0]
    /// Whether the line is pure ASCII (byte offset = UTF-16 offset).
    private(set) var ascii: [Bool] = []
    let byteCount: Int
    let utf16Count: Int

    private var cacheLine = -1
    private var cacheByte = 0
    private var cacheUTF16 = 0

    init(_ bytes: UnsafeBufferPointer<UInt8>) {
        byteCount = bytes.count
        var utf16 = 0
        var lineASCII = true
        var i = 0
        let n = bytes.count
        starts.reserveCapacity(n / 40 + 1)
        while i < n {
            let b = bytes[i]
            if b == 0x0A || b == 0x0D {
                ends.append(i)
                ascii.append(lineASCII)
                lineASCII = true
                if b == 0x0D, i + 1 < n, bytes[i + 1] == 0x0A { i += 1; utf16 += 1 }
                i += 1
                utf16 += 1
                starts.append(i)
                utf16Starts.append(utf16)
                continue
            }
            if b >= 0x80 {
                lineASCII = false
                if b >= 0xF0 { utf16 += 2 } else if b >= 0xC0 { utf16 += 1 }
            } else {
                utf16 += 1
            }
            i += 1
        }
        ends.append(n)
        ascii.append(lineASCII)
        utf16Count = utf16
    }

    var count: Int { starts.count }

    /// The 0-based line holding `byte` (a line break belongs to the line it ends).
    func line(ofByte byte: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= byte { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    mutating func utf16Offset(ofByte byte: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Int {
        let line = line(ofByte: byte)
        let start = starts[line]
        if ascii[line] || byte <= start { return utf16Starts[line] + (byte - start) }
        var b = start, u = utf16Starts[line]
        if line == cacheLine, cacheByte <= byte { b = cacheByte; u = cacheUTF16 }
        let stop = min(byte, ends[line])
        while b < stop {
            let x = bytes[b]
            if x < 0x80 || x >= 0xC0 { u += x >= 0xF0 ? 2 : 1 }
            b += 1
        }
        cacheLine = line
        cacheByte = stop
        cacheUTF16 = u
        // Past the line's end (inside its line break): line breaks are ASCII.
        return byte > stop ? u + (byte - stop) : u
    }
}

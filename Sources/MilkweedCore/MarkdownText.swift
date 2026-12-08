import Foundation

/// A Markdown file as text, kept so that saving it writes the same bytes back.
///
/// The text keeps the file's line endings as they are (`\r\n` stays `\r\n`), and the byte-order mark is held
/// apart from the text and written back only if the file had one. Decoding valid UTF-8 into a `String` and
/// encoding it again is lossless, so an unedited file saves byte for byte, and an edit changes only the bytes
/// it touches.
public struct MarkdownText: Sendable, Equatable {
    public enum Encoding: Sendable, Equatable {
        case utf8
        case utf8WithBOM
    }

    /// The line endings the file uses, read once at load.
    public enum LineEnding: Sendable, Equatable {
        case lf
        case crlf
        case cr
        /// More than one kind; `dominant` is the most common.
        case mixed(dominant: Kind)
        /// No line breaks at all; new lines get `\n`.
        case none

        public enum Kind: Sendable, Equatable { case lf, crlf, cr }

        /// What a newline typed into this file should insert.
        public var newline: String {
            switch self {
            case .lf, .none, .mixed(dominant: .lf): "\n"
            case .crlf, .mixed(dominant: .crlf): "\r\n"
            case .cr, .mixed(dominant: .cr): "\r"
            }
        }
    }

    public enum ReadError: Error, Equatable, LocalizedError {
        /// The file starts with a UTF-16 or UTF-32 byte-order mark.
        case unsupportedEncoding(String)
        /// The bytes aren't valid UTF-8; `offset` is the first bad byte.
        case invalidUTF8(offset: Int)

        public var errorDescription: String? {
            switch self {
            case .unsupportedEncoding(let name): "The file is \(name). Milkweed opens UTF-8 files."
            case .invalidUTF8(let offset): "The file isn’t valid UTF-8 (byte \(offset))."
            }
        }
    }

    static let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

    public let encoding: Encoding
    public let lineEnding: LineEnding
    /// The file's text without the byte-order mark, line endings as in the file.
    public var text: String

    public init(text: String = "", encoding: Encoding = .utf8) {
        self.text = text
        self.encoding = encoding
        lineEnding = Self.detectLineEnding(Array(text.utf8)[...])
    }

    /// Reads a file's bytes. Throws for UTF-16/32 files and invalid UTF-8.
    public init(data: Data) throws {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xFE, 0xFF]) || bytes.starts(with: [0xFF, 0xFE]) {
            throw ReadError.unsupportedEncoding(bytes.starts(with: [0xFF, 0xFE, 0, 0]) ? "UTF-32" : "UTF-16")
        }
        if bytes.starts(with: [0, 0, 0xFE, 0xFF]) { throw ReadError.unsupportedEncoding("UTF-32") }
        let hasBOM = bytes.starts(with: Self.bom)
        let body = bytes[(hasBOM ? 3 : 0)...]
        guard let decoded = String(validating: body, as: UTF8.self) else {
            throw ReadError.invalidUTF8(offset: Self.firstInvalidUTF8Offset(body) + (hasBOM ? 3 : 0))
        }
        text = decoded
        encoding = hasBOM ? .utf8WithBOM : .utf8
        lineEnding = Self.detectLineEnding(body)
    }

    /// The bytes to write: the byte-order mark if the file had one, then the text as UTF-8.
    public func data() -> Data {
        var out = Data()
        out.reserveCapacity(text.utf8.count + 3)
        if encoding == .utf8WithBOM { out.append(contentsOf: Self.bom) }
        out.append(contentsOf: text.utf8)
        return out
    }

    // MARK: Detection

    static func detectLineEnding(_ bytes: ArraySlice<UInt8>) -> LineEnding {
        var lf = 0, crlf = 0, cr = 0
        bytes.withUnsafeBufferPointer { buffer in
            var i = 0
            let n = buffer.count
            while i < n {
                switch buffer[i] {
                case 0x0A: lf += 1
                case 0x0D:
                    if i + 1 < n, buffer[i + 1] == 0x0A { crlf += 1; i += 1 } else { cr += 1 }
                default: break
                }
                i += 1
            }
        }
        let kinds = [(LineEnding.Kind.lf, lf), (.crlf, crlf), (.cr, cr)].filter { $0.1 > 0 }
        switch kinds.count {
        case 0: return .none
        case 1:
            switch kinds[0].0 {
            case .lf: return .lf
            case .crlf: return .crlf
            case .cr: return .cr
            }
        default:
            // A tie goes to the kind listed first: LF, then CRLF.
            let dominant = kinds.dropFirst().reduce(kinds[0]) { $1.1 > $0.1 ? $1 : $0 }
            return .mixed(dominant: dominant.0)
        }
    }

    /// Where decoding first fails, for the error message. Checks lead and continuation bytes, not overlongs.
    static func firstInvalidUTF8Offset(_ bytes: ArraySlice<UInt8>) -> Int {
        let b = Array(bytes)
        var i = 0
        while i < b.count {
            let lead = b[i]
            let length = lead < 0x80 ? 1 : lead >> 5 == 0b110 ? 2 : lead >> 4 == 0b1110 ? 3 : lead >> 3 == 0b11110 ? 4 : 0
            guard length > 0, i + length <= b.count else { return i }
            for j in 1..<length where b[i + j] >> 6 != 0b10 { return i }
            i += length
        }
        return i
    }
}

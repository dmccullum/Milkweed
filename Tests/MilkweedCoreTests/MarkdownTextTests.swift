import Foundation
import Testing
@testable import MilkweedCore

/// Byte-exact fixtures: each one is the whole file.
struct Fixture: Sendable, CustomTestStringConvertible {
    let name: String
    let bytes: [UInt8]
    var testDescription: String { name }

    init(_ name: String, _ text: String, bom: Bool = false) {
        self.name = name
        bytes = (bom ? MarkdownText.bom : []) + Array(text.utf8)
    }

    static let all: [Fixture] = [
        Fixture("LF", "# Title\n\nA paragraph.\n\n- one\n- two\n"),
        Fixture("CRLF", "# Title\r\n\r\nA paragraph.\r\n\r\n- one\r\n- two\r\n"),
        Fixture("BOM", "# Title\n\nWith a byte-order mark.\n", bom: true),
        Fixture("BOM + CRLF", "# Title\r\n\r\nBoth.\r\n", bom: true),
        Fixture("no trailing newline", "# Title\n\nLast line has no newline"),
        Fixture("trailing whitespace", "Line with two spaces  \nTabs after\t\t\n   \n"),
        Fixture("tabs", "\t- indented\n\t\t- deeper\n```\n\tcode\n```\n"),
        Fixture("emoji", "# 🎉 Party\n\nFamily: 👨‍👩‍👧‍👦, flag: 🇳🇿, skin: 👍🏽, café, naïve, e\u{301}\n"),
        Fixture("mixed", "LF line\nCRLF line\r\nCR line\rLF again\n\r\n"),
        Fixture("empty", ""),
        Fixture("CR only", "old\rmac\rfile\r")
    ]
}

@Suite struct RoundTrip {
    @Test(arguments: Fixture.all)
    func unchangedSaveIsIdentical(_ fixture: Fixture) throws {
        let model = try MarkdownText(data: Data(fixture.bytes))
        #expect([UInt8](model.data()) == fixture.bytes)
    }

    /// One character typed into the middle changes only the bytes at that spot.
    @Test(arguments: Fixture.all)
    func oneCharacterInsertChangesOnlyThatSpot(_ fixture: Fixture) throws {
        var model = try MarkdownText(data: Data(fixture.bytes))
        // Insert at a Character boundary, as a text view would, in the middle of the text.
        let middle = model.text.index(model.text.startIndex, offsetBy: model.text.count / 2)
        let prefixBytes = model.text[..<middle].utf8.count + (model.encoding == .utf8WithBOM ? 3 : 0)
        model.text.insert("x", at: middle)
        let out = [UInt8](model.data())
        #expect(out.count == fixture.bytes.count + 1)
        #expect(Array(out.prefix(prefixBytes)) == Array(fixture.bytes.prefix(prefixBytes)))
        #expect(out[prefixBytes] == UInt8(ascii: "x"))
        #expect(Array(out.suffix(fixture.bytes.count - prefixBytes)) == Array(fixture.bytes.suffix(fixture.bytes.count - prefixBytes)))
    }

    /// Decomposed and precomposed “é” compare equal as Strings; the bytes must still come back as they were.
    @Test func normalizationIsKept() throws {
        let decomposed = Array("e\u{301}".utf8), precomposed = Array("\u{E9}".utf8)
        #expect(try [UInt8](MarkdownText(data: Data(decomposed)).data()) == decomposed)
        #expect(try [UInt8](MarkdownText(data: Data(precomposed)).data()) == precomposed)
    }
}

@Suite struct Detection {
    @Test func encoding() throws {
        #expect(try MarkdownText(data: Data("a".utf8)).encoding == .utf8)
        #expect(try MarkdownText(data: Data(MarkdownText.bom + Array("a".utf8))).encoding == .utf8WithBOM)
        #expect(try MarkdownText(data: Data(MarkdownText.bom + Array("a".utf8))).text == "a")
    }

    @Test func lineEndings() throws {
        func ending(_ s: String) throws -> MarkdownText.LineEnding { try MarkdownText(data: Data(s.utf8)).lineEnding }
        #expect(try ending("a\nb\n") == .lf)
        #expect(try ending("a\r\nb\r\n") == .crlf)
        #expect(try ending("a\rb\r") == .cr)
        #expect(try ending("no breaks") == .none)
        #expect(try ending("a\r\nb\r\nc\n") == .mixed(dominant: .crlf))
        #expect(try ending("a\nb\r\n") == .mixed(dominant: .lf))
        #expect(try ending("a\r\nb\r\n").newline == "\r\n")
        #expect(try ending("plain").newline == "\n")
    }

    @Test func rejectsOtherEncodings() {
        #expect(throws: MarkdownText.ReadError.unsupportedEncoding("UTF-16")) { try MarkdownText(data: Data([0xFF, 0xFE, 0x41, 0])) }
        #expect(throws: MarkdownText.ReadError.unsupportedEncoding("UTF-16")) { try MarkdownText(data: Data([0xFE, 0xFF, 0, 0x41])) }
        #expect(throws: MarkdownText.ReadError.invalidUTF8(offset: 2)) { try MarkdownText(data: Data([0x41, 0x42, 0xC3, 0x28])) }
        #expect(throws: MarkdownText.ReadError.invalidUTF8(offset: 4)) { try MarkdownText(data: Data(MarkdownText.bom + [0x41, 0xFF])) }
    }
}

@Suite struct Performance {
    /// A generated 5 MB file: headings, paragraphs, lists, code and tables, repeated.
    static func fiveMegabytes() -> Data {
        let block = """
        ## Section heading

        A paragraph with **bold**, _italic_, `code`, a [link](https://example.com) and an emoji 📝. \
        Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt.

        - [ ] task item
        - [x] done item
          - nested

        | Column | Value |
        |--------|------:|
        | one    |     1 |

        ```swift
        let x = 42
        ```


        """
        var data = Data()
        let chunk = Data(block.utf8)
        while data.count < 5 * 1_024 * 1_024 { data.append(chunk) }
        return data
    }

    @Test func fiveMegabyteLoadIsWithinBudget() throws {
        let data = Self.fiveMegabytes()
        let clock = ContinuousClock()
        var model: MarkdownText?
        let elapsed = try clock.measure { model = try MarkdownText(data: data) }
        let ms = Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1_000
        print("MILKWEED_5MB_LOAD bytes=\(data.count) ms=\(String(format: "%.1f", ms))")
        #expect(model?.lineEnding == .lf)
        #expect(model?.data() == data)
        // Budget for a debug build; release is several times faster (see the app's --self-test).
        #expect(elapsed < .milliseconds(500))
    }
}

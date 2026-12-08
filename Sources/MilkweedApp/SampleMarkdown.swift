import Foundation

/// Deterministic Markdown for the performance self-test: sections of headings, prose paragraphs (some one line,
/// some wrapped at 80 columns) with inline markup, lists, task lists, quotes, fenced code, tables and footnotes,
/// in roughly the proportions of real notes and READMEs.
enum SampleMarkdown {
    /// About `lines` lines.
    static func lines(_ lines: Int) -> String {
        var generator = Generator()
        while generator.lineCount < lines { generator.addSection() }
        return generator.text
    }

    /// At least `bytes` bytes of UTF-8.
    static func bytes(_ bytes: Int) -> String {
        var generator = Generator()
        while generator.text.utf8.count < bytes { generator.addSection() }
        return generator.text
    }

    private struct Generator {
        var text = ""
        var lineCount = 0
        private var seed: UInt64 = 0x5EED_1234
        private var sectionNumber = 0

        private static let words = """
            the pilcrow marks a new paragraph scribes drew it in red ink after copying text rubricator margin \
            capitulum chapter mark letter stroke bowl page column line type set print press editor file plain \
            markdown heading list quote code table link note draft revision outline section measure rhythm \
            reader writer serif sans mono space blank indent ragged justified hyphen glyph
            """.split(separator: " ").map(String.init)

        private mutating func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }

        private mutating func word() -> String { Self.words[next(Self.words.count)] }

        private mutating func sentence() -> String {
            var parts: [String] = []
            for i in 0..<(8 + next(12)) {
                var w = word()
                if i == 0 { w = w.prefix(1).uppercased() + w.dropFirst() }
                switch next(40) {
                case 0: w = "**\(w)**"
                case 1: w = "*\(w)*"
                case 2: w = "`\(w)()`"
                case 3: w = "[\(w)](https://example.com/\(w))"
                case 4: w = "~~\(w)~~"
                case 5: w = "_\(w)_"
                default: break
                }
                parts.append(w)
            }
            return parts.joined(separator: " ") + (next(8) == 0 ? "[^\(next(3) + 1)]." : ".")
        }

        private mutating func emit(_ lines: [String]) {
            for line in lines { text += line + "\n" }
            text += "\n"
            lineCount += lines.count + 1
        }

        private mutating func paragraph() {
            let body = (0..<(2 + next(4))).map { _ in sentence() }.joined(separator: " ")
            if next(2) == 0 {
                emit([body])
            } else {
                // Hard-wrapped at 80 columns.
                var lines: [String] = [], line = ""
                for w in body.split(separator: " ") {
                    if line.count + w.count + 1 > 80, !line.isEmpty { lines.append(line); line = "" }
                    line += line.isEmpty ? String(w) : " " + w
                }
                if !line.isEmpty { lines.append(line) }
                emit(lines)
            }
        }

        mutating func addSection() {
            sectionNumber += 1
            emit([(sectionNumber % 6 == 1 ? "# " : "## ") + "Section \(sectionNumber): \(word()) and \(word())"])
            for _ in 0..<(2 + next(3)) {
                switch next(9) {
                case 0, 1, 2, 3: paragraph()
                case 4: emit((0..<(3 + next(5))).map { _ in "- " + sentence() })
                case 5: emit((0..<(2 + next(4))).map { "- [\(next(2) == 0 ? " " : "x")] " + word() + " " + word() + " \($0)" })
                case 6: emit(["> " + sentence(), "> " + sentence()])
                case 7:
                    emit(["```swift", "let \(word()) = \"\(word())\"", "for item in items where item.isEmpty {",
                          "    print(item, \(next(100)))", "}", "```"])
                default:
                    emit(["| Name | Count | Note |", "|------|------:|------|"] + (0..<(2 + next(4))).map { "| \(word()) | \($0) | \(word()) |" })
                }
                if next(4) == 0 { emit(["### \(word().capitalized) notes"]); paragraph() }
            }
            if sectionNumber == 25 { emit(["[^1]: A footnote about \(word()).", "[^2]: Another note.", "[^3]: A third."]) }
        }
    }
}

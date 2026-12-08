import Foundation
@testable import MilkweedCore

/// A spec example from the vendored cmark-gfm test files.
struct SpecExample: Codable, Sendable, CustomTestStringConvertible {
    let example: Int
    let section: String
    let `extension`: String
    let markdown: String
    let html: String
    var testDescription: String { "\(example) \(section)" }

    static func load(_ name: String) -> [SpecExample] {
        let url = fixturesURL.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([SpecExample].self, from: data)) ?? []
    }

    static let spec = load("cmark-gfm-spec.json")
    static let extensions = load("cmark-gfm-extensions.json")
}

let fixturesURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures")

import Testing

extension DocumentTree {
    /// Every problem with the tree's ranges, as readable strings (empty when the tree is sound).
    func rangeProblems(in text: String) -> [String] {
        let count = text.utf16.count
        var problems: [String] = []
        var markers: [(TextSpan, String)] = []
        var texts: [(TextSpan, String)] = []

        func check(_ node: MarkdownNode, parent: MarkdownNode?, path: String) {
            let here = "\(path)/\(node.kind)"
            if node.range.location < 0 || node.range.end > count || node.range.length < 0 {
                problems.append("\(here) range \(node.range) outside text of \(count)")
            }
            if !node.range.contains(node.content) { problems.append("\(here) content \(node.content) outside \(node.range)") }
            if let parent, !parent.range.contains(node.range) {
                problems.append("\(here) \(node.range) outside parent \(parent.range)")
            }
            var last = -1
            for marker in node.markers {
                if !node.range.contains(marker.range) { problems.append("\(here) marker \(marker) outside \(node.range)") }
                if marker.range.location < last { problems.append("\(here) markers out of order") }
                last = marker.range.end
                markers.append((marker.range, "\(here) \(marker.kind)"))
            }
            last = -1
            for child in node.children {
                if child.range.location < last { problems.append("\(here) children overlap or out of order at \(child.range)") }
                last = child.range.end
                check(child, parent: node, path: here)
            }
            if case .text = node.kind {
                // The text minus its escape markers is content.
                var start = node.range.location
                for escape in node.markers {
                    texts.append((TextSpan(location: start, length: escape.range.location - start), here))
                    start = escape.range.end
                }
                texts.append((TextSpan(location: start, length: node.range.end - start), here))
            }
        }
        for node in nodes { check(node, parent: nil, path: "") }

        markers.sort { $0.0.location < $1.0.location }
        for (a, b) in zip(markers, markers.dropFirst()) where a.0.end > b.0.location {
            problems.append("markers overlap: \(a.1) \(a.0) and \(b.1) \(b.0)")
        }
        let sortedTexts = texts.filter { !$0.0.isEmpty }.sorted { $0.0.location < $1.0.location }
        var m = 0
        for (range, path) in sortedTexts {
            while m < markers.count, markers[m].0.end <= range.location { m += 1 }
            var k = m
            while k < markers.count, markers[k].0.location < range.end {
                if markers[k].0.intersects(range) { problems.append("marker \(markers[k].1) \(markers[k].0) overlaps text \(path) \(range)") }
                k += 1
            }
        }
        return problems
    }

    /// An indented dump of the tree with each node's source, for failure messages.
    func dump(_ text: String) -> String {
        let utf16 = Array(text.utf16)
        func src(_ r: TextSpan) -> String {
            guard r.location >= 0, r.end <= utf16.count else { return "<out of range>" }
            return String(decoding: utf16[r.range], as: UTF16.self).debugDescription
        }
        var out = ""
        for node in nodes {
            node.walk { n, depth in
                out += String(repeating: "  ", count: depth) + "\(n.kind) \(n.range) \(src(n.range))"
                if !n.markers.isEmpty { out += " markers: " + n.markers.map { "\($0.kind)\(src($0.range))" }.joined(separator: " ") }
                out += "\n"
            }
        }
        return out
    }
}

/// A seeded generator so random tests repeat.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

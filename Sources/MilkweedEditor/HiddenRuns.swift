import AppKit
import MilkweedCore

/// Where the caret may rest in text with hidden markers (`.milkweedHidden`): the page's text, and a table cell's
/// field. The caret and the ends of a selection never sit inside a hidden run, and the arrow keys cross one as
/// part of a step.
struct HiddenRuns {
    let storage: NSTextStorage
    private var text: NSString { storage.mutableString }

    /// The `LivePresentation.Edge` of the hidden character at `i`, or nil when it shows.
    func edge(_ i: Int) -> Int? {
        guard i >= 0, i < storage.length else { return nil }
        return storage.attribute(.milkweedHidden, at: i, effectiveRange: nil) as? Int
    }

    /// The positions that look the same as `p`: every character between them is hidden.
    func slot(_ p: Int) -> (start: Int, end: Int) {
        var a = p, b = p
        while a > 0, edge(a - 1) != nil { a -= 1 }
        while b < storage.length, edge(b) != nil { b += 1 }
        return (a, b)
    }

    func isStrictlyInside(_ p: Int) -> Bool {
        guard let before = edge(p - 1) else { return false }
        return edge(p) == before
    }

    func isBreak(_ i: Int) -> Bool {
        guard i >= 0, i < storage.length else { return false }
        let c = text.character(at: i)
        return c == 10 || c == 13
    }

    /// Where the caret rests among positions that look the same: after line prefixes, before opening markers,
    /// after closing markers (so typing next to a styled word is plain), but before a hidden line end.
    func restingPosition(_ p: Int) -> Int {
        let (a, b) = slot(p)
        guard a < b else { return p }
        var q = a
        for i in a..<b where edge(i) == LivePresentation.Edge.prefix.rawValue { q = i + 1 }
        var j = q, crossesBreak = false
        while j < b, edge(j) == LivePresentation.Edge.trailing.rawValue {
            if isBreak(j) { crossesBreak = true }
            j += 1
        }
        return crossesBreak ? q : j
    }

    /// One visible character right or left of `p`, hidden runs crossed as part of the step.
    func step(from p: Int, left: Bool) -> Int {
        let (a, b) = slot(p)
        if left {
            guard a > 0 else { return restingPosition(p) }
            return restingPosition(text.rangeOfComposedCharacterSequence(at: a - 1).location)
        }
        guard b < storage.length else { return restingPosition(p) }
        return restingPosition(NSMaxRange(text.rangeOfComposedCharacterSequence(at: b)))
    }

    /// `p` moved out of a hidden run, if it is inside one.
    func outside(_ p: Int, left: Bool) -> Int {
        var q = p
        while isStrictlyInside(q) { q += left ? -1 : 1 }
        return q
    }

    /// A caret inside a hidden run, or in front of a hidden line prefix (a line start), moves to where typing
    /// shows: typing at a heading's start must give `# XTitle`, not `X# Title`.
    func settledCaret(_ p: Int) -> Int {
        if isStrictlyInside(p) || edge(p) == LivePresentation.Edge.prefix.rawValue { return restingPosition(p) }
        return p
    }

    /// The selection to make when the text view is about to change it from `old` to `new`, by the key command
    /// being performed, by the mouse, or (neither) by the app.
    func snap(from old: [NSValue], to new: [NSValue], command: Selector?, mouse: Bool) -> [NSValue] {
        guard new.count == 1, let o = old.first?.rangeValue else { return new }
        let n = new[0].rangeValue
        func caret(_ p: Int) -> [NSValue] { [NSValue(range: NSRange(location: p, length: 0))] }
        func range(_ a: Int, _ b: Int) -> [NSValue] { [NSValue(range: NSRange(location: min(a, b), length: abs(b - a)))] }

        if let command {
            let name = NSStringFromSelector(command)
            let left = ["Left", "Backward", "Up", "Beginning"].contains { name.contains($0) }
            let extending = name.hasSuffix("AndModifySelection:")
            let base = name.replacingOccurrences(of: "AndModifySelection", with: "")
            let characterMove = ["moveLeft:", "moveRight:", "moveBackward:", "moveForward:"].contains(base)
            if !extending {
                if characterMove, o.length == 0, n.length == 0 { return caret(step(from: o.location, left: left)) }
                if n.length == 0 { return caret(restingPosition(outside(n.location, left: left))) }
                return range(outside(n.location, left: true), outside(NSMaxRange(n), left: false))
            }
            let anchor: Int, movingFrom: Int, movingTo: Int
            if o.length == 0 {
                anchor = o.location
                movingFrom = o.location
                movingTo = n.location == o.location ? NSMaxRange(n) : n.location
            } else if n.location != o.location, NSMaxRange(n) == NSMaxRange(o) {
                anchor = NSMaxRange(o); movingFrom = o.location; movingTo = n.location
            } else if n.location == o.location, NSMaxRange(n) != NSMaxRange(o) {
                anchor = o.location; movingFrom = NSMaxRange(o); movingTo = NSMaxRange(n)
            } else {
                return range(outside(n.location, left: true), outside(NSMaxRange(n), left: false))
            }
            let moved = characterMove ? step(from: movingFrom, left: left) : restingPosition(outside(movingTo, left: left))
            return range(anchor, moved)
        }
        if mouse {
            if n.length == 0 { return caret(restingPosition(n.location)) }
            return range(restingPosition(outside(n.location, left: true)), restingPosition(outside(NSMaxRange(n), left: false)))
        }
        // Programmatic (typing, undo, the outline): only out of a hidden run.
        if n.length == 0 { return caret(settledCaret(n.location)) }
        return range(outside(n.location, left: true), outside(NSMaxRange(n), left: false))
    }
}

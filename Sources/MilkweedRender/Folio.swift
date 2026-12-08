import AppKit
import PDFKit

/// The page number centred in the bottom margin of every page (Print C's folio).
///
/// WebKit doesn't draw CSS paged-media margin boxes (`@bottom-center { content: counter(page) }`), and its print
/// header and footer hooks aren't public, so the folio is added to the printed PDF afterwards: each page is drawn
/// into a new PDF with its number as real text (it can be selected, searched and extracted), and the page's links,
/// web and in-document (footnotes, `#anchors`), are added back.
enum Folio {
    static let font = NSFont.systemFont(ofSize: 9)
    static let colour = NSColor(white: 0, alpha: 0.58)

    static func stamp(_ data: Data, bottomMargin: CGFloat, title: String) -> Data? {
        guard let source = PDFDocument(data: data), source.pageCount > 0 else { return nil }
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else { return nil }
        let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Milkweed"]
        var firstBox = source.page(at: 0)!.bounds(for: .mediaBox)
        guard let context = CGContext(consumer: consumer, mediaBox: &firstBox, info as CFDictionary) else { return nil }

        // In-document link targets, by page, named before any page is drawn.
        struct Target { var name: String; var point: CGPoint }
        var targets: [Int: [Target]] = [:]
        var links: [Int: [(CGRect, URL?, String?)]] = [:]
        for index in 0..<source.pageCount {
            guard let page = source.page(at: index) else { continue }
            for annotation in page.annotations where annotation.type == "Link" {
                var url = annotation.url
                var destination = annotation.destination
                if let action = annotation.action as? PDFActionURL { url = action.url }
                if let action = annotation.action as? PDFActionGoTo { destination = action.destination }
                if let url {
                    links[index, default: []].append((annotation.bounds, url, nil))
                } else if let destination, let target = destination.page {
                    let targetIndex = source.index(for: target)
                    let point = usablePoint(destination.point, in: target.bounds(for: .mediaBox))
                    let name = "p\(targetIndex)-\(Int(point.x))-\(Int(point.y))"
                    if !(targets[targetIndex]?.contains { $0.name == name } ?? false) {
                        targets[targetIndex, default: []].append(Target(name: name, point: point))
                    }
                    links[index, default: []].append((annotation.bounds, nil, name))
                }
            }
        }

        for index in 0..<source.pageCount {
            guard let page = source.page(at: index), let ref = page.pageRef else { continue }
            var box = page.bounds(for: .mediaBox)
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size) as CFData
            context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
            context.drawPDFPage(ref)
            for target in targets[index] ?? [] {
                context.addDestination(target.name as CFString, at: target.point)
            }
            for (rect, url, name) in links[index] ?? [] {
                if let url { context.setURL(url as CFURL, for: rect) }
                if let name { context.setDestination(name as CFString, for: rect) }
            }
            drawNumber(index + 1, in: context, box: box, bottomMargin: bottomMargin)
            context.endPDFPage()
        }
        context.closePDF()
        return output as Data
    }

    /// A destination point that can be used as a coordinate. PDFKit reports an unspecified coordinate as
    /// `kPDFDestinationUnspecifiedValue` (the largest finite CGFloat), which would trap in `Int(_:)`; it means
    /// "keep the current value", so it becomes the page's left edge or top.
    static func usablePoint(_ point: CGPoint, in box: CGRect) -> CGPoint {
        func usable(_ value: CGFloat) -> Bool { value.isFinite && abs(value) < 1_000_000 }
        return CGPoint(x: usable(point.x) ? point.x : box.minX, y: usable(point.y) ? point.y : box.maxY)
    }

    private static func drawNumber(_ number: Int, in context: CGContext, box: CGRect, bottomMargin: CGFloat) {
        let text = NSAttributedString(string: "\(number)", attributes: [.font: font, .foregroundColor: colour])
        let line = CTLineCreateWithAttributedString(text)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        // Centred across the page, its x-height centred in the bottom margin.
        let x = box.midX - width / 2
        let y = box.minY + (bottomMargin / 2).rounded() - (font.xHeight / 2)
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

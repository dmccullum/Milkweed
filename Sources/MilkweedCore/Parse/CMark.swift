import cmark_gfm
import cmark_gfm_extensions

typealias CNode = UnsafeMutablePointer<cmark_node>

/// cmark-gfm node types, core and extension, as one enum.
enum CKind {
    case document, blockQuote, list, item, taskItem, codeBlock, htmlBlock, paragraph, heading, thematicBreak
    case footnoteDefinition, table, tableHeader, tableRow, tableCell
    case text, softBreak, lineBreak, code, htmlInline, emphasis, strong, link, image, footnoteReference
    case strikethrough, other
}

/// A cmark-gfm parse: CommonMark with the GFM table, strikethrough, task list and autolink extensions and
/// footnotes. No smart punctuation: text stays as typed.
final class CMarkTree {
    let root: CNode

    init(_ bytes: UnsafeBufferPointer<UInt8>) {
        cmark_gfm_core_extensions_ensure_registered()
        let parser = cmark_parser_new(CMARK_OPT_FOOTNOTES)!
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "tasklist", "autolink"] {
            if let ext = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, ext) }
        }
        if let base = bytes.baseAddress, bytes.count > 0 {
            base.withMemoryRebound(to: CChar.self, capacity: bytes.count) { cmark_parser_feed(parser, $0, bytes.count) }
        }
        root = cmark_parser_finish(parser)
    }

    deinit { cmark_node_free(root) }

    static func kind(_ node: CNode) -> CKind {
        switch cmark_node_get_type(node) {
        case CMARK_NODE_DOCUMENT: return .document
        case CMARK_NODE_BLOCK_QUOTE: return .blockQuote
        case CMARK_NODE_LIST: return .list
        case CMARK_NODE_ITEM: return cmark_node_get_syntax_extension(node) == nil ? .item : .taskItem
        case CMARK_NODE_CODE_BLOCK: return .codeBlock
        case CMARK_NODE_HTML_BLOCK: return .htmlBlock
        case CMARK_NODE_PARAGRAPH: return .paragraph
        case CMARK_NODE_HEADING: return .heading
        case CMARK_NODE_THEMATIC_BREAK: return .thematicBreak
        case CMARK_NODE_FOOTNOTE_DEFINITION: return .footnoteDefinition
        case CMARK_NODE_TEXT: return .text
        case CMARK_NODE_SOFTBREAK: return .softBreak
        case CMARK_NODE_LINEBREAK: return .lineBreak
        case CMARK_NODE_CODE: return .code
        case CMARK_NODE_HTML_INLINE: return .htmlInline
        case CMARK_NODE_EMPH: return .emphasis
        case CMARK_NODE_STRONG: return .strong
        case CMARK_NODE_LINK: return .link
        case CMARK_NODE_IMAGE: return .image
        case CMARK_NODE_FOOTNOTE_REFERENCE: return .footnoteReference
        default:
            guard let name = cmark_node_get_type_string(node) else { return .other }
            switch String(cString: name) {
            case "table": return .table
            case "table_header": return .tableHeader
            case "table_row": return .tableRow
            case "table_cell": return .tableCell
            case "strikethrough": return .strikethrough
            default: return .other
            }
        }
    }

    static func children(_ node: CNode) -> [CNode] {
        var out: [CNode] = []
        var child = cmark_node_first_child(node)
        while let c = child {
            out.append(c)
            child = cmark_node_next(c)
        }
        return out
    }

    static func literal(_ node: CNode) -> UnsafeBufferPointer<UInt8> {
        guard let p = cmark_node_get_literal(node) else { return UnsafeBufferPointer(start: nil, count: 0) }
        return p.withMemoryRebound(to: UInt8.self, capacity: 1) { UnsafeBufferPointer(start: $0, count: strlen(p)) }
    }

    static func string(_ p: UnsafePointer<CChar>?) -> String? {
        guard let p, p.pointee != 0 else { return nil }
        return String(cString: p)
    }

    static func url(_ node: CNode) -> String { string(cmark_node_get_url(node)) ?? "" }
    static func title(_ node: CNode) -> String? { string(cmark_node_get_title(node)) }
    static func fenceInfo(_ node: CNode) -> String? { string(cmark_node_get_fence_info(node)) }

    static func fence(_ node: CNode) -> (length: Int, char: UInt8)? {
        var length: Int32 = 0, offset: Int32 = 0
        var char: CChar = 0
        guard cmark_node_get_fenced(node, &length, &offset, &char) != 0 else { return nil }
        return (Int(length), UInt8(bitPattern: char))
    }

    static func taskChecked(_ node: CNode) -> Bool { cmark_gfm_extensions_get_tasklist_item_checked(node) }

    static func tableAlignments(_ node: CNode) -> [TableAlignment] {
        let count = Int(cmark_gfm_extensions_get_table_columns(node))
        guard let raw = cmark_gfm_extensions_get_table_alignments(node) else { return Array(repeating: .none, count: count) }
        return (0..<count).map {
            switch raw[$0] {
            case UInt8(ascii: "l"): .left
            case UInt8(ascii: "c"): .center
            case UInt8(ascii: "r"): .right
            default: .none
            }
        }
    }
}

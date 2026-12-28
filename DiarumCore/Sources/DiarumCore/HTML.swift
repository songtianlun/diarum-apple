import Foundation

/// A small HTML tree, enough for the fragments diary entries are stored as.
public indirect enum HTMLNode: Equatable, Sendable {
    case element(HTMLElement)
    case text(String)
    case comment(String)

    /// The node as HTML, the way a browser's innerHTML writes it.
    public var html: String {
        switch self {
        case .text(let text): return HTML.escape(text)
        case .comment(let body): return "<!--\(body)-->"
        case .element(let element): return element.html
        }
    }
}

public struct HTMLAttribute: Hashable, Sendable {
    public var name: String
    public var value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

public struct HTMLElement: Equatable, Sendable {
    public var tag: String
    public var attributes: [HTMLAttribute]
    public var children: [HTMLNode]

    public init(_ tag: String, _ attributes: [HTMLAttribute] = [], _ children: [HTMLNode] = []) {
        self.tag = tag
        self.attributes = attributes
        self.children = children
    }

    public subscript(name: String) -> String? {
        attributes.first { $0.name == name }?.value
    }

    public var html: String {
        let open = HTML.openTag(tag, attributes)
        if HTML.voidTags.contains(tag) { return open }
        return open + children.map(\.html).joined() + "</\(tag)>"
    }
}

public enum HTML {
    static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr",
    ]

    public static func openTag(_ tag: String, _ attributes: [HTMLAttribute]) -> String {
        "<" + tag + attributes.map { " \($0.name)=\"\(escapeAttribute($0.value))\"" }.joined() + ">"
    }

    public static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\u{A0}": out += "&nbsp;"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func escapeAttribute(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\u{A0}", with: "&nbsp;")
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}",
        "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "middot": "·", "bull": "•", "copy": "©",
        "reg": "®", "trade": "™", "times": "×", "deg": "°", "euro": "€", "yen": "¥",
    ]

    public static func unescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest.index(after: amp)
            if let semicolon = rest[after...].prefix(12).firstIndex(of: ";"),
               let decoded = decodeEntity(String(rest[after..<semicolon])) {
                out += decoded
                rest = rest[rest.index(after: semicolon)...]
            } else {
                out += "&"
                rest = rest[after...]
            }
        }
        return out + rest
    }

    private static func decodeEntity(_ name: String) -> String? {
        if let named = namedEntities[name] { return named }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let code = digits.first == "x" || digits.first == "X"
            ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
    }

    /// Parses a fragment. It never fails: like a browser, it closes what was
    /// left open and ignores stray end tags.
    public static func parse(_ html: String) -> [HTMLNode] {
        var parser = Parser(html)
        return parser.run()
    }

    private struct Parser {
        // Bytes rather than Characters: markup is ASCII, and an entry can
        // hold megabytes of base64.
        let bytes: [UInt8]
        var position = 0
        var stack: [HTMLElement] = [HTMLElement("")]

        init(_ html: String) { bytes = Array(html.utf8) }

        mutating func run() -> [HTMLNode] {
            while position < bytes.count {
                if bytes[position] == UInt8(ascii: "<"), markup() { continue }
                text()
            }
            while stack.count > 1 { closeTop() }
            return stack[0].children
        }

        func string(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

        func matches(_ literal: String, at index: Int) -> Bool {
            let pattern = Array(literal.utf8)
            return index + pattern.count <= bytes.count && bytes[index..<index + pattern.count].elementsEqual(pattern)
        }

        func find(_ literal: String, from index: Int) -> Int? {
            let pattern = Array(literal.utf8)
            guard index + pattern.count <= bytes.count else { return nil }
            var i = index
            while i + pattern.count <= bytes.count {
                if bytes[i] == pattern[0], bytes[i..<i + pattern.count].elementsEqual(pattern) { return i }
                i += 1
            }
            return nil
        }

        mutating func text() {
            var end = position + 1
            while end < bytes.count, bytes[end] != UInt8(ascii: "<") { end += 1 }
            append(.text(HTML.unescape(string(position..<end))))
            position = end
        }

        mutating func append(_ node: HTMLNode) {
            let top = stack.count - 1
            if case .text(let new) = node, case .text(let old)? = stack[top].children.last {
                stack[top].children[stack[top].children.count - 1] = .text(old + new)
            } else {
                stack[top].children.append(node)
            }
        }

        mutating func closeTop() {
            let element = stack.removeLast()
            append(.element(element))
        }

        static func isNameByte(_ byte: UInt8) -> Bool {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: ":"), UInt8(ascii: "_"):
                return true
            default: return false
            }
        }

        static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }

        /// Consumes a comment or tag at the position; false if "<" is text.
        mutating func markup() -> Bool {
            if matches("<!--", at: position) {
                let end = find("-->", from: position + 4) ?? bytes.count
                append(.comment(string(position + 4..<end)))
                position = min(end + 3, bytes.count)
                return true
            }
            let closing = position + 1 < bytes.count && bytes[position + 1] == UInt8(ascii: "/")
            let nameStart = position + (closing ? 2 : 1)
            var i = nameStart
            while i < bytes.count, Self.isNameByte(bytes[i]) { i += 1 }
            guard i > nameStart else { return false }
            let tag = string(nameStart..<i).lowercased()

            if closing {
                position = (find(">", from: i) ?? bytes.count - 1) + 1
                if let open = stack.lastIndex(where: { $0.tag == tag }), open > 0 {
                    while stack.count > open { closeTop() }
                }
                return true
            }

            var attributes: [HTMLAttribute] = []
            var selfClosing = false
            while i < bytes.count, bytes[i] != UInt8(ascii: ">") {
                if Self.isSpace(bytes[i]) { i += 1; continue }
                if bytes[i] == UInt8(ascii: "/") { selfClosing = true; i += 1; continue }
                selfClosing = false
                let start = i
                while i < bytes.count, !Self.isSpace(bytes[i]), bytes[i] != UInt8(ascii: "="),
                      bytes[i] != UInt8(ascii: ">"), bytes[i] != UInt8(ascii: "/") { i += 1 }
                if i == start { i += 1; continue }
                let name = string(start..<i).lowercased()
                var j = i
                while j < bytes.count, Self.isSpace(bytes[j]) { j += 1 }
                var value = ""
                if j < bytes.count, bytes[j] == UInt8(ascii: "=") {
                    j += 1
                    while j < bytes.count, Self.isSpace(bytes[j]) { j += 1 }
                    if j < bytes.count, bytes[j] == UInt8(ascii: "\"") || bytes[j] == UInt8(ascii: "'") {
                        let quote = bytes[j]
                        let from = j + 1
                        j = from
                        while j < bytes.count, bytes[j] != quote { j += 1 }
                        value = string(from..<j)
                        j = min(j + 1, bytes.count)
                    } else {
                        let from = j
                        while j < bytes.count, !Self.isSpace(bytes[j]), bytes[j] != UInt8(ascii: ">") { j += 1 }
                        value = string(from..<j)
                    }
                    i = j
                }
                if !attributes.contains(where: { $0.name == name }) {
                    attributes.append(HTMLAttribute(name, HTML.unescape(value)))
                }
            }
            position = min(i + 1, bytes.count)
            // A paragraph cannot contain another block: it ends there.
            if Self.closesParagraph.contains(tag), stack.last?.tag == "p" { closeTop() }
            let element = HTMLElement(tag, attributes)
            if HTML.voidTags.contains(tag) || selfClosing {
                append(.element(element))
            } else {
                stack.append(element)
            }
            return true
        }

        static let closesParagraph: Set<String> = [
            "p", "div", "ul", "ol", "pre", "blockquote", "hr", "table", "h1", "h2", "h3", "h4", "h5", "h6",
        ]
    }
}

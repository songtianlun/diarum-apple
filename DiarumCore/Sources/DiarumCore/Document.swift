import Foundation

/// Inline formatting of a stretch of text.
public struct Marks: Hashable, Sendable {
    public var bold = false
    public var italic = false
    public var underline = false
    public var strike = false
    public var code = false
    /// The attributes of a highlight (empty for the default colour).
    public var highlight: [HTMLAttribute]?
    /// The attributes of a link, including its href.
    public var link: [HTMLAttribute]?

    public init() {}

    public var linkURL: String? { link?.first { $0.name == "href" }?.value }

    public static func link(to url: String) -> [HTMLAttribute] {
        [HTMLAttribute("target", "_blank"), HTMLAttribute("rel", "noopener noreferrer nofollow"), HTMLAttribute("href", url)]
    }
}

public struct Run: Hashable, Sendable {
    /// The text; a line break within a paragraph is U+2028.
    public var text: String
    public var marks: Marks

    public init(_ text: String, _ marks: Marks = Marks()) {
        self.text = text
        self.marks = marks
    }
}

/// An image or video, with its attributes kept as they are.
public struct MediaTag: Hashable, Sendable {
    public var isVideo: Bool
    public var attributes: [HTMLAttribute]

    public init(isVideo: Bool, attributes: [HTMLAttribute]) {
        self.isVideo = isVideo
        self.attributes = attributes
    }

    public static func image(src: String, alt: String = "", live: String? = nil) -> MediaTag {
        var attributes = [HTMLAttribute("src", src)]
        if !alt.isEmpty { attributes.append(HTMLAttribute("alt", alt)) }
        if let live { attributes.append(HTMLAttribute("data-live-video", live)) }
        return MediaTag(isVideo: false, attributes: attributes)
    }

    public static func video(src: String, poster: String?) -> MediaTag {
        var attributes = [HTMLAttribute("src", src)]
        if let poster { attributes.append(HTMLAttribute("poster", poster)) }
        attributes += [
            HTMLAttribute("controls", ""), HTMLAttribute("preload", "metadata"), HTMLAttribute("playsinline", ""),
        ]
        return MediaTag(isVideo: true, attributes: attributes)
    }

    public subscript(name: String) -> String? { attributes.first { $0.name == name }?.value }
    public var src: String { self["src"] ?? "" }
    public var poster: String? { self["poster"] }
    public var liveVideo: String? { self["data-live-video"].flatMap { $0.isEmpty ? nil : $0 } }
    /// What to show as a picture: the image itself, or a video's poster.
    public var picture: String? { isVideo ? poster : src }
}

public enum BlockKind: Hashable, Sendable {
    case paragraph
    case heading(Int)
    case bullet(level: Int)
    case ordered(level: Int)
    case task(level: Int, checked: Bool)
    case quote
    case code(language: String)
    case rule
    case media(MediaTag)
    /// HTML the app does not model. It is shown as text and saved verbatim.
    case raw(String)

    public var isText: Bool {
        switch self {
        case .rule, .media, .raw: return false
        default: return true
        }
    }

    public var listLevel: Int? {
        switch self {
        case .bullet(let level), .ordered(let level), .task(let level, _): return level
        default: return nil
        }
    }

    /// Consecutive blocks of one family are written into one element.
    fileprivate var family: String? {
        switch self {
        case .bullet: return "ul"
        case .ordered: return "ol"
        case .task: return "task"
        case .quote: return "blockquote"
        case .code: return "pre"
        default: return nil
        }
    }
}

public struct Block: Hashable, Sendable {
    public var kind: BlockKind
    public var runs: [Run]

    public init(_ kind: BlockKind, _ runs: [Run] = []) {
        self.kind = kind
        self.runs = Block.merged(runs)
    }

    public init(_ kind: BlockKind, text: String) {
        self.init(kind, text.isEmpty ? [] : [Run(text)])
    }

    public var text: String { runs.map(\.text).joined() }

    static func merged(_ runs: [Run]) -> [Run] {
        var out: [Run] = []
        for run in runs where !run.text.isEmpty {
            if let last = out.last, last.marks == run.marks {
                out[out.count - 1].text += run.text
            } else {
                out.append(run)
            }
        }
        return out
    }
}

/// An entry as a flat list of blocks, converted from and to the HTML the web
/// editor (Tiptap) reads and writes.
///
/// Parsing is strict: a top-level element with anything the model cannot
/// express becomes a `.raw` block holding its exact HTML, so editing an entry
/// here never drops formatting made elsewhere.
public struct DiaryDocument: Equatable, Sendable {
    public var blocks: [Block]

    public init(blocks: [Block] = []) { self.blocks = blocks }

    // MARK: Reading

    public init(html: String) {
        var blocks: [Block] = []
        var loose: [HTMLNode] = []

        func flushLoose() {
            defer { loose = [] }
            guard !loose.isEmpty else { return }
            blocks += Self.paragraphs(loose) ?? [Block(.raw(loose.map(\.html).joined()))]
        }

        for node in HTML.parse(html) {
            switch node {
            case .text(let text):
                if !loose.isEmpty || !text.allSatisfy(\.isWhitespace) { loose.append(node) }
            case .comment:
                flushLoose()
                blocks.append(Block(.raw(node.html)))
            case .element(let element):
                if Self.isInline(element.tag) {
                    loose.append(node)
                    continue
                }
                flushLoose()
                let parsed = Self.parse(element)
                // Two adjacent lists would be written back as one.
                if let parsed, let family = parsed.first?.kind.family, family == blocks.last?.kind.family {
                    blocks.append(Block(.raw(element.html)))
                } else {
                    blocks += parsed ?? [Block(.raw(element.html))]
                }
            }
        }
        flushLoose()
        self.blocks = blocks
    }

    private static func isInline(_ tag: String) -> Bool {
        ["strong", "b", "em", "i", "u", "s", "del", "strike", "code", "mark", "a", "span", "br"].contains(tag)
    }

    private static func parse(_ element: HTMLElement) -> [Block]? {
        switch element.tag {
        case "p":
            guard element.attributes.isEmpty else { return nil }
            return paragraphs(element.children)
        case "h1", "h2", "h3", "h4", "h5", "h6":
            guard element.attributes.isEmpty, let runs = inline(element.children) else { return nil }
            return [Block(.heading(Int(element.tag.dropFirst())!), runs)]
        case "ul", "ol":
            return list(element, level: 0)
        case "blockquote":
            guard element.attributes.isEmpty else { return nil }
            var out: [Block] = []
            for child in withoutBlankText(element.children) {
                guard case .element(let p) = child, p.tag == "p", p.attributes.isEmpty,
                      let runs = inline(p.children) else { return nil }
                out.append(Block(.quote, runs))
            }
            return out.isEmpty ? nil : out
        case "pre":
            return code(element)
        case "hr":
            return element.attributes.isEmpty ? [Block(.rule)] : nil
        case "img":
            return element["src"] == nil ? nil : [Block(.media(MediaTag(isVideo: false, attributes: element.attributes)))]
        case "video":
            return media(element).map { [Block(.media($0))] }
        default:
            return nil
        }
    }

    private static func media(_ element: HTMLElement) -> MediaTag? {
        if element.tag == "video" {
            guard element["src"] != nil, withoutBlankText(element.children).isEmpty else { return nil }
            return MediaTag(isVideo: true, attributes: element.attributes)
        }
        guard element.tag == "img", element["src"] != nil else { return nil }
        return MediaTag(isVideo: false, attributes: element.attributes)
    }

    /// A paragraph's content. Images inside it become blocks of their own,
    /// as they do when the web editor opens such an entry.
    private static func paragraphs(_ nodes: [HTMLNode]) -> [Block]? {
        var out: [Block] = []
        var pending: [HTMLNode] = []
        var sawMedia = false
        func flush() -> Bool {
            defer { pending = [] }
            guard let runs = inline(pending) else { return false }
            let block = Block(.paragraph, runs)
            if !sawMedia || !block.text.allSatisfy(\.isWhitespace) { out.append(block) }
            return true
        }
        for node in nodes {
            if case .element(let element) = node, let tag = media(element) {
                sawMedia = true
                guard flush() else { return nil }
                out.append(Block(.media(tag)))
            } else {
                pending.append(node)
            }
        }
        guard !pending.isEmpty || !sawMedia else { return out }
        return flush() ? out : nil
    }

    private static func code(_ element: HTMLElement) -> [Block]? {
        guard element.attributes.isEmpty, element.children.count == 1,
              case .element(let code) = element.children[0], code.tag == "code" else { return nil }
        var language = ""
        for attribute in code.attributes {
            guard attribute.name == "class", attribute.value.hasPrefix("language-"),
                  !attribute.value.contains(" ") else { return nil }
            language = String(attribute.value.dropFirst("language-".count))
        }
        var text = ""
        for child in code.children {
            guard case .text(let part) = child else { return nil }
            text += part
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { Block(.code(language: language), text: String($0)) }
    }

    private static func list(_ list: HTMLElement, level: Int) -> [Block]? {
        let isTask = list.tag == "ul" && list["data-type"] == "taskList"
        if isTask {
            guard list.attributes.count == 1 else { return nil }
        } else {
            guard list.attributes.allSatisfy({ list.tag == "ol" && $0 == HTMLAttribute("start", "1") }) else { return nil }
        }
        var out: [Block] = []
        for child in withoutBlankText(list.children) {
            guard case .element(let item) = child, item.tag == "li" else { return nil }
            var kind: BlockKind = list.tag == "ol" ? .ordered(level: level) : .bullet(level: level)
            var content = withoutBlankText(item.children)
            if isTask {
                guard item.attributes.allSatisfy({ ["data-checked", "data-type"].contains($0.name) }),
                      content.count == 2,
                      case .element(let label) = content[0], label.tag == "label",
                      case .element(let body) = content[1], body.tag == "div", body.attributes.isEmpty else { return nil }
                kind = .task(level: level, checked: item["data-checked"] == "true")
                content = withoutBlankText(body.children)
            } else if !item.attributes.isEmpty {
                return nil
            }

            // One paragraph (or bare text), then nested lists.
            var text: [HTMLNode] = []
            var rest = content[...]
            if case .element(let p)? = rest.first, p.tag == "p" {
                guard p.attributes.isEmpty else { return nil }
                text = p.children
                rest = rest.dropFirst()
            } else {
                while let node = rest.first {
                    if case .element(let element) = node, !isInline(element.tag) { break }
                    text.append(node)
                    rest = rest.dropFirst()
                }
            }
            guard let runs = inline(text) else { return nil }
            out.append(Block(kind, runs))
            for node in rest {
                guard case .element(let nested) = node, nested.tag == "ul" || nested.tag == "ol",
                      let blocks = Self.list(nested, level: level + 1) else { return nil }
                // As at the top level: adjacent nested lists would merge.
                if let last = out.last, last.kind.listLevel == level + 1, last.kind.family == blocks.first?.kind.family { return nil }
                out += blocks
            }
        }
        return out.isEmpty ? nil : out
    }

    private static func withoutBlankText(_ nodes: [HTMLNode]) -> [HTMLNode] {
        nodes.filter {
            if case .text(let text) = $0 { return !text.allSatisfy { $0.isWhitespace && $0 != "\u{A0}" } }
            return true
        }
    }

    private static func inline(_ nodes: [HTMLNode], _ marks: Marks = Marks()) -> [Run]? {
        var runs: [Run] = []
        for node in nodes {
            switch node {
            case .comment:
                return nil
            case .text(let text):
                // Line ends in the source are only spacing in HTML.
                runs.append(Run(text.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " "), marks))
            case .element(let element):
                var inner = marks
                switch element.tag {
                case "strong", "b": inner.bold = true
                case "em", "i": inner.italic = true
                case "u": inner.underline = true
                case "s", "del", "strike": inner.strike = true
                case "code": inner.code = true
                case "span": break
                case "mark":
                    guard element.attributes.allSatisfy({ ["data-color", "style"].contains($0.name) }) else { return nil }
                    inner.highlight = element.attributes
                case "a":
                    guard element["href"] != nil,
                          element.attributes.allSatisfy({ ["href", "target", "rel", "class"].contains($0.name) }) else { return nil }
                    inner.link = element.attributes
                case "br":
                    runs.append(Run("\u{2028}", marks))
                    continue
                default:
                    return nil
                }
                if element.tag != "mark", element.tag != "a", !element.attributes.isEmpty { return nil }
                guard let nested = inline(element.children, inner) else { return nil }
                runs += nested
            }
        }
        return runs
    }

    // MARK: Writing

    public var html: String {
        var out = ""
        var index = 0
        while index < blocks.count {
            let block = blocks[index]
            var end = index + 1
            if block.kind.listLevel != nil {
                while end < blocks.count, blocks[end].kind.listLevel != nil { end += 1 }
                var position = index
                while position < end { out += Self.writeList(blocks, &position, end, level: 0) }
            } else if case .quote = block.kind {
                while end < blocks.count, case .quote = blocks[end].kind { end += 1 }
                out += "<blockquote>" + blocks[index..<end].map { "<p>\(Self.write($0.runs))</p>" }.joined() + "</blockquote>"
            } else if case .code(let language) = block.kind {
                while end < blocks.count, blocks[end].kind == block.kind { end += 1 }
                let attributes = language.isEmpty ? [] : [HTMLAttribute("class", "language-\(language)")]
                out += "<pre>" + HTML.openTag("code", attributes)
                    + HTML.escape(blocks[index..<end].map(\.text).joined(separator: "\n")) + "</code></pre>"
            } else {
                out += Self.write(block)
            }
            index = end
        }
        return out
    }

    private static func write(_ block: Block) -> String {
        switch block.kind {
        case .heading(let level): return "<h\(level)>\(write(block.runs))</h\(level)>"
        case .rule: return "<hr>"
        case .raw(let html): return html
        case .media(let tag): return HTML.openTag(tag.isVideo ? "video" : "img", tag.attributes) + (tag.isVideo ? "</video>" : "")
        default: return "<p>\(write(block.runs))</p>"
        }
    }

    /// Writes one list from `position`, advancing past it and its nested lists.
    private static func writeList(_ blocks: [Block], _ position: inout Int, _ end: Int, level: Int) -> String {
        let family = blocks[position].kind.family
        var out = ["ol": "<ol>", "task": "<ul data-type=\"taskList\">"][family] ?? "<ul>"
        while position < end, let itemLevel = blocks[position].kind.listLevel, itemLevel >= level,
              itemLevel > level || blocks[position].kind.family == family {
            let block = blocks[position]
            position += 1
            var body = "<p>\(write(block.runs))</p>"
            while position < end, let next = blocks[position].kind.listLevel, next > level {
                body += writeList(blocks, &position, end, level: next)
            }
            if case .task(_, let checked) = block.kind {
                out += "<li data-checked=\"\(checked)\" data-type=\"taskItem\"><label><input type=\"checkbox\""
                    + (checked ? " checked=\"checked\"" : "") + "><span></span></label><div>\(body)</div></li>"
            } else {
                out += "<li>\(body)</li>"
            }
        }
        return out + (family == "ol" ? "</ol>" : "</ul>")
    }

    /// Marks in the order the web editor nests them, outermost first.
    private static func tags(_ marks: Marks) -> [HTMLElement] {
        var tags: [HTMLElement] = []
        if let link = marks.link { tags.append(HTMLElement("a", link)) }
        if marks.bold { tags.append(HTMLElement("strong")) }
        if marks.code { tags.append(HTMLElement("code")) }
        if marks.italic { tags.append(HTMLElement("em")) }
        if marks.strike { tags.append(HTMLElement("s")) }
        if marks.underline { tags.append(HTMLElement("u")) }
        if let highlight = marks.highlight { tags.append(HTMLElement("mark", highlight)) }
        return tags
    }

    private static func write(_ runs: [Run]) -> String {
        var out = ""
        var open: [HTMLElement] = []
        for run in runs {
            let wanted = tags(run.marks)
            let shared = zip(open, wanted).prefix { $0 == $1 }.count
            for tag in open[shared...].reversed() { out += "</\(tag.tag)>" }
            for tag in wanted[shared...] { out += HTML.openTag(tag.tag, tag.attributes) }
            open = wanted
            out += HTML.escape(run.text).replacingOccurrences(of: "\u{2028}", with: "<br>")
        }
        for tag in open.reversed() { out += "</\(tag.tag)>" }
        return out
    }

    // MARK: Derived

    /// The entry's pictures and videos, in order.
    public var media: [MediaTag] {
        blocks.flatMap { block -> [MediaTag] in
            switch block.kind {
            case .media(let tag): return [tag]
            case .raw(let html): return Self.mediaTags(in: HTML.parse(html))
            default: return []
            }
        }
    }

    private static func mediaTags(in nodes: [HTMLNode]) -> [MediaTag] {
        nodes.flatMap { node -> [MediaTag] in
            guard case .element(let element) = node else { return [] }
            return media(element).map { [$0] } ?? mediaTags(in: element.children)
        }
    }

    /// The readable text, one line per block.
    public var plainText: String {
        blocks.compactMap { block -> String? in
            switch block.kind {
            case .rule, .media: return nil
            case .raw(let html): return Self.rawText(html)
            default: return block.text.replacingOccurrences(of: "\u{2028}", with: "\n")
            }
        }
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }

    /// The text within a piece of HTML, for showing raw blocks.
    public static func rawText(_ html: String) -> String {
        func text(_ nodes: [HTMLNode]) -> String {
            nodes.map { node -> String in
                switch node {
                case .text(let text): return text
                case .comment: return ""
                case .element(let element):
                    let inner = text(element.children)
                    return isInline(element.tag) ? (element.tag == "br" ? "\n" : inner) : inner + "\n"
                }
            }.joined()
        }
        return text(HTML.parse(html)).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Whether there is nothing worth keeping, by the web app's rule: no text
    /// and no media (a lone divider does not count).
    public var isBlank: Bool { plainText.isEmpty && media.isEmpty }

    /// Words, counting every CJK character as one, as the server does.
    public static func wordCount(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
                count += 1
                inWord = false
            default:
                if scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "'" || scalar == "’" {
                    if !inWord { count += 1 }
                    inWord = true
                } else {
                    inWord = false
                }
            }
        }
        return count
    }
}

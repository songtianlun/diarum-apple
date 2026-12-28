import DiarumCore
import UIKit

/// The text storage is the entry's blocks, one paragraph each, every one
/// ending in "\n". Two attributes hold what the text means; fonts, colours
/// and indents are derived from them:
/// - `.blockKind` on the whole paragraph; its "\n" decides,
/// - `.marks` on each run.
extension NSAttributedString.Key {
    static let blockKind = NSAttributedString.Key("diarum.kind")
    static let marks = NSAttributedString.Key("diarum.marks")
    /// The number shown before an item of an ordered list.
    static let ordinal = NSAttributedString.Key("diarum.ordinal")
}

/// Boxes a Swift value as an attribute, equal when the values are.
final class Box<Value: Hashable>: NSObject {
    let value: Value
    init(_ value: Value) { self.value = value }
    override func isEqual(_ object: Any?) -> Bool { (object as? Box<Value>)?.value == value }
    override var hash: Int { value.hashValue }
}

enum RichText {
    static let indent: CGFloat = 26

    static func kind(_ attributes: [NSAttributedString.Key: Any]) -> BlockKind {
        (attributes[.blockKind] as? Box<BlockKind>)?.value ?? .paragraph
    }

    static func marks(_ attributes: [NSAttributedString.Key: Any]) -> Marks {
        (attributes[.marks] as? Box<Marks>)?.value ?? Marks()
    }

    // MARK: Looks

    static func font(_ kind: BlockKind, _ marks: Marks = Marks()) -> UIFont {
        let base: UIFont
        switch kind {
        case .heading(1): base = scaled(26, .bold, .title1)
        case .heading(2): base = scaled(22, .bold, .title2)
        case .heading: base = scaled(19, .semibold, .title3)
        case .code: return UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 14, weight: .regular))
        default: base = scaled(17, .regular, .body)
        }
        if marks.code { return .monospacedSystemFont(ofSize: base.pointSize * 0.88, weight: marks.bold ? .bold : .regular) }
        var traits = base.fontDescriptor.symbolicTraits
        if marks.bold { traits.insert(.traitBold) }
        if marks.italic { traits.insert(.traitItalic) }
        return base.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: 0) } ?? base
    }

    private static func scaled(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight))
    }

    private static func paragraphStyle(_ kind: BlockKind) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.28
        style.paragraphSpacing = 8
        switch kind {
        case .heading:
            style.lineHeightMultiple = 1.15
            style.paragraphSpacingBefore = 10
        case .bullet, .ordered, .task:
            style.firstLineHeadIndent = indent * CGFloat((kind.listLevel ?? 0) + 1)
            style.headIndent = style.firstLineHeadIndent
            style.paragraphSpacing = 4
        case .quote:
            style.firstLineHeadIndent = 18
            style.headIndent = 18
            style.paragraphSpacing = 2
        case .code:
            style.firstLineHeadIndent = 12
            style.headIndent = 12
            style.tailIndent = -12
            style.lineHeightMultiple = 1.2
            style.paragraphSpacing = 0
        case .media, .raw, .rule:
            style.lineHeightMultiple = 1
            style.paragraphSpacingBefore = 6
        case .paragraph: break
        }
        return style
    }

    static func attributes(_ kind: BlockKind, _ marks: Marks = Marks(), ordinal: Int? = nil) -> [NSAttributedString.Key: Any] {
        var marks = marks
        if case .code = kind { marks = Marks() }
        var out: [NSAttributedString.Key: Any] = [
            .blockKind: Box(kind), .marks: Box(marks),
            .font: font(kind, marks), .foregroundColor: UIColor.ink, .paragraphStyle: paragraphStyle(kind),
        ]
        if let ordinal { out[.ordinal] = ordinal }
        switch kind {
        case .quote: out[.foregroundColor] = UIColor.faded
        case .task(_, checked: true):
            out[.foregroundColor] = UIColor.faded
            out[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        default: break
        }
        if marks.underline { out[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if marks.strike { out[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if marks.code { out[.backgroundColor] = UIColor.wash }
        if let highlight = marks.highlight {
            out[.backgroundColor] = color(highlight.first { $0.name == "data-color" }?.value) ?? UIColor.systemYellow.withAlphaComponent(0.35)
        }
        // Not .link: UITextView would restyle it and open it on every tap.
        if marks.link != nil {
            out[.foregroundColor] = UIColor.accent
            out[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        return out
    }

    private static func color(_ css: String?) -> UIColor? {
        guard var hex = css, hex.hasPrefix("#") else { return nil }
        hex.removeFirst()
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return UIColor(red: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 0.5)
    }

    // MARK: Converting

    static func attributed(_ block: Block, attachment: (BlockKind) -> NSTextAttachment) -> NSAttributedString {
        let out = NSMutableAttributedString()
        if block.kind.isText {
            for run in block.runs { out.append(NSAttributedString(string: run.text, attributes: attributes(block.kind, run.marks))) }
        } else {
            out.append(NSAttributedString(attachment: attachment(block.kind)))
            out.addAttributes(attributes(block.kind), range: NSRange(location: 0, length: out.length))
        }
        out.append(NSAttributedString(string: "\n", attributes: attributes(block.kind)))
        return out
    }

    static func attributed(_ document: DiaryDocument, attachment: (BlockKind) -> NSTextAttachment) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var blocks = document.blocks
        // There is always somewhere to type.
        if blocks.last?.kind.isText != true { blocks.append(Block(.paragraph)) }
        for block in blocks { out.append(attributed(block, attachment: attachment)) }
        return out
    }

    static func document(_ text: NSAttributedString) -> DiaryDocument {
        var blocks: [Block] = []
        forEachParagraph(text) { range, kind in
            guard kind.isText else {
                blocks.append(Block(kind))
                return
            }
            var runs: [Run] = []
            let content = NSRange(location: range.location, length: range.length - 1)
            text.enumerateAttributes(in: content) { attributes, range, _ in
                // An attachment within text is not ours (say, a pasted sticker).
                let part = (text.string as NSString).substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
                runs.append(Run(part, marks(attributes)))
            }
            blocks.append(Block(kind, runs))
        }
        // The empty line kept for typing is not part of the entry.
        if blocks.count > 1, blocks.last == Block(.paragraph), !blocks[blocks.count - 2].kind.isText { blocks.removeLast() }
        return DiaryDocument(blocks: blocks)
    }

    /// Calls `body` with every paragraph (including its "\n") and its kind.
    static func forEachParagraph(_ text: NSAttributedString, in range: NSRange? = nil, _ body: (NSRange, BlockKind) -> Void) {
        let string = text.string as NSString
        guard string.length > 0 else { return }
        var location = range.map { string.paragraphRange(for: $0).location } ?? 0
        let end = range.map { NSMaxRange(string.paragraphRange(for: $0)) } ?? string.length
        while location < end {
            let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
            guard paragraph.length > 0 else { return }
            body(paragraph, kind(text.attributes(at: NSMaxRange(paragraph) - 1, effectiveRange: nil)))
            location = NSMaxRange(paragraph)
        }
    }
}

/// Draws what stands beside or behind a paragraph's text: bullets, numbers,
/// checkboxes, the bar of a quote and the background of code.
final class BlockFragment: NSTextLayoutFragment {
    private var attributes: [NSAttributedString.Key: Any] {
        guard let text = (textElement as? NSTextParagraph)?.attributedString, text.length > 0 else { return [:] }
        return text.attributes(at: text.length - 1, effectiveRange: nil)
    }

    private var containerWidth: CGFloat { textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width }

    override var renderingSurfaceBounds: CGRect {
        let bounds = super.renderingSurfaceBounds
        switch RichText.kind(attributes) {
        case .bullet, .ordered, .task, .quote, .code:
            return bounds.union(CGRect(x: -layoutFragmentFrame.minX, y: 0, width: containerWidth, height: layoutFragmentFrame.height))
        default: return bounds
        }
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        let attributes = attributes
        let kind = RichText.kind(attributes)
        // The paragraph's left edge, whatever its indent.
        let left = point.x - layoutFragmentFrame.minX
        let frame = CGRect(x: left, y: point.y, width: containerWidth, height: layoutFragmentFrame.height)
        UIGraphicsPushContext(context)
        switch kind {
        case .code:
            UIColor.wash.setFill()
            context.fill(frame)
        case .quote:
            UIColor.accent.withAlphaComponent(0.5).setFill()
            UIBezierPath(roundedRect: CGRect(x: frame.minX + 2, y: frame.minY, width: 3, height: frame.height), cornerRadius: 1.5).fill()
        case .bullet, .ordered, .task:
            drawMarker(kind, attributes, frame)
        default: break
        }
        UIGraphicsPopContext()
        super.draw(at: point, in: context)
    }

    private func drawMarker(_ kind: BlockKind, _ attributes: [NSAttributedString.Key: Any], _ frame: CGRect) {
        guard let line = textLineFragments.first else { return }
        let level = kind.listLevel ?? 0
        let slot = CGRect(x: frame.minX + RichText.indent * CGFloat(level), y: frame.minY + line.typographicBounds.minY,
                          width: RichText.indent, height: line.typographicBounds.height)
        let font = RichText.font(.paragraph)
        // Centred on the letters rather than on the taller line.
        let middle = frame.minY + line.typographicBounds.minY + line.glyphOrigin.y - font.xHeight * 0.65
        switch kind {
        case .bullet:
            let size: CGFloat = 5.5
            let dot = UIBezierPath(ovalIn: CGRect(x: slot.midX - size / 2 - 2, y: middle - size / 2, width: size, height: size))
            UIColor.accent.set()
            if level % 2 == 0 { dot.fill() } else { dot.lineWidth = 1.2; dot.stroke() }
        case .ordered:
            let number = NSAttributedString(string: "\(attributes[.ordinal] as? Int ?? 1).", attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: font.pointSize * 0.94, weight: .medium), .foregroundColor: UIColor.accent,
            ])
            let size = number.size()
            number.draw(at: CGPoint(x: max(slot.maxX - size.width - 6, slot.minX - 4), y: middle - size.height / 2))
        case .task(_, let checked):
            let configuration = UIImage.SymbolConfiguration(pointSize: font.pointSize * 1.05, weight: .regular)
            let image = UIImage(systemName: checked ? "checkmark.circle.fill" : "circle", withConfiguration: configuration)?
                .withTintColor(checked ? .accent : .faded, renderingMode: .alwaysOriginal)
            if let image {
                image.draw(at: CGPoint(x: slot.minX, y: middle - image.size.height / 2))
            }
        default: break
        }
    }
}

/// A block that is not text: a photo or video, a divider, or HTML the app
/// only shows.
final class BlockAttachment: NSTextAttachment {
    let kind: BlockKind
    /// The decoded picture, once loaded.
    var picture: UIImage?
    var failed = false
    /// Width over height of pictures seen before, to reserve the right space.
    @MainActor static var ratios: [String: CGFloat] = [:]

    init(_ kind: BlockKind) {
        self.kind = kind
        super.init(data: nil, ofType: nil)
    }

    required init?(coder: NSCoder) { nil }

    private var rawText: String {
        guard case .raw(let html) = kind else { return "" }
        return DiaryDocument.rawText(html)
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: NSTextLocation, textContainer: NSTextContainer?,
                                   proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        let width = max((textContainer?.size.width ?? proposedLineFragment.width) - 2 * (textContainer?.lineFragmentPadding ?? 0), 1)
        switch kind {
        case .media(let tag):
            let known = MainActor.assumeIsolated { Self.ratios[tag.picture ?? ""] }
            let ratio = picture.map { $0.size.width / max($0.size.height, 1) } ?? known ?? 4 / 3
            // Tall pictures are limited in height, small ones not enlarged much.
            let height = min(width / max(ratio, 0.1), width * 1.25)
            return CGRect(x: 0, y: 0, width: width, height: height)
        case .rule: return CGRect(x: 0, y: 0, width: width, height: 28)
        default:
            let text = rawText
            guard !text.isEmpty else { return CGRect(x: 0, y: 0, width: width, height: 1) }
            let size = rawString(text).boundingRect(with: CGSize(width: width - 28, height: .greatestFiniteMagnitude),
                                                    options: .usesLineFragmentOrigin, context: nil)
            return CGRect(x: 0, y: 0, width: width, height: ceil(size.height) + 24)
        }
    }

    private func rawString(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: UIFont.preferredFont(forTextStyle: .subheadline), .foregroundColor: UIColor.faded])
    }

    override func image(for bounds: CGRect, attributes: [NSAttributedString.Key: Any], location: NSTextLocation, textContainer: NSTextContainer?) -> UIImage? {
        guard bounds.width > 1, bounds.height > 1 else { return UIImage() }
        return UIGraphicsImageRenderer(size: bounds.size).image { _ in
            let frame = CGRect(origin: .zero, size: bounds.size)
            switch kind {
            case .rule:
                UIColor.faded.withAlphaComponent(0.5).setFill()
                for offset in [-14, 0, 14] as [CGFloat] {
                    UIBezierPath(ovalIn: CGRect(x: frame.midX + offset - 2, y: frame.midY - 2, width: 4, height: 4)).fill()
                }
            case .media(let tag): draw(tag, in: frame)
            default:
                UIColor.wash.setFill()
                UIBezierPath(roundedRect: frame, cornerRadius: 12).fill()
                rawString(rawText).draw(with: frame.insetBy(dx: 14, dy: 12), options: .usesLineFragmentOrigin, context: nil)
            }
        }
    }

    private func draw(_ tag: MediaTag, in frame: CGRect) {
        let shape = UIBezierPath(roundedRect: frame, cornerRadius: 14)
        UIColor.wash.setFill()
        shape.fill()
        shape.addClip()
        if let picture {
            let scale = max(frame.width / picture.size.width, frame.height / picture.size.height)
            let size = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
            picture.draw(in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height))
        }
        func symbol(_ name: String, _ size: CGFloat, _ color: UIColor, at center: CGPoint) {
            guard let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium))?
                .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
            image.draw(at: CGPoint(x: center.x - image.size.width / 2, y: center.y - image.size.height / 2))
        }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if tag.isVideo {
            UIColor.black.withAlphaComponent(0.45).setFill()
            UIBezierPath(ovalIn: CGRect(x: center.x - 28, y: center.y - 28, width: 56, height: 56)).fill()
            symbol("play.fill", 22, .white, at: CGPoint(x: center.x + 2, y: center.y))
        } else if picture == nil {
            symbol(failed ? "icloud.slash" : "photo", 26, .faded.withAlphaComponent(0.6), at: center)
        } else if tag.liveVideo != nil {
            symbol("livephoto", 17, .white, at: CGPoint(x: 22, y: 22))
        }
    }
}

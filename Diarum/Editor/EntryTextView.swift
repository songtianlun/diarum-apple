import DiarumCore
import UIKit

/// The text view an entry is written in. It keeps the paragraph structure of
/// `RichText` intact while the system does the actual text editing, so
/// dictation, input methods, autocorrection and undo work as anywhere.
final class EntryTextView: UITextView, UITextViewDelegate, UIGestureRecognizerDelegate {
    /// The text changed through editing.
    var onEdit: () -> Void = {}
    /// The cursor or formatting changed.
    var onSelection: () -> Void = {}
    var onFocus: (Bool) -> Void = { _ in }
    var onOpenMedia: (MediaTag) -> Void = { _ in }
    var onOpenLink: (URL) -> Void = { _ in }
    /// Loads a picture for a tag, at most this many pixels large.
    var loadPicture: (MediaTag, Int) async -> UIImage? = { _, _ in nil }

    private let markers = MarkerView()
    private var isFixing = false
    /// Formatting chosen for the next typed text, until the cursor moves.
    private var typingMarks: Marks?
    private var headerHeight: CGFloat = 0

    private let placeholder: UILabel = {
        let label = UILabel()
        label.text = String(localized: "写点什么吧…")
        label.textColor = .faded.withAlphaComponent(0.6)
        label.font = RichText.font(.paragraph)
        label.adjustsFontForContentSizeCategory = true
        return label
    }()

    /// Shown above the text, scrolling with it.
    var header: UIView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let header { addSubview(header) }
            setNeedsLayout()
        }
    }

    static func make() -> EntryTextView {
        let view = EntryTextView(usingTextLayoutManager: true)
        view.configure()
        return view
    }

    private func configure() {
        delegate = self
        backgroundColor = .clear
        tintColor = .accent
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        textContainer.lineFragmentPadding = 0
        textContainerInset = UIEdgeInsets(top: 0, left: 20, bottom: 80, right: 20)
        textDragInteraction?.isEnabled = false
        accessibilityIdentifier = "entry-text"
        addSubview(placeholder)
        insertSubview(markers, at: 0)
        let tap = UITapGestureRecognizer(target: self, action: #selector(didTap))
        tap.delegate = self
        addGestureRecognizer(tap)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: EntryTextView, _) in view.restyle() }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: EntryTextView, _) in view.redrawAttachments() }
    }

    // MARK: Content

    var document: DiaryDocument {
        get { RichText.document(textStorage) }
        set {
            isFixing = true
            textStorage.setAttributedString(RichText.attributed(newValue, attachment: BlockAttachment.init))
            isFixing = false
            undoManager?.removeAllActions()
            renumber()
            updateTypingAttributes()
            updatePlaceholder()
            loadPictures()
            textChanged()
        }
    }

    private var string: NSString { textStorage.string as NSString }

    private func paragraph(at location: Int) -> NSRange {
        string.paragraphRange(for: NSRange(location: min(location, max(string.length - 1, 0)), length: 0))
    }

    private func kind(of paragraph: NSRange) -> BlockKind {
        guard paragraph.length > 0 else { return .paragraph }
        return RichText.kind(textStorage.attributes(at: NSMaxRange(paragraph) - 1, effectiveRange: nil))
    }

    /// The paragraphs the selection touches, with their kinds.
    private var selectedParagraphs: [(NSRange, BlockKind)] {
        var out: [(NSRange, BlockKind)] = []
        let last = max(string.length - 1, 0)
        let range = NSRange(location: min(selectedRange.location, last), length: min(selectedRange.length, last - min(selectedRange.location, last)))
        RichText.forEachParagraph(textStorage, in: range) { out.append(($0, $1)) }
        return out
    }

    // MARK: Pictures

    private func attachments(_ body: (BlockAttachment, NSRange) -> Void) {
        textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
            if let attachment = value as? BlockAttachment { body(attachment, range) }
        }
    }

    private func loadPictures() {
        let pixels = Int(max(bounds.width, 390) * (window?.screen.scale ?? 3))
        attachments { attachment, _ in
            guard case .media(let tag) = attachment.kind, attachment.picture == nil else { return }
            Task { [weak self] in
                let image = await self?.loadPicture(tag, pixels)
                attachment.picture = image
                attachment.failed = image == nil
                if let image, let src = tag.picture { BlockAttachment.ratios[src] = image.size.width / max(image.size.height, 1) }
                self?.redraw(attachment)
            }
        }
    }

    private func redraw(_ target: BlockAttachment) {
        attachments { attachment, range in
            guard attachment === target else { return }
            isFixing = true
            textStorage.edited(.editedAttributes, range: range, changeInLength: 0)
            isFixing = false
            textChanged()
        }
    }

    private func redrawAttachments() { attachments { attachment, _ in redraw(attachment) } }

    // MARK: Keeping the structure

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // The last "\n" ends the last paragraph and must stay.
        if range.length > 0, NSMaxRange(range) >= string.length, !text.hasSuffix("\n") {
            let kept = NSRange(location: range.location, length: string.length - 1 - range.location)
            if kept.length > 0 || !text.isEmpty, let target = textRange(kept) { replace(target, withText: text) }
            return false
        }
        guard text == "\n", range.length == 0, markedTextRange == nil else { return true }

        let paragraph = paragraph(at: range.location), kind = kind(of: paragraph)
        switch kind {
        case .bullet, .ordered, .task, .quote, .code:
            // Return on an empty item leaves the list.
            if paragraph.length == 1 {
                outdent(paragraph, kind)
                return false
            }
        default: break
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        textChanged()
        // While an input method composes, changing anything would end that.
        guard markedTextRange == nil, !isFixing else { return updatePlaceholder() }
        fixParagraphs()
        applyShortcut()
        renumber()
        updateTypingAttributes()
        updatePlaceholder()
        onEdit()
    }

    /// Gives every paragraph the look of its kind again after an edit joined,
    /// split or added some.
    private func fixParagraphs() {
        isFixing = true
        defer { isFixing = false }
        if string.length == 0 || string.character(at: string.length - 1) != 10 {
            let selection = selectedRange
            textStorage.append(NSAttributedString(string: "\n", attributes: RichText.attributes(.paragraph)))
            selectedRange = selection
        }
        let cursor = selectedRange.location
        var changes: [(NSRange, BlockKind)] = []
        var splits: [Int] = []
        RichText.forEachParagraph(textStorage) { range, kind in
            let content = NSRange(location: range.location, length: range.length - 1)
            var first: BlockKind?, attachment = false, uniform = true
            textStorage.enumerateAttributes(in: range) { attributes, part, _ in
                let partKind = RichText.kind(attributes)
                if first == nil { first = partKind }
                if partKind != kind { uniform = false }
                if attributes[.attachment] is BlockAttachment { attachment = true }
                if part.location == range.location, attributes[.blockKind] == nil { uniform = false }
            }
            if attachment, content.length > 1 {
                // Text and a photo joined into one paragraph: split them again.
                for index in content.location..<NSMaxRange(content) where textStorage.attribute(.attachment, at: index, effectiveRange: nil) is BlockAttachment {
                    if index > content.location { splits.append(index) }
                    if index + 1 < NSMaxRange(content) { splits.append(index + 1) }
                }
            } else if !kind.isText, !attachment {
                // The photo was removed; what is left is ordinary text.
                changes.append((range, .paragraph))
            } else if case .heading = kind, content.length == 0, range.location == cursor, range.location > 0,
                      self.kind(of: paragraph(at: range.location - 1)) == kind {
                // Return after a heading starts ordinary text.
                changes.append((range, .paragraph))
            } else if case .task(let level, true) = kind, content.length == 0, range.location == cursor, range.location > 0,
                      case .task(_, true) = self.kind(of: paragraph(at: range.location - 1)) {
                changes.append((range, .task(level: level, checked: false)))
            } else if !uniform {
                // Joined paragraphs take the kind of the first one.
                let joined = first.map { $0.isText || attachment ? $0 : .paragraph } ?? kind
                changes.append((range, attachment ? kind : joined))
            }
        }
        for (range, kind) in changes { style(range, kind) }
        guard !splits.isEmpty else { return }
        var selection = selectedRange
        for index in splits.reversed() {
            let before = index > 0 ? RichText.kind(textStorage.attributes(at: index - 1, effectiveRange: nil)) : .paragraph
            textStorage.insert(NSAttributedString(string: "\n", attributes: RichText.attributes(before)), at: index)
            if selection.location >= index { selection.location += 1 }
        }
        RichText.forEachParagraph(textStorage) { range, kind in
            let holdsAttachment = textStorage.attribute(.attachment, at: range.location, effectiveRange: nil) is BlockAttachment
            if !holdsAttachment, !kind.isText { style(range, .paragraph) }
        }
        selectedRange = selection
    }

    /// Applies a kind to a paragraph, keeping its runs' marks.
    private func style(_ range: NSRange, _ kind: BlockKind) {
        var parts: [(NSRange, Marks, Any?)] = []
        textStorage.enumerateAttributes(in: range) { attributes, part, _ in
            parts.append((part, RichText.marks(attributes), attributes[.attachment]))
        }
        for (part, marks, attachment) in parts {
            var attributes = RichText.attributes(kind, marks)
            if let attachment { attributes[.attachment] = attachment }
            textStorage.setAttributes(attributes, range: part)
        }
    }

    private func restyle() {
        isFixing = true
        var all: [(NSRange, BlockKind)] = []
        RichText.forEachParagraph(textStorage) { all.append(($0, $1)) }
        for (range, kind) in all { style(range, kind) }
        isFixing = false
        renumber()
        updateTypingAttributes()
        placeholder.font = RichText.font(.paragraph)
        textChanged()
    }

    private func renumber() {
        var counters: [Int: Int] = [:]
        var wrong: [(NSRange, Int)] = []
        RichText.forEachParagraph(textStorage) { range, kind in
            guard let level = kind.listLevel else {
                counters = [:]
                return
            }
            counters = counters.filter { $0.key <= level }
            guard case .ordered = kind else {
                counters[level] = nil
                return
            }
            let number = (counters[level] ?? 0) + 1
            counters[level] = number
            if textStorage.attribute(.ordinal, at: NSMaxRange(range) - 1, effectiveRange: nil) as? Int != number { wrong.append((range, number)) }
        }
        isFixing = true
        for (range, number) in wrong { textStorage.addAttribute(.ordinal, value: number, range: range) }
        isFixing = false
    }

    /// "- ", "1. ", "[] ", "# " and "> " at the start of a line format it.
    private func applyShortcut() {
        let cursor = selectedRange.location
        guard selectedRange.length == 0, cursor > 0, undoManager?.isUndoing != true, undoManager?.isRedoing != true else { return }
        let paragraph = paragraph(at: cursor)
        guard kind(of: paragraph) == .paragraph, cursor - paragraph.location <= 5 else { return }
        let prefix = NSRange(location: paragraph.location, length: cursor - paragraph.location)
        let kinds: [String: BlockKind] = [
            "- ": .bullet(level: 0), "* ": .bullet(level: 0), "1. ": .ordered(level: 0), "[] ": .task(level: 0, checked: false),
            "[ ] ": .task(level: 0, checked: false), "# ": .heading(1), "## ": .heading(2), "### ": .heading(3), "> ": .quote,
        ]
        guard let kind = kinds[string.substring(with: prefix)], let range = textRange(prefix) else { return }
        isFixing = true
        replace(range, withText: "")
        isFixing = false
        setKind(kind, of: [self.paragraph(at: prefix.location)])
    }

    override func deleteBackward() {
        let selection = selectedRange
        guard selection.length == 0, markedTextRange == nil else { return super.deleteBackward() }
        let paragraph = paragraph(at: selection.location), kind = kind(of: paragraph)
        guard selection.location == paragraph.location else { return super.deleteBackward() }
        // At the start of a formatted line, delete the formatting first.
        if kind.isText, kind != .paragraph {
            outdent(paragraph, kind)
            return
        }
        // After a photo, delete the photo rather than join the lines.
        if paragraph.location > 0 {
            let previous = self.paragraph(at: paragraph.location - 1)
            if !self.kind(of: previous).isText, let range = textRange(previous) {
                replace(range, withText: "")
                return
            }
        }
        super.deleteBackward()
    }

    // MARK: Selection

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !isFixing, markedTextRange == nil else { return }
        let last = max(string.length - 1, 0)
        if NSMaxRange(selectedRange) > last {
            let start = min(selectedRange.location, last)
            selectedRange = NSRange(location: start, length: last - start)
            return
        }
        // The cursor cannot be beside a photo; it goes to the line after.
        if isFirstResponder, selectedRange.length == 0, string.length > 0 {
            let paragraph = paragraph(at: selectedRange.location)
            if !kind(of: paragraph).isText {
                moveCursor(past: paragraph)
                return
            }
        }
        typingMarks = nil
        updateTypingAttributes()
        onSelection()
    }

    private func moveCursor(past paragraph: NSRange) {
        let next = NSMaxRange(paragraph)
        if next >= string.length || !kind(of: self.paragraph(at: next)).isText { insertParagraph(at: next) }
        selectedRange = NSRange(location: next, length: 0)
    }

    private func insertParagraph(at location: Int) {
        isFixing = true
        textStorage.insert(NSAttributedString(string: "\n", attributes: RichText.attributes(.paragraph)), at: location)
        isFixing = false
        renumber()
        textChanged()
    }

    /// What typing at the cursor would look like.
    private(set) var currentMarks = Marks()
    private(set) var currentKind = BlockKind.paragraph

    private func updateTypingAttributes() {
        guard string.length > 0, markedTextRange == nil else { return }
        let cursor = min(selectedRange.location, string.length - 1)
        let paragraph = paragraph(at: cursor)
        currentKind = kind(of: paragraph)
        if selectedRange.length > 0 {
            currentMarks = RichText.marks(textStorage.attributes(at: cursor, effectiveRange: nil))
        } else {
            let source = cursor > paragraph.location ? cursor - 1 : cursor
            var marks = RichText.marks(textStorage.attributes(at: source, effectiveRange: nil))
            // Typing after a link does not extend it.
            if marks.link != nil, RichText.marks(textStorage.attributes(at: cursor, effectiveRange: nil)).link != marks.link { marks.link = nil }
            currentMarks = typingMarks ?? marks
        }
        typingAttributes = RichText.attributes(currentKind, currentMarks)
    }

    private func textRange(_ range: NSRange) -> UITextRange? {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length) else { return nil }
        return self.textRange(from: start, to: end)
    }

    // MARK: Formatting

    /// Changes attributes only, in a way that can be undone.
    private func changeAttributes(in range: NSRange, _ change: () -> Void) {
        let before = textStorage.attributedSubstring(from: range)
        isFixing = true
        change()
        isFixing = false
        registerUndo(range, before)
        finishFormatting()
    }

    private func registerUndo(_ range: NSRange, _ before: NSAttributedString) {
        undoManager?.registerUndo(withTarget: self) { view in
            guard NSMaxRange(range) <= view.textStorage.length,
                  view.string.substring(with: range) == before.string else { return }
            view.changeAttributes(in: range) {
                before.enumerateAttributes(in: NSRange(location: 0, length: before.length)) { attributes, part, _ in
                    view.textStorage.setAttributes(attributes, range: NSRange(location: range.location + part.location, length: part.length))
                }
            }
        }
    }

    private func finishFormatting() {
        textChanged()
        renumber()
        updateTypingAttributes()
        updatePlaceholder()
        onSelection()
        onEdit()
    }

    private func setKind(_ kind: BlockKind, of paragraphs: [NSRange]) {
        let paragraphs = paragraphs.filter { self.kind(of: $0).isText }
        guard let first = paragraphs.first, let last = paragraphs.last else { return }
        changeAttributes(in: NSRange(location: first.location, length: NSMaxRange(last) - first.location)) {
            for paragraph in paragraphs { style(paragraph, kind) }
        }
    }

    private func outdent(_ paragraph: NSRange, _ kind: BlockKind) {
        let next: BlockKind = switch kind {
        case .bullet(let level) where level > 0: .bullet(level: level - 1)
        case .ordered(let level) where level > 0: .ordered(level: level - 1)
        case .task(let level, let checked) where level > 0: .task(level: level - 1, checked: checked)
        default: .paragraph
        }
        setKind(next, of: [paragraph])
    }

    /// Makes the selected paragraphs this kind, or plain if they are already.
    func toggle(_ kind: BlockKind) {
        let selected = selectedParagraphs
        let same = selected.allSatisfy { Self.isSame($0.1, kind) }
        setKind(same ? .paragraph : kind, of: selected.map(\.0))
    }

    static func isSame(_ a: BlockKind, _ b: BlockKind) -> Bool {
        switch (a, b) {
        case (.bullet, .bullet), (.ordered, .ordered), (.task, .task), (.code, .code): true
        default: a == b
        }
    }

    func indentList(by change: Int) {
        let selected = selectedParagraphs
        guard let first = selected.first?.0, let last = selected.last?.0 else { return }
        // One step deeper than the item before it, at most.
        let above = first.location > 0 ? kind(of: paragraph(at: first.location - 1)).listLevel : nil
        let limit = (above ?? -1) + 1
        changeAttributes(in: NSRange(location: first.location, length: NSMaxRange(last) - first.location)) {
            for (range, kind) in selected {
                guard let level = kind.listLevel else { continue }
                let next = min(max(level + change, 0), change > 0 ? max(limit, level) : level)
                switch kind {
                case .bullet: style(range, .bullet(level: next))
                case .ordered: style(range, .ordered(level: next))
                case .task(_, let checked): style(range, .task(level: next, checked: checked))
                default: break
                }
            }
        }
    }

    func toggleMark(_ path: WritableKeyPath<Marks, Bool>) {
        guard selectedRange.length > 0 else {
            var marks = currentMarks
            marks[keyPath: path].toggle()
            typingMarks = marks
            updateTypingAttributes()
            onSelection()
            return
        }
        let on = !currentMarks[keyPath: path]
        changeMarks { $0[keyPath: path] = on }
    }

    func toggleHighlight() {
        guard selectedRange.length > 0 else { return }
        let on = currentMarks.highlight == nil
        changeMarks { $0.highlight = on ? [] : nil }
    }

    func setLink(_ url: String?) {
        guard selectedRange.length > 0 else { return }
        changeMarks { $0.link = url.map(Marks.link(to:)) }
    }

    private func changeMarks(_ change: (inout Marks) -> Void) {
        let range = selectedRange
        changeAttributes(in: range) {
            var parts: [(NSRange, [NSAttributedString.Key: Any])] = []
            textStorage.enumerateAttributes(in: range) { attributes, part, _ in parts.append((part, attributes)) }
            for (part, attributes) in parts {
                let kind = RichText.kind(attributes)
                guard kind.isText else { continue }
                var marks = RichText.marks(attributes)
                change(&marks)
                textStorage.setAttributes(RichText.attributes(kind, marks, ordinal: attributes[.ordinal] as? Int), range: part)
            }
        }
        selectedRange = range
    }

    override func toggleBoldface(_ sender: Any?) { toggleMark(\.bold) }
    override func toggleItalics(_ sender: Any?) { toggleMark(\.italic) }
    override func toggleUnderline(_ sender: Any?) { toggleMark(\.underline) }

    // MARK: Inserting

    /// Puts photos, videos or a divider after the current paragraph (or in
    /// place of it when it is empty) and the cursor on the line below.
    func insert(_ kinds: [BlockKind]) {
        guard !kinds.isEmpty, string.length > 0 else { return }
        let current = paragraph(at: selectedRange.location)
        let isEmpty = current.length == 1 && kind(of: current).isText
        let target = isEmpty ? current : NSRange(location: NSMaxRange(current), length: 0)
        let content = NSMutableAttributedString()
        for kind in kinds { content.append(RichText.attributed(Block(kind), attachment: BlockAttachment.init)) }
        let end = target.location + content.length
        if NSMaxRange(target) >= string.length || !kind(of: paragraph(at: NSMaxRange(target))).isText {
            content.append(NSAttributedString(string: "\n", attributes: RichText.attributes(.paragraph)))
        }
        replaceContent(target, with: content)
        selectedRange = NSRange(location: min(end, string.length - 1), length: 0)
        loadPictures()
        scrollRangeToVisible(selectedRange)
    }

    /// Replaces styled text in a way that can be undone.
    private func replaceContent(_ range: NSRange, with content: NSAttributedString) {
        let before = textStorage.attributedSubstring(from: range)
        isFixing = true
        textStorage.replaceCharacters(in: range, with: content)
        isFixing = false
        let inserted = NSRange(location: range.location, length: content.length)
        undoManager?.registerUndo(withTarget: self) { view in
            guard NSMaxRange(inserted) <= view.textStorage.length else { return }
            view.replaceContent(inserted, with: before)
            view.selectedRange = NSRange(location: min(range.location, max(view.string.length - 1, 0)), length: 0)
        }
        finishFormatting()
    }

    /// Removes the first photo or video equal to `tag`.
    func remove(_ tag: MediaTag) {
        var found: NSRange?
        attachments { attachment, range in
            if found == nil, attachment.kind == .media(tag) { found = self.paragraph(at: range.location) }
        }
        guard let found else { return }
        let isOnly = found.length == string.length
        replaceContent(found, with: isOnly ? NSAttributedString(string: "\n", attributes: RichText.attributes(.paragraph)) : NSAttributedString())
    }

    // MARK: Tapping

    private enum Target { case media(MediaTag), checkbox(NSRange, BlockKind), link(URL) }

    private func target(at point: CGPoint) -> Target? {
        guard let manager = textLayoutManager, let content = manager.textContentManager else { return nil }
        let inside = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        guard inside.y >= 0, let fragment = manager.textLayoutFragment(for: inside), fragment.layoutFragmentFrame.contains(CGPoint(x: fragment.layoutFragmentFrame.midX, y: inside.y)) else { return nil }
        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
        guard start < string.length else { return nil }
        let paragraph = paragraph(at: start), kind = kind(of: paragraph)
        switch kind {
        case .media(let tag): return .media(tag)
        case .task(let level, _):
            let edge = RichText.indent * CGFloat(level + 1)
            return inside.x < edge && inside.x > edge - RichText.indent - 16 ? .checkbox(paragraph, kind) : nil
        default:
            // Links open while reading; while writing, a tap places the cursor.
            guard !isFirstResponder, let position = closestPosition(to: point) else { return nil }
            let offset = offset(from: beginningOfDocument, to: position)
            guard offset < string.length, let link = RichText.marks(textStorage.attributes(at: offset, effectiveRange: nil)).linkURL,
                  let url = URL(string: link), ["http", "https", "mailto"].contains(url.scheme ?? "") else { return nil }
            return .link(url)
        }
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let header, touch.view?.isDescendant(of: header) == true { return false }
        return target(at: touch.location(in: self)) != nil
    }

    // Ours goes first, so that a tap on a photo does not also move the cursor.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer
    }

    @objc private func didTap(_ recognizer: UITapGestureRecognizer) {
        switch target(at: recognizer.location(in: self)) {
        case .media(let tag): onOpenMedia(tag)
        case .link(let url): onOpenLink(url)
        case .checkbox(let paragraph, .task(let level, let checked)):
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            setKind(.task(level: level, checked: !checked), of: [paragraph])
        default: break
        }
    }

    // MARK: Layout

    func textViewDidBeginEditing(_ textView: UITextView) {
        textViewDidChangeSelection(textView)
        onFocus(true)
    }
    func textViewDidEndEditing(_ textView: UITextView) { onFocus(false) }

    private func updatePlaceholder() {
        placeholder.isHidden = !(string.length <= 1 && markedTextRange == nil && currentKind == .paragraph)
    }

    // MARK: Markers

    private var markersAreOld = true
    private var markedWidth: CGFloat = 0, markedInset: CGFloat = 0

    private func textChanged() {
        markersAreOld = true
        setNeedsLayout()
    }

    /// Finds the bullets, checkboxes and so on for the part of the text around
    /// the screen. Scrolling within that part costs nothing.
    private func updateMarkers() {
        let visible = bounds
        guard markersAreOld || markedWidth != visible.width || markedInset != textContainerInset.top
                || markers.frame.minY > max(visible.minY, 0) || markers.frame.maxY < visible.maxY,
              let manager = textLayoutManager, let content = manager.textContentManager else { return }
        markersAreOld = false
        markedWidth = visible.width
        markedInset = textContainerInset.top
        let top = max(visible.minY - visible.height / 2, 0)
        let area = CGRect(x: 0, y: top, width: visible.width, height: visible.maxY + visible.height / 2 - top)
        var found: [Marker] = []
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: textContainerInset.top - area.minY)
            guard frame.minY < area.height else { return false }
            let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            guard frame.maxY > 0, start < string.length, let line = fragment.textLineFragments.first else { return true }
            let paragraph = paragraph(at: start), kind = kind(of: paragraph)
            switch kind {
            case .bullet, .ordered, .task, .quote, .code:
                let ordinal = textStorage.attribute(.ordinal, at: NSMaxRange(paragraph) - 1, effectiveRange: nil) as? Int
                found.append(Marker(kind: kind, ordinal: ordinal ?? 1,
                                    frame: CGRect(x: textContainerInset.left, y: frame.minY, width: textContainer.size.width, height: frame.height),
                                    baseline: frame.minY + line.typographicBounds.minY + line.glyphOrigin.y))
            default: break
            }
            return true
        }
        markers.show(found, in: area)
    }

    private var lastHeight: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width > 0 else { return }
        if let header {
            let height = ceil(header.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                             withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
            header.frame = CGRect(x: 0, y: 0, width: width, height: height)
            if height != headerHeight {
                headerHeight = height
                textContainerInset.top = height
            }
        }
        placeholder.sizeToFit()
        placeholder.frame.origin = CGPoint(x: textContainerInset.left, y: textContainerInset.top + 3)
        updateMarkers()
        // The keyboard came up: keep the cursor in view.
        if lastHeight > bounds.height, isFirstResponder { scrollRangeToVisible(selectedRange) }
        lastHeight = bounds.height
    }
}

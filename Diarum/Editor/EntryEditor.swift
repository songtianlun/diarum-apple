import DiarumCore
import SwiftUI

/// Lets SwiftUI talk to the text view: the format bar reads the state of the
/// cursor from here and sends commands through it.
@MainActor @Observable
final class EditorController {
    fileprivate(set) var marks = Marks()
    fileprivate(set) var kind = BlockKind.paragraph
    fileprivate(set) var hasSelection = false
    fileprivate(set) var isFocused = false
    @ObservationIgnored weak var view: EntryTextView?

    fileprivate func update() {
        guard let view else { return }
        if marks != view.currentMarks { marks = view.currentMarks }
        if kind != view.currentKind { kind = view.currentKind }
        if hasSelection != (view.selectedRange.length > 0) { hasSelection.toggle() }
    }

    fileprivate func setFocused(_ focused: Bool) { withAnimation(.easeOut(duration: 0.2)) { isFocused = focused } }
}

struct EntryEditor<Header: View>: UIViewRepresentable {
    let controller: EditorController
    /// The document to show. It is loaded when `version` changes.
    let document: DiaryDocument
    let version: Int
    let media: MediaCache
    let onEdit: () -> Void
    let onOpenMedia: (MediaTag) -> Void
    @ViewBuilder let header: Header

    final class Coordinator {
        var version: Int?
        var header: UIHostingController<Header>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> EntryTextView {
        let view = EntryTextView.make()
        let host = UIHostingController(rootView: header)
        host.view.backgroundColor = .clear
        host.sizingOptions = .intrinsicContentSize
        host.safeAreaRegions = []
        context.coordinator.header = host
        view.header = host.view
        controller.view = view
        return view
    }

    func updateUIView(_ view: EntryTextView, context: Context) {
        let media = media, controller = controller
        view.onEdit = onEdit
        view.onSelection = { controller.update() }
        view.onFocus = { controller.setFocused($0) }
        view.onOpenMedia = onOpenMedia
        view.onOpenLink = { UIApplication.shared.open($0) }
        view.loadPicture = { tag, pixels in
            guard let picture = tag.picture else { return nil }
            return try? await ImageLoader.shared.image(picture, size: .medium, pixels: pixels, media: media)
        }
        context.coordinator.header?.rootView = header
        view.setNeedsLayout()
        if context.coordinator.version != version {
            context.coordinator.version = version
            view.document = document
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: EntryTextView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// The formatting buttons above the keyboard.
struct FormatBar: View {
    let controller: EditorController
    let onPhotos: () -> Void
    let onCamera: () -> Void
    let onLink: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    button("photo", "照片", action: onPhotos)
                    if UIImagePickerController.isSourceTypeAvailable(.camera) { button("camera", "拍照", action: onCamera) }
                    divider
                    block("checklist", "待办", .task(level: 0, checked: false))
                    block("list.bullet", "列表", .bullet(level: 0))
                    block("list.number", "编号列表", .ordered(level: 0))
                    if controller.kind.listLevel != nil {
                        button("decrease.indent", "减少缩进") { controller.view?.indentList(by: -1) }
                        button("increase.indent", "增加缩进") { controller.view?.indentList(by: 1) }
                    }
                    divider
                    headings
                    mark("bold", "粗体", \.bold)
                    mark("italic", "斜体", \.italic)
                    mark("underline", "下划线", \.underline)
                    mark("strikethrough", "删除线", \.strike)
                    if controller.hasSelection {
                        button("highlighter", "高亮", isOn: controller.marks.highlight != nil) { controller.view?.toggleHighlight() }
                        button("link", "链接", isOn: controller.marks.link != nil, action: onLink)
                    }
                    divider
                    block("text.quote", "引用", .quote)
                    block("chevron.left.forwardslash.chevron.right", "代码", .code(language: ""))
                    button("minus", "分隔线") { controller.view?.insert([.rule]) }
                    button("arrow.uturn.backward", "撤销") { controller.view?.undoManager?.undo() }
                }
                .padding(.horizontal, 8)
            }
            Divider().frame(height: 24)
            button("keyboard.chevron.compact.down", "收起键盘") { controller.view?.resignFirstResponder() }.padding(.horizontal, 6)
        }
        .frame(height: 48)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var divider: some View { Divider().frame(height: 22).padding(.horizontal, 4) }

    private var isHeading: Bool { if case .heading = controller.kind { true } else { false } }

    private var headings: some View {
        Menu {
            ForEach(1...3, id: \.self) { level in
                Button { controller.view?.toggle(.heading(level)) } label: { Label("标题 \(level)", systemImage: "\(level).square") }
            }
        } label: {
            icon("textformat.size", isOn: isHeading)
        }
        .accessibilityLabel("标题")
    }

    private func block(_ symbol: String, _ title: LocalizedStringKey, _ kind: BlockKind) -> some View {
        button(symbol, title, isOn: EntryTextView.isSame(controller.kind, kind)) { controller.view?.toggle(kind) }
    }

    private func mark(_ symbol: String, _ title: LocalizedStringKey, _ path: WritableKeyPath<Marks, Bool>) -> some View {
        button(symbol, title, isOn: controller.marks[keyPath: path]) { controller.view?.toggleMark(path) }
    }

    private func button(_ symbol: String, _ title: LocalizedStringKey, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(symbol, isOn: isOn) }.accessibilityLabel(title)
    }

    private func icon(_ symbol: String, isOn: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(isOn ? Color.accent : Color.ink)
            .frame(width: 40, height: 38)
            .background(isOn ? Color.wash : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
    }
}

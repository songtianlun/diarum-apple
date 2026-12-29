import DiarumCore
import PhotosUI
import SwiftUI

/// One day's entry, always ready to be typed in.
struct EntryView: View {
    let day: Day
    /// Start with the keyboard up.
    var startsWriting = false

    @Environment(DiaryModel.self) private var diary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    @State private var controller = EditorController()
    @State private var document = DiaryDocument()
    @State private var version = 0
    /// What the editor shows, as last loaded or saved.
    @State private var base = EntryContent()
    @State private var mood = ""
    @State private var weather = ""
    @State private var hasEditedText = false
    @State private var saving: Task<Void, Never>?

    @State private var isPickingPhotos = false
    @State private var isTakingPhoto = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var importing = 0
    @State private var problem: String?
    @State private var viewing: MediaTag?
    @State private var isDeleting = false
    @State private var isLinking = false
    @State private var link = ""

    var body: some View {
        EntryEditor(controller: controller, document: document, version: version, media: diary.media,
                    onEdit: edited, onOpenMedia: { viewing = $0 }) {
            EntryHeader(day: day, mood: Binding { mood } set: { mood = $0; save() }, weather: Binding { weather } set: { weather = $0; save() })
                .environment(diary)
        }
        // The text scrolls under the bars; the text view insets itself.
        .ignoresSafeArea(.container, edges: controller.isFocused ? .top : .vertical)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if importing > 0 {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在处理 \(importing) 个文件…").font(.footnote).foregroundStyle(.faded)
                    }
                    .padding(.vertical, 8)
                }
                if controller.isFocused {
                    FormatBar(controller: controller, onPhotos: { isPickingPhotos = true }, onCamera: { isTakingPhoto = true }, onLink: startLinking)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .background(Color.paper.ignoresSafeArea())
        .navigationTitle(day.monthAndDay)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar { toolbar }
        .photosPicker(isPresented: $isPickingPhotos, selection: $picked, maxSelectionCount: 20, matching: .any(of: [.images, .videos]))
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            insert(items)
        }
        .fullScreenCover(isPresented: $isTakingPhoto) {
            CameraPicker { data in insertPhoto(data) }.ignoresSafeArea()
        }
        .fullScreenCover(item: $viewing) { tag in
            MediaViewer(items: items, start: MediaItem(tag: tag, date: day.key, index: items.first { $0.tag == tag }?.index ?? 0), onDelete: { item in
                controller.view?.remove(item.tag)
            })
            .environment(diary)
        }
        .alert("出错了", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {} message: { Text(problem ?? "") }
        .alert("链接", isPresented: $isLinking) {
            TextField("https://", text: $link).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            Button("好") { controller.view?.setLink(link.isEmpty ? nil : link.contains(":") ? link : "https://\(link)") }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("删除这篇日记？", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("删除", role: .destructive, action: delete)
        } message: { Text("会同时从服务器删除。删除前的内容保留在网页版的历史记录里。") }
        .onAppear {
            guard version == 0 else { return }
            load()
            if startsWriting { DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { controller.view?.becomeFirstResponder() } }
        }
        .onDisappear { save() }
        .onChange(of: phase) { _, phase in if phase != .active { save() } }
        .onChange(of: diary.revision) { reloadIfChanged() }
        .onChange(of: controller.isFocused) { _, focused in
            if !focused {
                save()
                reloadIfChanged()
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if controller.isFocused {
                Button("完成") { controller.view?.resignFirstResponder() }.fontWeight(.semibold)
            } else {
                Button { isPickingPhotos = true } label: { Image(systemName: "photo.badge.plus") }.accessibilityLabel("添加照片")
                Menu {
                    ShareLink(item: shareText) { Label("分享文字", systemImage: "square.and.arrow.up") }
                    Button(role: .destructive) { isDeleting = true } label: { Label("删除日记", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("更多")
            }
        }
    }

    private var items: [MediaItem] {
        (controller.view?.document ?? document).media.enumerated().map { MediaItem(tag: $1, date: day.key, index: $0) }
    }

    private var shareText: String {
        let text = DiaryDocument(html: base.html).plainText
        return [day.long, "\(mood) \(weather)".trimmingCharacters(in: .whitespaces), text].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    // MARK: Loading and saving

    private func load() {
        let content = (try? diary.store.entry(day.key)) ?? EntryContent()
        base = content
        mood = content.mood
        weather = content.weather
        document = DiaryDocument(html: content.html)
        hasEditedText = false
        version += 1
    }

    private func edited() {
        hasEditedText = true
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { save() }
        }
    }

    private func save() {
        saving?.cancel()
        let html = hasEditedText ? controller.view?.document.html ?? base.html : base.html
        let next = EntryContent(html: html, mood: mood, weather: weather)
        guard next != base else {
            hasEditedText = false
            return
        }
        do {
            try diary.store.save(day.key, next, editedFrom: base)
            base = next
            hasEditedText = false
        } catch {
            problem = "\(error)"
        }
    }

    /// Shows what a sync brought in, unless someone is typing: then it was
    /// merged into the entry already and appears once they are done.
    private func reloadIfChanged() {
        guard version > 0, !controller.isFocused, !hasEditedText, importing == 0,
              let stored = try? diary.store.entry(day.key) ?? EntryContent(), stored != base else { return }
        if DiaryDocument(html: stored.html).isBlank && DiaryDocument(html: base.html).isBlank && stored.mood == mood && stored.weather == weather { return }
        load()
    }

    private func delete() {
        saving?.cancel()
        do {
            try diary.store.delete(day.key)
            load()
            dismiss()
        } catch {
            problem = "\(error)"
        }
    }

    // MARK: Inserting

    private func insert(_ items: [PhotosPickerItem]) {
        importing += items.count
        Task {
            var kinds: [BlockKind] = []
            for item in items {
                do {
                    kinds.append(.media(try await MediaImport.add(item, to: diary.media).tag))
                } catch {
                    problem = error.localizedDescription
                }
                importing -= 1
            }
            place(kinds)
        }
    }

    private func insertPhoto(_ data: Data) {
        importing += 1
        Task {
            do {
                let tag = try await MediaImport.addPhoto(data, to: diary.media).tag
                importing -= 1
                place([.media(tag)])
            } catch {
                importing -= 1
                problem = error.localizedDescription
            }
        }
    }

    private func place(_ kinds: [BlockKind]) {
        guard !kinds.isEmpty, let view = controller.view else { return }
        // Without a cursor, photos go to the end.
        if !view.isFirstResponder { view.selectedRange = NSRange(location: max(view.textStorage.length - 1, 0), length: 0) }
        view.insert(kinds)
        save()
    }

    private func startLinking() {
        link = controller.marks.linkURL ?? ""
        isLinking = true
    }
}

extension MediaTag: @retroactive Identifiable {
    public var id: String { src }
}

/// Date, mood and weather above the text.
struct EntryHeader: View {
    let day: Day
    @Binding var mood: String
    @Binding var weather: String
    @Environment(DiaryModel.self) private var diary

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("\(day.number)")
                .font(.system(size: 52, weight: .semibold, design: .serif))
                .foregroundStyle(.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(day.date.formatted(.dateTime.weekday(.wide))).font(.subheadline.weight(.medium)).foregroundStyle(.ink)
                Text(day.monthTitle).font(.footnote).foregroundStyle(.faded)
            }
            Spacer()
            EmojiPicker(title: "心情", symbol: "face.smiling", options: diary.moods, value: $mood)
            EmojiPicker(title: "天气", symbol: "cloud.sun", options: diary.weathers, value: $weather)
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 14)
    }
}

private struct EmojiPicker: View {
    let title: LocalizedStringKey
    let symbol: String
    let options: [String]
    @Binding var value: String
    @State private var isPresented = false

    var body: some View {
        Button { isPresented = true } label: {
            Group {
                if value.isEmpty { Image(systemName: symbol).font(.title3).foregroundStyle(.faded) } else { Text(value).font(.title2) }
            }
            .frame(width: 46, height: 46)
            .background(Color.wash, in: .circle)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(48), spacing: 6), count: 4), spacing: 6) {
                ForEach(options, id: \.self) { option in
                    Button {
                        value = value == option ? "" : option
                        isPresented = false
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        Text(option).font(.title)
                            .frame(width: 48, height: 48)
                            .background(value == option ? Color.wash : .clear, in: .circle)
                            .overlay { if value == option { Circle().strokeBorder(Color.accent, lineWidth: 1.5) } }
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            .padding(14)
            .presentationCompactAdaptation(.popover)
        }
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    let onPhoto: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let data = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9) { parent.onPhoto(data) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
}

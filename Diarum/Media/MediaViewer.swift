import AVKit
import DiarumCore
import SwiftUI

/// A photo or video at its place in the diary.
struct MediaItem: Identifiable, Hashable {
    let tag: MediaTag
    let date: String
    let index: Int
    var id: String { "\(date)/\(index)" }
}

/// Photos and videos full screen, swiped through one by one.
struct MediaViewer: View {
    let items: [MediaItem]
    var onDelete: ((MediaItem) -> Void)?
    var onOpenDay: ((Day) -> Void)?

    @State private var current: String
    @State private var showsControls = true
    @State private var shared: URL?
    @State private var isDeleting = false
    @Environment(DiaryModel.self) private var diary
    @Environment(\.dismiss) private var dismiss

    init(items: [MediaItem], start: MediaItem, onDelete: ((MediaItem) -> Void)? = nil, onOpenDay: ((Day) -> Void)? = nil) {
        self.items = items
        self.onDelete = onDelete
        self.onOpenDay = onOpenDay
        _current = State(initialValue: start.id)
    }

    private var item: MediaItem? { items.first { $0.id == current } }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $current) {
                ForEach(items) { item in
                    MediaPage(item: item, isCurrent: item.id == current) { withAnimation(.easeOut(duration: 0.2)) { showsControls.toggle() } }
                        .tag(item.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
        }
        .overlay(alignment: .top) { if showsControls { controls } }
        .statusBarHidden(!showsControls)
        .preferredColorScheme(.dark)
        .task(id: current) {
            shared = nil
            if let tag = item?.tag { shared = try? await diary.media.file(for: tag.src) }
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            round("xmark") { dismiss() }.accessibilityLabel("关闭")
            Spacer()
            if let item {
                VStack(spacing: 1) {
                    Text(Day(item.date).monthAndDay).font(.subheadline.weight(.semibold))
                    Text(String(item.date.prefix(4))).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let onOpenDay, let item {
                round("book.closed") {
                    dismiss()
                    onOpenDay(Day(item.date))
                }
                .accessibilityLabel("打开当天日记")
            }
            if let shared {
                ShareLink(item: shared) { roundLabel("square.and.arrow.up") }.accessibilityLabel("分享")
            }
            if onDelete != nil {
                round("trash") { isDeleting = true }.accessibilityLabel("从日记中移除")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .confirmationDialog("从日记中移除？", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                if let item { onDelete?(item) }
                dismiss()
            }
        }
    }

    private func round(_ symbol: String, action: @escaping () -> Void) -> some View { Button(action: action) { roundLabel(symbol) } }

    private func roundLabel(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).frame(width: 38, height: 38).background(.ultraThinMaterial, in: .circle)
    }
}

private struct MediaPage: View {
    let item: MediaItem
    let isCurrent: Bool
    let onTap: () -> Void

    @Environment(DiaryModel.self) private var diary
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
            } else if let image {
                ZoomableImage(image: image, onTap: onTap).ignoresSafeArea()
            } else if failed {
                ContentUnavailableView("暂时无法显示", systemImage: "icloud.slash", description: Text("联网后会自动下载"))
            } else {
                ProgressView().tint(.white)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if item.tag.liveVideo != nil, player == nil {
                Button { play(item.tag.liveVideo!) } label: {
                    Label("实况", systemImage: "livephoto").font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 8).background(.ultraThinMaterial, in: .capsule)
                }
                .foregroundStyle(.white)
                .padding(20)
            }
        }
        .task { await load() }
        .onChange(of: isCurrent) { _, isCurrent in
            guard !isCurrent else { return }
            player?.pause()
            if !item.tag.isVideo { player = nil }
        }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        if item.tag.isVideo { return play(item.tag.src) }
        // What is on the device already shows at once; the original follows.
        if let small = try? await ImageLoader.shared.image(item.tag.src, size: .medium, pixels: 1200, media: diary.media) { image = small }
        if let full = try? await ImageLoader.shared.image(item.tag.src, size: .original, pixels: 4096, media: diary.media) { image = full }
        failed = image == nil
    }

    private func play(_ src: String) {
        Task {
            do {
                let player = AVPlayer(url: try await diary.media.file(for: src))
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                self.player = player
                if isCurrent { player.play() }
            } catch {
                failed = image == nil
            }
        }
    }
}

/// Pinch and double tap to zoom.
private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let onTap: () -> Void

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        let imageView = UIImageView()
        var onTap: () -> Void = {}

        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            maximumZoomScale = 5
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            imageView.contentMode = .scaleAspectFit
            addSubview(imageView)
            let double = UITapGestureRecognizer(target: self, action: #selector(didDoubleTap))
            double.numberOfTapsRequired = 2
            let single = UITapGestureRecognizer(target: self, action: #selector(didTap))
            single.require(toFail: double)
            addGestureRecognizer(double)
            addGestureRecognizer(single)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            if zoomScale == 1, imageView.frame != bounds {
                imageView.frame = CGRect(origin: .zero, size: bounds.size)
                contentSize = bounds.size
            }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
        @objc private func didTap() { onTap() }

        @objc private func didDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard zoomScale == 1 else { return setZoomScale(1, animated: true) }
            let point = recognizer.location(in: imageView)
            let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }

    func makeUIView(context: Context) -> ZoomView { ZoomView() }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.imageView.image = image
        view.onTap = onTap
    }
}

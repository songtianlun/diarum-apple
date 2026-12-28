import DiarumCore
import ImageIO
import SwiftUI

/// Decodes pictures from the media cache at the size they are shown.
@MainActor
final class ImageLoader {
    static let shared = ImageLoader()

    private let images = NSCache<NSString, UIImage>()

    private init() { images.totalCostLimit = 120 << 20 }

    func clear() { images.removeAllObjects() }

    private func key(_ src: String, _ pixels: Int) -> NSString { "\(pixels)|\(src)" as NSString }

    func decoded(_ src: String, pixels: Int) -> UIImage? { images.object(forKey: key(src, pixels)) }

    func image(_ src: String, size: MediaSize, pixels: Int, media: MediaCache) async throws -> UIImage {
        if let image = decoded(src, pixels: pixels) { return image }
        let image: UIImage? = if src.hasPrefix("data:") {
            await Task.detached(priority: .userInitiated) { Self.dataURL(src).flatMap { Self.decode($0, pixels: pixels) } }.value
        } else {
            try await decode(media.file(for: src, size: size), pixels: pixels)
        }
        guard let image else { throw MediaError.unavailable }
        images.setObject(image, forKey: key(src, pixels), cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        return image
    }

    private func decode(_ file: URL, pixels: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { Self.thumbnail($0, pixels: pixels) }
        }.value
    }

    nonisolated private static func decode(_ data: Data, pixels: Int) -> UIImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { thumbnail($0, pixels: pixels) }
    }

    nonisolated private static func thumbnail(_ source: CGImageSource, pixels: Int) -> UIImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ] as CFDictionary).map { UIImage(cgImage: $0) }
    }

    nonisolated private static func dataURL(_ src: String) -> Data? {
        guard let comma = src.firstIndex(of: ","), src[..<comma].hasSuffix(";base64") else { return nil }
        return Data(base64Encoded: String(src[src.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }
}

/// A picture or a video's poster, filling the space it is given.
struct MediaThumbnail: View {
    let tag: MediaTag
    var size = MediaSize.thumbnail
    var pixels = 400

    @Environment(DiaryModel.self) private var diary
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Color.wash
            .overlay {
                if let image = image ?? tag.picture.flatMap({ ImageLoader.shared.decoded($0, pixels: pixels) }) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if failed || tag.picture == nil {
                    Image(systemName: tag.isVideo ? "video" : "photo").foregroundStyle(.faded.opacity(0.6))
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if tag.isVideo {
                    Image(systemName: "play.fill").font(.caption2).foregroundStyle(.white).padding(6).shadow(radius: 3)
                } else if tag.liveVideo != nil {
                    Image(systemName: "livephoto").font(.caption2).foregroundStyle(.white).padding(6).shadow(radius: 3)
                }
            }
            .contentShape(.rect)
            .task(id: tag.picture) {
                guard let picture = tag.picture else { return }
                do {
                    image = try await ImageLoader.shared.image(picture, size: size, pixels: pixels, media: diary.media)
                    failed = false
                } catch {
                    failed = !(error is CancellationError)
                }
            }
            .accessibilityLabel(tag.isVideo ? Text("视频") : Text("照片"))
    }
}

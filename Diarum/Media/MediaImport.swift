import AVFoundation
import CoreTransferable
import DiarumCore
import ImageIO
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Turns picked or taken photos and videos into files the server accepts.
enum MediaImport {
    enum Problem: LocalizedError {
        case unreadable, videoTooLarge

        var errorDescription: String? {
            switch self {
            case .unreadable: String(localized: "无法读取这个文件")
            case .videoTooLarge: String(localized: "视频超过 200 MB，无法上传")
            }
        }
    }

    static let maximumVideoBytes = 200 << 20

    private struct Movie: Transferable {
        let url: URL
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(importedContentType: .movie) { received in
                // The file is only ours until this returns.
                let copy = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(received.file.pathExtension)")
                try FileManager.default.copyItem(at: received.file, to: copy)
                return Movie(url: copy)
            }
        }
    }

    static func add(_ item: PhotosPickerItem, to media: MediaCache) async throws -> PendingMedia {
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) && !item.supportedContentTypes.contains(where: { $0.conforms(to: .image) }) {
            guard let movie = try await item.loadTransferable(type: Movie.self) else { throw Problem.unreadable }
            defer { try? FileManager.default.removeItem(at: movie.url) }
            return try await addVideo(movie.url, to: media)
        }
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .livePhoto) }),
           let live = try? await item.loadTransferable(type: PHLivePhoto.self),
           let pending = try? await addLivePhoto(live, to: media) {
            return pending
        }
        guard let data = try await item.loadTransferable(type: Data.self) else { throw Problem.unreadable }
        return try await addPhoto(data, to: media)
    }

    static func addPhoto(_ data: Data, live: URL? = nil, to media: MediaCache) async throws -> PendingMedia {
        let id = UUID().uuidString.lowercased()
        let (converted, type) = try await Task.detached(priority: .userInitiated) { try convert(data) }.value
        let suffix = type.preferredFilenameExtension ?? "jpg"
        var pending = PendingMedia(id: id, name: name(suffix), mime: type.preferredMIMEType ?? "image/jpeg", isVideo: false, file: "\(id).\(suffix)")
        try converted.write(to: media.pendingFolder.appending(path: pending.file), options: .atomic)
        if let live {
            pending.live = "\(id).live.mov"
            try FileManager.default.moveItem(at: live, to: media.pendingFolder.appending(path: pending.live))
        }
        try await media.add(pending)
        return pending
    }

    static func addVideo(_ file: URL, to media: MediaCache) async throws -> PendingMedia {
        let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes <= maximumVideoBytes else { throw Problem.videoTooLarge }
        let id = UUID().uuidString.lowercased()
        let suffix = file.pathExtension.isEmpty ? "mov" : file.pathExtension.lowercased()
        var pending = PendingMedia(id: id, name: name(suffix), mime: suffix == "mp4" ? "video/mp4" : "video/quicktime", isVideo: true, file: "\(id).\(suffix)")
        try FileManager.default.copyItem(at: file, to: media.pendingFolder.appending(path: pending.file))

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        if let frame = try? await generator.image(at: .zero).image, let jpeg = UIImage(cgImage: frame).jpegData(compressionQuality: 0.85) {
            pending.poster = "\(id).poster.jpg"
            try jpeg.write(to: media.pendingFolder.appending(path: pending.poster))
        }
        try await media.add(pending)
        return pending
    }

    private static func addLivePhoto(_ photo: PHLivePhoto, to media: MediaCache) async throws -> PendingMedia {
        let resources = PHAssetResource.assetResources(for: photo)
        guard let still = resources.first(where: { $0.type == .photo }) ?? resources.first(where: { $0.type == .fullSizePhoto }),
              let clip = resources.first(where: { $0.type == .pairedVideo }) else { throw Problem.unreadable }
        let folder = URL.temporaryDirectory
        let stillFile = folder.appending(path: UUID().uuidString), clipFile = folder.appending(path: "\(UUID().uuidString).mov")
        defer { for file in [stillFile, clipFile] { try? FileManager.default.removeItem(at: file) } }
        try await PHAssetResourceManager.default().writeData(for: still, toFile: stillFile, options: nil)
        try await PHAssetResourceManager.default().writeData(for: clip, toFile: clipFile, options: nil)
        return try await addPhoto(Data(contentsOf: stillFile), live: clipFile, to: media)
    }

    private static func name(_ suffix: String) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        return "IMG_\(format.string(from: Date())).\(suffix)"
    }

    /// The server takes JPEG, PNG, GIF and WebP. Others (HEIC, above all)
    /// become JPEG, keeping when and where they were taken.
    private static func convert(_ data: Data) throws -> (Data, UTType) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }) else { throw Problem.unreadable }
        if [.jpeg, .png, .gif, .webP].contains(type) { return (data, type) }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { throw Problem.unreadable }
        CGImageDestinationAddImageFromSource(destination, source, 0, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Problem.unreadable }
        return (output as Data, .jpeg)
    }
}

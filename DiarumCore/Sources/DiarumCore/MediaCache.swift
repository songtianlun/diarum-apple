import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct MediaPolicy: Codable, Equatable, Sendable {
    public enum Prefetch: String, Codable, CaseIterable, Sendable { case always, wifi, never }

    /// The most the cache may hold, in bytes; nil for no limit.
    public var maximumBytes: Int?
    /// Media not looked at for this many days is removed; nil keeps it.
    public var maximumAgeDays: Int?
    /// When pictures of synced entries are downloaded ahead of being opened.
    public var prefetch: Prefetch

    public init(maximumBytes: Int? = 2 << 30, maximumAgeDays: Int? = 90, prefetch: Prefetch = .wifi) {
        self.maximumBytes = maximumBytes
        self.maximumAgeDays = maximumAgeDays
        self.prefetch = prefetch
    }
}

public enum MediaSize: String, Sendable, CaseIterable {
    case thumbnail = "th", medium = "md", original = ""
}

public enum MediaError: Error { case unavailable, offline }

/// Photos and videos on this device: those waiting to be uploaded, which are
/// never removed, and copies of the server's, which are kept within the
/// limits of the policy, dropping what was not looked at for longest.
public actor MediaCache {
    /// Downloads an address to a temporary file; returns it and its MIME type.
    public typealias Fetch = @Sendable (URL) async throws -> (file: URL, type: String)

    public nonisolated let folder: URL
    public nonisolated let pendingFolder: URL
    private let store: LocalStore
    private let server: URL
    private let fetch: Fetch
    private var downloads: [String: Task<URL, Error>] = [:]
    public private(set) var policy: MediaPolicy
    private let now: @Sendable () -> Date

    public init(store: LocalStore, server: URL, folder: URL, pendingFolder: URL, fetch: Fetch? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.store = store
        self.server = server
        self.folder = folder
        self.pendingFolder = pendingFolder
        self.now = now
        self.fetch = fetch ?? Self.fetcher()
        policy = store[meta: "media.policy"].flatMap { try? JSONDecoder().decode(MediaPolicy.self, from: Data($0.utf8)) } ?? MediaPolicy()
        for directory in [folder, pendingFolder] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    private static func fetcher() -> Fetch {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration)
        return { url in
            let file: URL, response: URLResponse
            do { (file, response) = try await session.download(for: URLRequest(url: url)) } catch { throw MediaError.offline }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                try? FileManager.default.removeItem(at: file)
                throw MediaError.unavailable
            }
            return (file, response.mimeType ?? "")
        }
    }

    public func setPolicy(_ policy: MediaPolicy) {
        self.policy = policy
        store[meta: "media.policy"] = (try? JSONEncoder().encode(policy)).map { String(decoding: $0, as: UTF8.self) }
        try? evict()
    }

    // MARK: Addresses

    /// Where a picture's bytes are: identifies it in the cache, and tells
    /// where to download it.
    struct Address: Equatable {
        var key: String
        var url: URL
        var isOwn: Bool

        /// The address of a smaller version the server makes of its images.
        func sized(_ size: MediaSize) -> Address {
            guard isOwn, size != .original, let sizedKey = Self.insert(size, into: key),
                  let sizedURL = Self.insert(size, into: url.absoluteString).flatMap(URL.init(string:)) else { return self }
            return Address(key: sizedKey, url: sizedURL, isOwn: true)
        }

        /// "photo.jpg" -> "photo.md.jpg", for the types the server resizes.
        private static func insert(_ size: MediaSize, into name: String) -> String? {
            guard let dot = name.lastIndex(of: "."),
                  ["jpg", "jpeg", "png"].contains(name[name.index(after: dot)...].lowercased()) else { return nil }
            return "\(name[..<dot]).\(size.rawValue)\(name[dot...])"
        }
    }

    static func address(_ src: String, server: URL) -> Address? {
        guard let resolved = URL(string: src, relativeTo: server)?.absoluteURL,
              resolved.scheme == "https" || resolved.scheme == "http" else { return nil }
        let isOwn = resolved.host == server.host && resolved.port == server.port && resolved.path.hasPrefix("/api/")
        guard isOwn else { return Address(key: resolved.absoluteString, url: resolved, isOwn: false) }
        // Entries written by old versions use /api/files/<collection>/<id>/<file>.
        let parts = resolved.path.split(separator: "/").suffix(2).map(String.init)
        guard parts.count == 2, resolved.path.contains("/files/") else { return nil }
        let path = RemoteMedia.address(parts[0], parts[1])
        guard let url = URL(string: path, relativeTo: server)?.absoluteURL else { return nil }
        return Address(key: path, url: url, isOwn: true)
    }

    // MARK: Reading

    /// The file for an address used in an entry, downloading it if needed.
    public func file(for src: String, size: MediaSize = .original) async throws -> URL {
        if let cached = try cachedFile(for: src, size: size) { return cached }
        guard let address = Self.address(try store.resolvingUploads(src), server: server)?.sized(size) else { throw MediaError.unavailable }
        let url = try await download(address)
        try evict()
        return url
    }

    /// The file if it is on this device already. It counts as looked at.
    public func cachedFile(for src: String, size: MediaSize = .original) throws -> URL? {
        var src = src
        if src.hasPrefix(PendingMedia.scheme) {
            if let uploaded = try store.uploadedAddress(src) {
                src = uploaded
            } else {
                guard let id = PendingMedia.ids(in: src).first, let media = try store.pendingMedia(id) else { throw MediaError.unavailable }
                let name = src.hasSuffix("/poster") ? media.poster : src.hasSuffix("/live") ? media.live : media.file
                let url = pendingFolder.appendingPathComponent(name)
                guard !name.isEmpty, FileManager.default.fileExists(atPath: url.path) else { throw MediaError.unavailable }
                return url
            }
        }
        guard let address = Self.address(src, server: server) else { throw MediaError.unavailable }
        // Anything at least as large as asked for will do.
        for candidate in [address.sized(size), size == .thumbnail ? address.sized(.medium) : address, address] {
            if let url = try lookUp(candidate.key) { return url }
        }
        return nil
    }

    private func lookUp(_ key: String) throws -> URL? {
        guard let name = try store.database.query("SELECT file FROM media_cache WHERE key = ?", key, map: { $0.string(0) }).first else { return nil }
        let url = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            try store.database.execute("DELETE FROM media_cache WHERE key = ?", key)
            return nil
        }
        try store.database.execute("UPDATE media_cache SET accessed = ? WHERE key = ?", now().timeIntervalSince1970, key)
        return url
    }

    private func download(_ address: Address, accessed: Date? = nil) async throws -> URL {
        if let running = downloads[address.key] { return try await running.value }
        let task = Task { () throws -> URL in
            let (temporary, type) = try await fetch(address.url)
            defer { try? FileManager.default.removeItem(at: temporary) }
            // A login page of some Wi-Fi network, say, is no picture.
            guard !type.hasPrefix("text/"), type != "application/json" else { throw MediaError.unavailable }
            return try self.keep(temporary, key: address.key, accessed: accessed ?? self.now())
        }
        downloads[address.key] = task
        defer { downloads[address.key] = nil }
        return try await task.value
    }

    /// Moves a file into the cache.
    private func keep(_ file: URL, key: String, accessed: Date) throws -> URL {
        let suffix = URL(fileURLWithPath: key.split(separator: "?").first.map(String.init) ?? key).pathExtension
        let name = UUID().uuidString + (suffix.isEmpty || suffix.count > 5 ? "" : ".\(suffix)")
        let target = folder.appendingPathComponent(name)
        try FileManager.default.moveItem(at: file, to: target)
        let size = (try FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.intValue ?? 0
        try store.database.transaction {
            for old in try store.database.query("SELECT file FROM media_cache WHERE key = ?", key, map: { $0.string(0) }) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(old))
            }
            try store.database.execute("INSERT OR REPLACE INTO media_cache(key, file, size, accessed) VALUES(?, ?, ?, ?)",
                                       key, name, size, accessed.timeIntervalSince1970)
            try store.database.execute("INSERT OR IGNORE INTO media_seen(key) VALUES(?)", key)
        }
        return target
    }

    // MARK: Adding and uploading

    /// Records files the caller put into `pendingFolder` as media to upload.
    public func add(_ media: PendingMedia) throws { try store.addPendingMedia(media, now: now()) }

    /// Once uploaded, the local files are the first cached copies.
    func adopt(_ media: PendingMedia, as remote: RemoteMedia) throws {
        try store.markUploaded(media.id, src: remote.src, poster: remote.posterSrc, live: remote.liveSrc)
        for (name, address) in [(media.file, remote.src), (media.poster, remote.posterSrc), (media.live, remote.liveSrc)]
        where !name.isEmpty {
            let file = pendingFolder.appendingPathComponent(name)
            if address.isEmpty {
                try? FileManager.default.removeItem(at: file)
            } else {
                _ = try? keep(file, key: address, accessed: now())
            }
        }
        try evict()
    }

    func removeOrphans() throws {
        for media in try store.orphanedMedia(olderThan: now().addingTimeInterval(-86_400)) {
            for name in [media.file, media.poster, media.live] where !name.isEmpty {
                try? FileManager.default.removeItem(at: pendingFolder.appendingPathComponent(name))
            }
            try store.removePendingMedia(media.id)
        }
    }

    // MARK: Limits

    public struct Usage: Equatable, Sendable {
        public var bytes = 0
        public var count = 0
        public var pendingBytes = 0
        public init() {}
    }

    public func usage() -> Usage {
        var usage = Usage()
        if let (bytes, count) = try? store.database.query("SELECT COALESCE(SUM(size), 0), COUNT(*) FROM media_cache", map: { ($0.int(0), $0.int(1)) }).first {
            usage.bytes = bytes
            usage.count = count
        }
        for file in (try? FileManager.default.contentsOfDirectory(at: pendingFolder, includingPropertiesForKeys: [.fileSizeKey])) ?? [] {
            usage.pendingBytes += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return usage
    }

    /// Files handed out a moment ago may not have been opened yet.
    private static let grace: TimeInterval = 30

    /// Removes what the policy no longer allows: first what was not looked at
    /// for too long, then the longest unseen until the rest fits.
    public func evict() throws {
        let now = now()
        if let days = policy.maximumAgeDays {
            try remove(where: "accessed < ?", now.addingTimeInterval(-Double(days) * 86_400).timeIntervalSince1970)
        }
        guard let maximum = policy.maximumBytes else { return }
        var total = usageBytes()
        guard total > maximum else { return }
        let oldest = try store.database.query("SELECT key, size FROM media_cache WHERE accessed < ? ORDER BY accessed",
                                              now.addingTimeInterval(-Self.grace).timeIntervalSince1970) { ($0.string(0), $0.int(1)) }
        for (key, size) in oldest {
            guard total > maximum else { break }
            try remove(where: "key = ?", key)
            total -= size
        }
    }

    private func usageBytes() -> Int {
        (try? store.database.query("SELECT COALESCE(SUM(size), 0) FROM media_cache", map: { $0.int(0) }).first) ?? 0
    }

    private func largestFile() -> Int {
        (try? store.database.query("SELECT COALESCE(MAX(size), 0) FROM media_cache", map: { $0.int(0) }).first) ?? 0
    }

    private func remove(where condition: String, _ argument: Any) throws {
        for name in try store.database.query("SELECT file FROM media_cache WHERE \(condition)", argument, map: { $0.string(0) }) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        try store.database.execute("DELETE FROM media_cache WHERE \(condition)", argument)
    }

    /// Removes every cached copy. Media waiting to be uploaded stays.
    public func clear() throws { try remove(where: "size >= ?", 0) }

    /// Downloads pictures of the newest entries ahead of time, until the cache
    /// is nearly full. What was downloaded once and removed again (by a limit
    /// or by hand) is not fetched again before someone opens it. Videos are
    /// only downloaded when played; their posters are included here.
    public func prefetch() async {
        guard let entries = try? store.summaries() else { return }
        var queue: [Address] = []
        for tag in entries.flatMap(\.media) {
            guard let picture = tag.picture, !picture.hasPrefix(PendingMedia.scheme),
                  let address = Self.address(picture, server: server)?.sized(.medium),
                  !queue.contains(address), !isKnown(address.key) else { continue }
            queue.append(address)
        }
        let started = now()
        await withTaskGroup(of: Void.self) { group in
            for (index, address) in queue.enumerated() {
                if index >= 3 { await group.next() }
                if Task.isCancelled { break }
                // Up to two others are still arriving; they need room as well.
                if let maximum = policy.maximumBytes,
                   usageBytes() + min(index, 2) * largestFile() >= maximum / 10 * 9 { break }
                // Newest entries count as seen last, so they also go last.
                let accessed = started.addingTimeInterval(-Double(index))
                group.addTask { _ = try? await self.download(address, accessed: accessed) }
            }
        }
        try? evict()
    }

    private func isKnown(_ key: String) -> Bool {
        (try? store.database.query("SELECT 1 FROM media_seen WHERE key = ?", key) { $0.int(0) }.first) != nil
    }
}

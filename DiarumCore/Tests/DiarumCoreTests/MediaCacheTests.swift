import XCTest
@testable import DiarumCore

/// Answers every request with 100 bytes and counts them.
final class StubDownloads: @unchecked Sendable {
    var type = "image/jpeg"
    private var urls: [String] = []
    private let lock = NSLock()

    var requests: [String] { lock.withLock { urls } }

    func fetch(_ url: URL) throws -> (file: URL, type: String) {
        lock.withLock { urls.append(url.absoluteString) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(count: 100).write(to: file)
        return (file, type)
    }
}

final class Clock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(days: Double) { date += days * 86_400 }
}

final class MediaCacheTests: XCTestCase {
    private let clock = Clock()
    private var downloads: StubDownloads!
    private var store: LocalStore!
    private var cache: MediaCache!

    override func setUp() async throws {
        downloads = StubDownloads()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("diarum-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try LocalStore(path: folder.appendingPathComponent("db").path)
        let clock = clock, downloads = downloads!
        cache = try MediaCache(store: store, server: URL(string: "https://d.test")!, folder: folder.appendingPathComponent("c"),
                               pendingFolder: folder.appendingPathComponent("p"), fetch: { try downloads.fetch($0) }, now: { clock.date })
        await cache.setPolicy(MediaPolicy(maximumBytes: nil, maximumAgeDays: nil))
    }

    private func src(_ n: Int) -> String { "/api/v1/files/media/r\(n)/a.jpg" }
    private func cached(_ n: Int) async throws -> Bool { try await cache.cachedFile(for: src(n)) != nil }

    func testAddresses() {
        let server = URL(string: "https://d.test")!
        func key(_ src: String, _ size: MediaSize = .original) -> String? { MediaCache.address(src, server: server)?.sized(size).key }
        XCTAssertEqual(key("/api/v1/files/media/r1/a.b.jpg", .medium), "/api/v1/files/media/r1/a.b.md.jpg")
        XCTAssertEqual(key("https://d.test/api/files/media/c1/r1/a.png?thumb=1", .thumbnail), "/api/v1/files/media/r1/a.th.png")
        XCTAssertEqual(key("/api/v1/files/media/r1/a.gif", .medium), "/api/v1/files/media/r1/a.gif")
        XCTAssertEqual(key("/api/v1/files/media/r1/%E5%9B%BE%201.jpg"), "/api/v1/files/media/r1/%E5%9B%BE%201.jpg")
        XCTAssertEqual(key("https://else.where/x.jpg?a=1", .medium), "https://else.where/x.jpg?a=1")
        XCTAssertNil(key("file:///etc/passwd"))
        XCTAssertNil(key("/api/v1/auth/logout"))
    }

    func testLeastRecentlyViewedGoesFirst() async throws {
        for n in 1...4 { clock.advance(days: 1); _ = try await cache.file(for: src(n)) }
        clock.advance(days: 1)
        _ = try await cache.file(for: src(1)) // looked at again, not downloaded again
        XCTAssertEqual(downloads.requests.count, 4)
        clock.advance(days: 1)
        await cache.setPolicy(MediaPolicy(maximumBytes: 250, maximumAgeDays: nil))
        let bytes = await cache.usage().bytes
        XCTAssertEqual(bytes, 200)
        let kept = [try await cached(1), try await cached(2), try await cached(3), try await cached(4)]
        XCTAssertEqual(kept, [true, false, false, true])
        // What was removed comes back when opened.
        _ = try await cache.file(for: src(2))
        XCTAssertEqual(downloads.requests.count, 5)
    }

    func testUnseenForTooLongIsRemoved() async throws {
        _ = try await cache.file(for: src(1))
        _ = try await cache.file(for: src(2))
        clock.advance(days: 20)
        _ = try await cache.file(for: src(2))
        clock.advance(days: 20)
        await cache.setPolicy(MediaPolicy(maximumBytes: nil, maximumAgeDays: 30))
        let kept = [try await cached(1), try await cached(2)]
        XCTAssertEqual(kept, [false, true])
    }

    func testPrefetchStaysWithinTheLimitAndDoesNotRepeat() async throws {
        for n in 1...9 { try store.save("2026-01-0\(n)", EntryContent(html: "<img src=\"\(src(n))\">")) }
        await cache.setPolicy(MediaPolicy(maximumBytes: 600, maximumAgeDays: nil))
        await cache.prefetch()
        let usage = await cache.usage()
        XCTAssertTrue((300...600).contains(usage.bytes), "\(usage.bytes)")
        // The newest entries were fetched.
        let newest = try await cache.cachedFile(for: src(9), size: .medium)
        XCTAssertNotNil(newest)
        try await cache.clear()
        let before = Set(downloads.requests)
        await cache.prefetch()
        XCTAssertEqual(downloads.requests.count, Set(downloads.requests).count, "nothing is fetched twice")
        XCTAssertTrue(before.isSubset(of: downloads.requests))
    }

    func testPendingMediaIsNeverRemovedWhileUsed() async throws {
        let photo = PendingMedia(id: "abc-1", name: "p.jpg", mime: "image/jpeg", isVideo: false, file: "p.jpg")
        let unused = PendingMedia(id: "abc-2", name: "q.jpg", mime: "image/jpeg", isVideo: false, file: "q.jpg")
        for media in [photo, unused] {
            try Data(count: 1000).write(to: cache.pendingFolder.appendingPathComponent(media.file))
            try await cache.add(media)
        }
        try store.save("2026-01-01", EntryContent(html: DiaryDocument(blocks: [Block(.media(photo.tag))]).html))
        clock.advance(days: 400)
        await cache.setPolicy(MediaPolicy(maximumBytes: 0, maximumAgeDays: 1))
        try await cache.clear()
        try await cache.removeOrphans()
        let kept = try await cache.cachedFile(for: photo.src)
        XCTAssertNotNil(kept)
        do { _ = try await cache.cachedFile(for: unused.src); XCTFail("orphan kept") } catch {}
    }

    func testErrorPagesAreNotCached() async throws {
        downloads.type = "text/html"
        do { _ = try await cache.file(for: src(1)); XCTFail("cached a login page") } catch {}
        let count = await cache.usage().count
        XCTAssertEqual(count, 0)
    }
}

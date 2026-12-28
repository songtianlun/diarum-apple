import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DiarumCore

/// A server in memory with the rules of the real one.
actor FakeServer: SyncServer {
    var entries: [String: RemoteEntry] = [:]
    var uploads = 0
    var failure: APIError?
    /// Runs before a push is handled, to interleave other edits.
    var beforePush: (@Sendable () async throws -> Void)?
    /// Loses the answer of the next push after handling it.
    var loseAnswer = false
    private var clock = 0

    func set(_ date: String, _ html: String?, mood: String = "") {
        clock += 1
        entries[date] = html.map { RemoteEntry(date: date, content: $0, mood: mood, weather: "", updated: "v\(clock)") }
    }
    func fail(_ error: APIError?) { failure = error }
    func loseNextAnswer() { loseAnswer = true }
    func onPush(_ action: (@Sendable () async throws -> Void)?) { beforePush = action }

    func manifest(cursor: String) async throws -> Manifest {
        if let failure { throw failure }
        let current = entries.values.map { "\($0.date)\($0.updated)" }.sorted().joined()
        return Manifest(cursor: current, unchanged: cursor == current,
                        entries: entries.values.map { .init(date: $0.date, updated: $0.updated) })
    }
    func pull(_ dates: [String]) async throws -> [RemoteEntry] {
        if let failure { throw failure }
        return dates.compactMap { entries[$0] }
    }
    func push(date: String, base: String, content: EntryContent, deleted: Bool) async throws -> PushResult {
        if let failure { throw failure }
        if let action = beforePush { beforePush = nil; try await action() }
        let current = entries[date]
        if !deleted, let current, current.entryContent == content { return .saved(current) }
        if deleted, current == nil { return .saved(nil) }
        guard (current?.updated ?? "") == base else { return .conflict(current) }
        clock += 1
        entries[date] = deleted ? nil : RemoteEntry(date: date, content: content.html, mood: content.mood, weather: content.weather, updated: "v\(clock)")
        if loseAnswer { loseAnswer = false; throw APIError.offline }
        return .saved(entries[date])
    }
    func upload(_ media: PendingMedia, folder: URL) async throws -> RemoteMedia {
        if let failure { throw failure }
        _ = try Data(contentsOf: folder.appendingPathComponent(media.file))
        uploads += 1
        return RemoteMedia(id: "m\(uploads)", file: media.file, live: nil, poster: media.poster.isEmpty ? nil : media.poster)
    }
}

struct Device {
    let store: LocalStore
    let media: MediaCache
    let engine: SyncEngine
    let folder: URL

    init(_ server: SyncServer, url: URL = URL(string: "https://diary.test")!) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("diarum-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try LocalStore(path: folder.appendingPathComponent("db").path)
        media = try MediaCache(store: store, server: url, folder: folder.appendingPathComponent("cache"), pendingFolder: folder.appendingPathComponent("pending"))
        engine = SyncEngine(store: store, media: media, server: server)
    }

    func addPhoto(_ data: Data = Data("photo".utf8)) async throws -> PendingMedia {
        let photo = PendingMedia(id: UUID().uuidString, name: "p.jpg", mime: "image/jpeg", isVideo: false, file: "\(UUID().uuidString).jpg")
        try data.write(to: media.pendingFolder.appendingPathComponent(photo.file))
        try await media.add(photo)
        return photo
    }
}

final class SyncTests: XCTestCase {
    let day = "2026-12-27"

    private func html(_ device: Device, _ date: String = "2026-12-27") throws -> String? { try device.store.entry(date)?.html }

    func testEditsTravelBetweenDevices() async throws {
        let server = FakeServer()
        let a = try Device(server), b = try Device(server)
        try a.store.save(day, EntryContent(html: "<p>hello</p>", mood: "😊", weather: "☀️"))
        XCTAssertEqual(a.store.unsentCount, 1)
        for device in [a, b] { let state = await device.engine.sync(); XCTAssertEqual(state, .idle) }
        XCTAssertEqual(try b.store.entry(day), EntryContent(html: "<p>hello</p>", mood: "😊", weather: "☀️"))
        XCTAssertEqual(a.store.unsentCount, 0)

        try b.store.delete(day)
        XCTAssertNil(try b.store.entry(day))
        await b.engine.sync()
        await a.engine.sync()
        XCTAssertNil(try a.store.entry(day))
        XCTAssertTrue(try a.store.summaries().isEmpty)
    }

    func testBothSidesEditedIsMerged() async throws {
        let server = FakeServer()
        let a = try Device(server), b = try Device(server)
        try a.store.save(day, EntryContent(html: "<p>one</p><p>two</p>"))
        await a.engine.sync()
        await b.engine.sync()
        try a.store.save(day, EntryContent(html: "<p>ONE</p><p>two</p>"))
        try b.store.save(day, EntryContent(html: "<p>one</p><p>two</p><p>three</p>"))
        await a.engine.sync()
        await b.engine.sync()
        await a.engine.sync()
        for device in [a, b] {
            XCTAssertEqual(try html(device), "<p>ONE</p><p>two</p><p>three</p>")
            XCTAssertEqual(device.store.unsentCount, 0)
        }
    }

    func testOfflineEditsWait() async throws {
        let server = FakeServer()
        let a = try Device(server)
        await server.fail(.offline)
        try a.store.save(day, EntryContent(html: "<p>on the train</p>"))
        var state = await a.engine.sync()
        XCTAssertEqual(state, .offline)
        await server.fail(.unauthorized)
        state = await a.engine.sync()
        XCTAssertEqual(state, .signedOut)
        XCTAssertEqual(try html(a), "<p>on the train</p>")
        await server.fail(nil)
        state = await a.engine.sync()
        XCTAssertEqual(state, .idle)
        let sent = await server.entries[day]?.content
        XCTAssertEqual(sent, "<p>on the train</p>")
    }

    func testLostAnswerDoesNotDuplicate() async throws {
        let server = FakeServer()
        let a = try Device(server)
        try a.store.save(day, EntryContent(html: "<p>x</p>"))
        await server.loseNextAnswer()
        await a.engine.sync()
        XCTAssertEqual(a.store.unsentCount, 1)
        // Even with more typed before the retry.
        try a.store.save(day, EntryContent(html: "<p>x</p><p>y</p>"))
        await a.engine.sync()
        let sent = await server.entries[day]?.content
        XCTAssertEqual(sent, "<p>x</p><p>y</p>")
        XCTAssertEqual(a.store.unsentCount, 0)
    }

    func testEditWhileSendingStaysUnsentThenGoes() async throws {
        let server = FakeServer()
        let a = try Device(server)
        try a.store.save(day, EntryContent(html: "<p>first</p>"))
        let store = a.store, day = day
        await server.onPush { try store.save(day, EntryContent(html: "<p>first</p><p>second</p>")) }
        await a.engine.sync()
        XCTAssertEqual(try html(a), "<p>first</p><p>second</p>")
        XCTAssertEqual(a.store.unsentCount, 1)
        await a.engine.sync()
        let sent = await server.entries[day]?.content
        XCTAssertEqual(sent, "<p>first</p><p>second</p>")
    }

    func testDeleteAgainstEdit() async throws {
        let server = FakeServer()
        let a = try Device(server)
        await server.set(day, "<p>x</p>")
        await a.engine.sync()
        // Deleted there, edited here: the edit survives.
        await server.set(day, nil)
        try a.store.save(day, EntryContent(html: "<p>x!</p>"))
        await a.engine.sync()
        var remote = await server.entries[day]?.content
        XCTAssertEqual(remote, "<p>x!</p>")
        // Edited there, deleted here: again.
        await server.set(day, "<p>x!!</p>")
        try a.store.delete(day)
        await a.engine.sync()
        XCTAssertEqual(try html(a), "<p>x!!</p>")
        remote = await server.entries[day]?.content
        XCTAssertEqual(remote, "<p>x!!</p>")
    }

    func testEntryClearedBeforeItWasEverSent() async throws {
        let server = FakeServer()
        let a = try Device(server)
        try a.store.save(day, EntryContent())
        XCTAssertEqual(a.store.unsentCount, 0)
        try a.store.save(day, EntryContent(html: "<p>oops</p>"))
        try a.store.save(day, EntryContent(html: "<p></p>"))
        await a.engine.sync()
        XCTAssertEqual(a.store.unsentCount, 0)
        let count = await server.entries.count
        XCTAssertEqual(count, 0)
    }

    func testSyncDuringEditingIsMergedIntoTheNextSave() throws {
        let store = try Device(FakeServer()).store
        let opened = EntryContent(html: "<p>a</p>")
        try store.applyRemote(day, RemoteEntry(date: day, content: "<p>a</p>", mood: "", weather: "", updated: "1"))
        try store.applyRemote(day, RemoteEntry(date: day, content: "<p>a</p><p>remote</p>", mood: "", weather: "", updated: "2"))
        let first = EntryContent(html: "<p>top</p><p>a</p>")
        XCTAssertEqual(try store.save(day, first, editedFrom: opened).html, "<p>top</p><p>a</p><p>remote</p>")
        // The editor still shows its own text and goes on from there.
        XCTAssertEqual(try store.save(day, EntryContent(html: "<p>top!</p><p>a</p>"), editedFrom: first).html, "<p>top!</p><p>a</p><p>remote</p>")
    }

    func testPhotosAreUploadedBeforeTheirEntry() async throws {
        let server = FakeServer()
        let a = try Device(server)
        let photo = try await a.addPhoto()
        try a.store.save(day, EntryContent(html: DiaryDocument(blocks: [Block(.media(photo.tag))]).html))
        let before = try await a.media.file(for: photo.src)
        XCTAssertEqual(try Data(contentsOf: before), Data("photo".utf8))
        await a.engine.sync()
        let sent = await server.entries[day]!.content
        XCTAssertFalse(sent.contains(PendingMedia.scheme))
        XCTAssertTrue(sent.contains("/api/v1/files/media/m1/"))
        // Served from the device under both addresses, without a download.
        for src in [photo.src, DiaryDocument(html: sent).media[0].src] {
            let file = try await a.media.file(for: src, size: .medium)
            XCTAssertEqual(try Data(contentsOf: file), Data("photo".utf8))
        }
        // An editor still holding the local address does not send it again.
        try a.store.save(day, EntryContent(html: DiaryDocument(blocks: [Block(.media(photo.tag)), Block(.paragraph, text: "more")]).html))
        await a.engine.sync()
        let uploads = await server.uploads
        XCTAssertEqual(uploads, 1)
        let final = await server.entries[day]!.content
        XCTAssertEqual(final, sent + "<p>more</p>")
    }

    func testOneRefusedEntryDoesNotBlockOthers() async throws {
        let server = FakeServer()
        let a = try Device(server)
        let photo = try await a.addPhoto()
        try FileManager.default.removeItem(at: a.media.pendingFolder.appendingPathComponent(photo.file))
        try a.store.save("2026-12-28", EntryContent(html: DiaryDocument(blocks: [Block(.media(photo.tag))]).html))
        try a.store.save(day, EntryContent(html: "<p>fine</p>"))
        let state = await a.engine.sync()
        guard case .failed = state else { return XCTFail("\(state)") }
        let sent = await server.entries
        XCTAssertEqual(Array(sent.keys), [day])
        XCTAssertEqual(a.store.unsentCount, 1)
    }

    /// Two devices editing at random always end up equal, with nothing unsent.
    func testRandomEditingConverges() async throws {
        var generator = SeededGenerator(state: 42)
        let server = FakeServer()
        let devices = [try Device(server), try Device(server)]
        for step in 0..<150 {
            let device = devices[Int.random(in: 0...1, using: &generator)]
            let date = "2026-01-0\(Int.random(in: 1...3, using: &generator))"
            switch Int.random(in: 0...5, using: &generator) {
            case 0...2:
                var lines = DiaryDocument(html: try device.store.entry(date)?.html ?? "").blocks
                lines.insert(Block(.paragraph, text: "s\(step)"), at: Int.random(in: 0...lines.count, using: &generator))
                if lines.count > 4 { lines.removeLast() }
                try device.store.save(date, EntryContent(html: DiaryDocument(blocks: lines).html))
            case 3: try device.store.delete(date)
            default: await device.engine.sync()
            }
        }
        for _ in 0..<2 { for device in devices { await device.engine.sync() } }
        for date in ["2026-01-01", "2026-01-02", "2026-01-03"] {
            let remote = await server.entries[date]?.content
            for device in devices { XCTAssertEqual(try html(device, date), remote) }
        }
        XCTAssertEqual(devices.map(\.store.unsentCount), [0, 0])
    }

    func testSearch() throws {
        let store = try Device(FakeServer()).store
        try store.save("2026-01-01", EntryContent(html: "<p>去<strong>西湖</strong>散步</p><p>Café au lait</p>"))
        try store.save("2026-01-02", EntryContent(html: "<p>nothing</p>"))
        XCTAssertEqual(try store.search("西湖 cafe").map(\.date), ["2026-01-01"])
        XCTAssertTrue(try store.search("strong").isEmpty)
        XCTAssertTrue(try store.search("  ").isEmpty)
    }

    func testServerAddressInput() {
        for (input, expected) in [("diary.example.com", "https://diary.example.com"), ("192.168.1.5:8090", "http://192.168.1.5:8090"),
                                  ("nas.local:8090/", "http://nas.local:8090"), (" https://a.b/login?x=1#y ", "https://a.b"),
                                  ("http://a.b", "http://a.b")] {
            XCTAssertEqual(APIClient.serverURL(from: input)?.absoluteString, expected)
        }
        for input in ["", "ftp://a.b", "https://"] { XCTAssertNil(APIClient.serverURL(from: input)) }
    }
}

import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DiarumCore

/// Runs against a real server when DIARUM_TEST_SERVER is set (and otherwise
/// skips). Every test registers its own account.
final class LiveServerTests: XCTestCase {
    private var server: URL!

    override func setUpWithError() throws {
        guard let address = ProcessInfo.processInfo.environment["DIARUM_TEST_SERVER"] else {
            throw XCTSkip("DIARUM_TEST_SERVER is not set")
        }
        server = URL(string: address)
    }

    private func signIn() async throws -> APIClient {
        let name = "t" + UUID().uuidString.prefix(8).lowercased()
        var request = URLRequest(url: server.appendingPathComponent("api/v1/auth/register"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["username": name, "email": "\(name)@example.com", "password": "password1", "passwordConfirm": "password1"])
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let session = try await APIClient(server: server).signIn(identity: name, password: "password1")
        XCTAssertEqual(session.user.username, name)
        return APIClient(server: server, token: session.token)
    }

    // A 1x1 PNG.
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    func testSignInErrors() async throws {
        let client = APIClient(server: server)
        let options = try await client.signInOptions()
        XCTAssertEqual(options.oidc?.enabled, false)
        do { _ = try await client.signIn(identity: "nobody", password: "wrong"); XCTFail("signed in") } catch { XCTAssertEqual(error as? APIError, .unauthorized) }
        do { _ = try await APIClient(server: server, token: "bad").manifest(cursor: ""); XCTFail("no error") } catch { XCTAssertEqual(error as? APIError, .unauthorized) }
        do { _ = try await APIClient(server: URL(string: "http://127.0.0.1:9")!).signInOptions(); XCTFail("no error") } catch { XCTAssertEqual(error as? APIError, .offline) }
    }

    func testTwoDevices() async throws {
        let client = try await signIn()
        let a = try Device(client, url: server), b = try Device(client, url: server)
        let photo = try await a.addPhoto(png)
        let entry = DiaryDocument(blocks: [Block(.heading(1), text: "标题 & <b>"), Block(.media(photo.tag)), Block(.task(level: 0, checked: true), text: "done")])
        try a.store.save("2026-12-27", EntryContent(html: entry.html, mood: "😊", weather: "☀️"))
        var state = await a.engine.sync()
        XCTAssertEqual(state, .idle)
        state = await b.engine.sync()
        XCTAssertEqual(state, .idle)
        let received = try XCTUnwrap(b.store.entry("2026-12-27"))
        XCTAssertEqual(received, try a.store.entry("2026-12-27"))

        // The photo reaches the other device, before anyone opens it.
        await b.media.prefetch()
        let src = DiaryDocument(html: received.html).media[0].src
        let cached = try await b.media.cachedFile(for: src, size: .medium)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(cached)), png)

        // Edits on both sides at once.
        try a.store.save("2026-12-27", EntryContent(html: received.html + "<p>from a</p>", mood: "😊", weather: "☀️"))
        try b.store.save("2026-12-27", EntryContent(html: "<p>from b</p>" + received.html, mood: "😴", weather: "☀️"))
        for device in [a, b, a] { state = await device.engine.sync(); XCTAssertEqual(state, .idle) }
        XCTAssertEqual(try a.store.entry("2026-12-27"), EntryContent(html: "<p>from b</p>" + received.html + "<p>from a</p>", mood: "😴", weather: "☀️"))
        XCTAssertEqual(try a.store.entry("2026-12-27"), try b.store.entry("2026-12-27"))

        try a.store.delete("2026-12-27")
        for device in [a, b] { await device.engine.sync() }
        XCTAssertNil(try b.store.entry("2026-12-27"))
    }

    func testManyEntries() async throws {
        let client = try await signIn()
        let a = try Device(client, url: server), b = try Device(client, url: server)
        for month in 1...6 { for day in 1...28 {
            try a.store.save(String(format: "2025-%02d-%02d", month, day), EntryContent(html: "<p>\(month)/\(day)</p>"))
        } }
        for device in [a, b] { let state = await device.engine.sync(); XCTAssertEqual(state, .idle) }
        XCTAssertEqual(try b.store.summaries().count, 168)
        let options = try await client.emojiOptions("diary.mood_options")
        XCTAssertEqual(options?.first, "😊")
    }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct RemoteEntry: Decodable, Sendable {
    public var date: String
    public var content: String
    public var mood: String
    public var weather: String
    public var updated: String

    public init(date: String, content: String, mood: String, weather: String, updated: String) {
        self.date = date
        self.content = content
        self.mood = mood
        self.weather = weather
        self.updated = updated
    }

    var entryContent: EntryContent { EntryContent(html: content, mood: mood, weather: weather) }
}

public struct RemoteMedia: Decodable, Sendable {
    public var id: String
    public var file: String
    public var live: String?
    public var poster: String?

    static func address(_ id: String, _ file: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/&'()+,;=:@$!*"))
        let encode = { (part: String) in part.addingPercentEncoding(withAllowedCharacters: allowed) ?? part }
        return "/api/v1/files/media/\(encode(id))/\(encode(file))"
    }

    public var src: String { Self.address(id, file) }
    public var posterSrc: String { poster.map { $0.isEmpty ? "" : Self.address(id, $0) } ?? "" }
    public var liveSrc: String { live.map { $0.isEmpty ? "" : Self.address(id, $0) } ?? "" }
}

public struct Manifest: Decodable, Sendable {
    public struct Version: Decodable, Sendable {
        public var date: String
        public var updated: String
    }
    public var cursor: String
    public var unchanged: Bool
    public var entries: [Version]?
}

public enum PushResult: Sendable {
    case saved(RemoteEntry?)
    /// The entry changed on the server; this is its state there now.
    case conflict(RemoteEntry?)
}

public enum APIError: Error, Equatable {
    case unauthorized
    /// The server answered, but has no sync endpoints (or is no Diarum).
    case unsupportedServer
    case rejected(status: Int, message: String)
    case server(status: Int)
    case offline
}

/// The server as the sync engine sees it; tests replace it.
public protocol SyncServer: Sendable {
    func manifest(cursor: String) async throws -> Manifest
    func pull(_ dates: [String]) async throws -> [RemoteEntry]
    func push(date: String, base: String, content: EntryContent, deleted: Bool) async throws -> PushResult
    func upload(_ media: PendingMedia, folder: URL) async throws -> RemoteMedia
}

public struct User: Codable, Sendable, Equatable {
    public var id: String
    public var username: String
    public var email: String
}

public struct Session: Codable, Sendable, Equatable {
    public var server: URL
    public var token: String
    public var user: User

    public init(server: URL, token: String, user: User) {
        self.server = server
        self.token = token
        self.user = user
    }
}

public struct SignInOptions: Decodable, Sendable {
    public struct Provider: Decodable, Sendable {
        public var enabled: Bool
        public var name: String?
    }
    public var passwordLogin: String?
    public var oidc: Provider?
}

public final class APIClient: SyncServer {
    public let server: URL
    let token: String
    private let session: URLSession

    public init(server: URL, token: String = "", session: URLSession? = nil) {
        self.server = server
        self.token = token
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 60 * 60
            self.session = URLSession(configuration: configuration)
        }
    }

    /// The server address from what someone typed: https unless they said
    /// otherwise, or the host is plainly on the local network.
    public static func serverURL(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            let host = text.split(whereSeparator: { $0 == "/" || $0 == ":" }).first.map(String.init) ?? ""
            let numbers = host.split(separator: ".").compactMap { Int($0) }
            let isIP = numbers.count == 4 && host.split(separator: ".").count == 4
            text = (host == "localhost" || host.hasSuffix(".local") || isIP ? "http://" : "https://") + text
        }
        guard var components = URLComponents(string: text), let host = components.host, !host.isEmpty,
              components.scheme == "https" || components.scheme == "http" else { return nil }
        components.path = ""
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.url
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], json: [String: Any]? = nil) throws -> URLRequest {
        var components = URLComponents(url: server, resolvingAgainstBaseURL: false)!
        components.path = "/api/v1/" + path
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func send(_ request: URLRequest, uploading file: URL? = nil, accepting extra: Int? = nil) async throws -> (Data, Int) {
        let data: Data, response: URLResponse
        do {
            if let file {
                (data, response) = try await session.upload(for: request, fromFile: file)
            } else {
                (data, response) = try await session.data(for: request)
            }
        } catch {
            try Task.checkCancellation()
            throw APIError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == extra || (200..<300).contains(status) { return (data, status) }
        switch status {
        case 401: throw APIError.unauthorized
        case 500...: throw APIError.server(status: status)
        default:
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw APIError.rejected(status: status, message: message ?? "HTTP \(status)")
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw APIError.unsupportedServer }
    }

    // MARK: Signing in

    public func signInOptions() async throws -> SignInOptions {
        do {
            return try decode(SignInOptions.self, try await send(request("GET", "auth/config")).0)
        } catch APIError.rejected(status: 404, _) {
            throw APIError.unsupportedServer
        }
    }

    private struct SignInReply: Decodable {
        var token: String
        var record: User
    }

    public func signIn(identity: String, password: String) async throws -> Session {
        let body = ["usernameOrEmail": identity, "password": password]
        let reply = try decode(SignInReply.self, try await send(request("POST", "auth/login", json: body)).0)
        return Session(server: server, token: reply.token, user: reply.record)
    }

    /// Finishes single sign-on with the cookies the browser was left with.
    public func exchangeSingleSignOn(cookies: [HTTPCookie]) async throws -> Session {
        var request = try request("POST", "auth/oidc/exchange")
        for (name, value) in HTTPCookie.requestHeaderFields(with: cookies) { request.setValue(value, forHTTPHeaderField: name) }
        let reply = try decode(SignInReply.self, try await send(request).0)
        return Session(server: server, token: reply.token, user: reply.record)
    }

    /// The user's own mood or weather choices ("diary.mood_options"); nil if
    /// they use the defaults.
    public func emojiOptions(_ key: String) async throws -> [String]? {
        let (data, _) = try await send(request("GET", "settings/\(key)"))
        let value = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["value"] as? [String]
        let options = (value ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return options.isEmpty ? nil : options
    }

    // MARK: Syncing

    public func manifest(cursor: String) async throws -> Manifest {
        do {
            return try decode(Manifest.self, try await send(request("GET", "sync/manifest", query: [URLQueryItem(name: "cursor", value: cursor)])).0)
        } catch APIError.rejected(status: 404, _) {
            throw APIError.unsupportedServer
        }
    }

    public func pull(_ dates: [String]) async throws -> [RemoteEntry] {
        struct Reply: Decodable { var entries: [RemoteEntry] }
        return try decode(Reply.self, try await send(request("POST", "sync/pull", json: ["dates": dates])).0).entries
    }

    public func push(date: String, base: String, content: EntryContent, deleted: Bool) async throws -> PushResult {
        struct Reply: Decodable { var entry: RemoteEntry? }
        let body: [String: Any] = ["date": date, "base": base, "content": content.html, "mood": content.mood, "weather": content.weather, "deleted": deleted]
        let (data, status) = try await send(request("POST", "sync/push", json: body), accepting: 409)
        let entry = try decode(Reply.self, data).entry
        return status == 409 ? .conflict(entry) : .saved(entry)
    }

    public func upload(_ media: PendingMedia, folder: URL) async throws -> RemoteMedia {
        let boundary = "diarum-\(UUID().uuidString)"
        // Built on disk: a video may be far larger than what fits in memory.
        let body = FileManager.default.temporaryDirectory.appendingPathComponent(boundary)
        defer { try? FileManager.default.removeItem(at: body) }
        _ = FileManager.default.createFile(atPath: body.path, contents: nil)
        let output = try FileHandle(forWritingTo: body)
        func part(_ header: String) throws { try output.write(contentsOf: Data("--\(boundary)\r\n\(header)\r\n\r\n".utf8)) }
        func file(_ field: String, _ stored: String, name: String, mime: String) throws {
            let safe = name.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\r", with: "_").replacingOccurrences(of: "\n", with: "_")
            try part("Content-Disposition: form-data; name=\"\(field)\"; filename=\"\(safe)\"\r\nContent-Type: \(mime)")
            let input = try FileHandle(forReadingFrom: folder.appendingPathComponent(stored))
            defer { try? input.close() }
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { try output.write(contentsOf: chunk) }
            try output.write(contentsOf: Data("\r\n".utf8))
        }
        try file("file", media.file, name: media.name, mime: media.mime)
        if !media.poster.isEmpty { try file("poster", media.poster, name: "poster.jpg", mime: "image/jpeg") }
        if !media.live.isEmpty { try file("live", media.live, name: "live.mov", mime: "video/quicktime") }
        try output.write(contentsOf: Data("--\(boundary)--\r\n".utf8))
        try output.close()

        var request = try request("POST", "media")
        request.timeoutInterval = 60 * 60
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        return try decode(RemoteMedia.self, try await send(request, uploading: body).0)
    }
}

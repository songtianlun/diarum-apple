import Foundation

/// What lists show of an entry, without its content.
public struct EntrySummary: Identifiable, Hashable, Sendable {
    public var date: String
    public var mood: String
    public var weather: String
    public var excerpt: String
    public var words: Int
    public var media: [MediaTag]
    public var needsUpload: Bool
    public var id: String { date }
}

/// An edit waiting to be sent.
struct PendingEntry {
    var date: String
    var content: EntryContent
    var deleted: Bool
    var baseVersion: String
    var sequence: Int
}

/// A photo or video added on this device that the server does not have yet.
public struct PendingMedia: Hashable, Sendable {
    public var id: String
    public var name: String
    public var mime: String
    public var isVideo: Bool
    /// File names within the pending folder.
    public var file: String
    public var poster: String
    public var live: String

    public init(id: String, name: String, mime: String, isVideo: Bool, file: String, poster: String = "", live: String = "") {
        self.id = id
        self.name = name
        self.mime = mime
        self.isVideo = isVideo
        self.file = file
        self.poster = poster
        self.live = live
    }

    public static let scheme = "diarum-local"
    public var src: String { "\(Self.scheme)://\(id)" }
    public var posterSrc: String? { poster.isEmpty ? nil : src + "/poster" }
    public var liveSrc: String? { live.isEmpty ? nil : src + "/live" }

    public var tag: MediaTag {
        isVideo ? .video(src: src, poster: posterSrc) : .image(src: src, alt: name, live: liveSrc)
    }

    /// The IDs of pending media an entry's HTML refers to.
    static func ids(in html: String) -> [String] {
        var ids: [String] = []
        var rest = html[...]
        while let range = rest.range(of: scheme + "://") {
            rest = rest[range.upperBound...]
            let id = String(rest.prefix { $0.isLetter || $0.isNumber || $0 == "-" })
            if !id.isEmpty, !ids.contains(id) { ids.append(id) }
        }
        return ids
    }
}

/// The diary on this device. Every read and write of the app goes here;
/// syncing happens behind it.
public final class LocalStore: @unchecked Sendable {
    public let database: Database
    /// Called after entries changed, from whatever thread changed them, with
    /// the dates concerned.
    public var onChange: (@Sendable (Set<String>) -> Void)?

    public init(path: String) throws {
        database = try Database(path: path)
        try database.transaction {
            try database.execute("""
            CREATE TABLE IF NOT EXISTS entries (
                date TEXT PRIMARY KEY NOT NULL,
                content TEXT NOT NULL, mood TEXT NOT NULL, weather TEXT NOT NULL,
                deleted INTEGER NOT NULL DEFAULT 0,
                -- The state last agreed with the server, to merge against.
                -- base_version is empty for an entry the server does not have.
                base_content TEXT NOT NULL DEFAULT '', base_mood TEXT NOT NULL DEFAULT '',
                base_weather TEXT NOT NULL DEFAULT '', base_version TEXT NOT NULL DEFAULT '',
                -- sequence grows with every local edit; dirty means some are unsent.
                dirty INTEGER NOT NULL DEFAULT 0, sequence INTEGER NOT NULL DEFAULT 0,
                -- Derived from content, for lists and search.
                plain TEXT NOT NULL, words INTEGER NOT NULL, media TEXT NOT NULL
            )
            """)
            try database.execute("""
            CREATE TABLE IF NOT EXISTS pending_media (
                id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, mime TEXT NOT NULL, is_video INTEGER NOT NULL,
                file TEXT NOT NULL, poster TEXT NOT NULL, live TEXT NOT NULL, created REAL NOT NULL,
                -- The server addresses once uploaded.
                src TEXT NOT NULL DEFAULT '', poster_src TEXT NOT NULL DEFAULT '', live_src TEXT NOT NULL DEFAULT ''
            )
            """)
            try database.execute("""
            CREATE TABLE IF NOT EXISTS media_cache (
                key TEXT PRIMARY KEY NOT NULL, file TEXT NOT NULL, size INTEGER NOT NULL, accessed REAL NOT NULL
            )
            """)
            try database.execute("CREATE INDEX IF NOT EXISTS media_cache_accessed ON media_cache(accessed)")
            try database.execute("CREATE TABLE IF NOT EXISTS media_seen (key TEXT PRIMARY KEY NOT NULL)")
            try database.execute("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)")
        }
    }

    // MARK: Reading

    public func entry(_ date: String) throws -> EntryContent? {
        try database.query("SELECT content, mood, weather FROM entries WHERE date = ? AND deleted = 0", date) {
            EntryContent(html: $0.string(0), mood: $0.string(1), weather: $0.string(2))
        }.first
    }

    private static let summaryColumns = "date, mood, weather, substr(plain, 1, 280), words, media, dirty"

    private func summary(_ row: Database.Row) -> EntrySummary {
        EntrySummary(date: row.string(0), mood: row.string(1), weather: row.string(2), excerpt: row.string(3),
                     words: row.int(4), media: Self.decodeMedia(row.string(5)), needsUpload: row.bool(6))
    }

    /// All entries, newest first.
    public func summaries() throws -> [EntrySummary] {
        try database.query("SELECT \(Self.summaryColumns) FROM entries WHERE deleted = 0 ORDER BY date DESC", map: summary)
    }

    /// Entries whose text contains every word of `query`, newest first, with
    /// an excerpt around the first match.
    public func search(_ query: String, limit: Int = 200) throws -> [EntrySummary] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return [] }
        let matching = try database.query("SELECT \(Self.summaryColumns), plain FROM entries WHERE deleted = 0 ORDER BY date DESC") { row -> EntrySummary? in
            let plain = row.string(7)
            guard words.allSatisfy({ plain.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }),
                  let hit = plain.range(of: first, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
            var result = self.summary(row)
            let start = plain.index(hit.lowerBound, offsetBy: -30, limitedBy: plain.startIndex) ?? plain.startIndex
            let text = plain[start...].prefix(200).replacingOccurrences(of: "\n", with: " ")
            result.excerpt = (start == plain.startIndex ? "" : "…") + text
            return result
        }
        return Array(matching.compactMap { $0 }.prefix(limit))
    }

    public var unsentCount: Int {
        (try? database.query("SELECT COUNT(*) FROM entries WHERE dirty = 1") { $0.int(0) }.first) ?? 0
    }

    // MARK: Editing

    /// Saves an edit. `editedFrom` is the content the editor started from (or
    /// saved last): if a sync changed the entry meanwhile, both are merged.
    /// Returns what was stored.
    @discardableResult
    public func save(_ date: String, _ content: EntryContent, editedFrom: EntryContent? = nil) throws -> EntryContent {
        let saved = try database.transaction { () -> EntryContent? in
            var next = content
            next.html = try resolvingUploads(next.html)
            let current = try entry(date) ?? EntryContent()
            if var origin = editedFrom {
                origin.html = try resolvingUploads(origin.html)
                if origin != current { next = Merge.merge(base: origin, local: next, remote: current) }
            }
            guard next != current else { return nil }
            let known = try database.query("SELECT base_version FROM entries WHERE date = ?", date) { $0.string(0) }.first
            if next.isBlank && (known ?? "").isEmpty {
                // The server never had it: nothing to delete there. A push of
                // an earlier state may be on its way, though, so the row stays
                // as a deletion until that settles.
                if known == nil { return nil }
            }
            try write(date, next, deleted: next.isBlank)
            return next
        }
        if saved != nil { onChange?([date]) }
        return try saved ?? entry(date) ?? EntryContent()
    }

    private func write(_ date: String, _ content: EntryContent, deleted: Bool) throws {
        let document = DiaryDocument(html: content.html)
        let plain = document.plainText
        try database.execute("""
        INSERT INTO entries(date, content, mood, weather, deleted, dirty, sequence, plain, words, media)
        VALUES(?, ?, ?, ?, ?, 1, 1, ?, ?, ?)
        ON CONFLICT(date) DO UPDATE SET content = excluded.content, mood = excluded.mood, weather = excluded.weather,
            deleted = excluded.deleted, dirty = 1, sequence = sequence + 1,
            plain = excluded.plain, words = excluded.words, media = excluded.media
        """, date, content.html, content.mood, content.weather, deleted, plain, DiaryDocument.wordCount(plain),
        Self.encodeMedia(document.media))
    }

    public func delete(_ date: String) throws {
        try save(date, EntryContent())
    }

    // MARK: Syncing

    func pendingEntries() throws -> [PendingEntry] {
        try database.query("SELECT date, content, mood, weather, deleted, base_version, sequence FROM entries WHERE dirty = 1 ORDER BY date DESC") {
            PendingEntry(date: $0.string(0), content: EntryContent(html: $0.string(1), mood: $0.string(2), weather: $0.string(3)),
                         deleted: $0.bool(4), baseVersion: $0.string(5), sequence: $0.int(6))
        }
    }

    func pendingEntry(_ date: String) throws -> PendingEntry? {
        try pendingEntries().first { $0.date == date }
    }

    /// The versions this device last agreed with the server, by date.
    func knownVersions() throws -> [String: String] {
        let pairs = try database.query("SELECT date, base_version FROM entries WHERE base_version != ''") { ($0.string(0), $0.string(1)) }
        return Dictionary(uniqueKeysWithValues: pairs)
    }

    /// The server accepted `sent`; `remote` is its entry now (nil: deleted).
    /// Edits made while it was on its way stay unsent.
    func markSent(_ sent: PendingEntry, remote: RemoteEntry?) throws {
        try database.transaction {
            guard let remote else {
                try database.execute("DELETE FROM entries WHERE date = ? AND sequence = ?", sent.date, sent.sequence)
                try setBase(sent.date, EntryContent(), version: "")
                return
            }
            try setBase(sent.date, remote.entryContent, version: remote.updated)
            try database.execute("UPDATE entries SET dirty = 0 WHERE date = ? AND sequence = ?", sent.date, sent.sequence)
        }
        onChange?([sent.date])
    }

    private func setBase(_ date: String, _ base: EntryContent, version: String) throws {
        try database.execute("UPDATE entries SET base_content = ?, base_mood = ?, base_weather = ?, base_version = ? WHERE date = ?",
                             base.html, base.mood, base.weather, version, date)
    }

    /// Takes over the server's state of an entry (nil: it is gone there),
    /// merging it with edits not sent yet.
    func applyRemote(_ date: String, _ remote: RemoteEntry?) throws {
        let changed = try database.transaction { () -> Bool in
            struct Local { var content, base: EntryContent; var version: String; var deleted, dirty: Bool }
            let local = try database.query("""
            SELECT content, mood, weather, base_content, base_mood, base_weather, base_version, deleted, dirty FROM entries WHERE date = ?
            """, date) {
                Local(content: EntryContent(html: $0.string(0), mood: $0.string(1), weather: $0.string(2)),
                      base: EntryContent(html: $0.string(3), mood: $0.string(4), weather: $0.string(5)),
                      version: $0.string(6), deleted: $0.bool(7), dirty: $0.bool(8))
            }.first

            guard let remote else {
                guard let local else { return false }
                if local.dirty && !local.deleted {
                    // Edited here, deleted there: the edit wins and recreates it.
                    try setBase(date, EntryContent(), version: "")
                    return false
                }
                try database.execute("DELETE FROM entries WHERE date = ?", date)
                return true
            }

            let incoming = remote.entryContent
            if let local, local.version == remote.updated { return false }
            let edited = local.map { $0.dirty && !$0.deleted } ?? false
            // A deletion made here yields to a newer edit made elsewhere.
            let merged = edited ? Merge.merge(base: local!.base, local: local!.content, remote: incoming) : incoming
            try write(date, merged, deleted: false)
            try setBase(date, incoming, version: remote.updated)
            if merged == incoming { try database.execute("UPDATE entries SET dirty = 0 WHERE date = ?", date) }
            return local?.content != merged || local?.deleted == true
        }
        if changed { onChange?([date]) }
    }

    // MARK: Pending media

    public func addPendingMedia(_ media: PendingMedia, now: Date = Date()) throws {
        try database.execute("""
        INSERT INTO pending_media(id, name, mime, is_video, file, poster, live, created) VALUES(?, ?, ?, ?, ?, ?, ?, ?)
        """, media.id, media.name, media.mime, media.isVideo, media.file, media.poster, media.live, now.timeIntervalSince1970)
    }

    func pendingMedia(_ id: String) throws -> PendingMedia? {
        try pendingMedia(where: "id = ?", id).first
    }

    private func pendingMedia(where condition: String, _ arguments: Any...) throws -> [PendingMedia] {
        let sql = "SELECT id, name, mime, is_video, file, poster, live FROM pending_media WHERE \(condition)"
        let map = { (row: Database.Row) in
            PendingMedia(id: row.string(0), name: row.string(1), mime: row.string(2), isVideo: row.bool(3),
                         file: row.string(4), poster: row.string(5), live: row.string(6))
        }
        return arguments.isEmpty ? try database.query(sql, map: map) : try database.query(sql, arguments[0], map: map)
    }

    func markUploaded(_ id: String, src: String, poster: String, live: String) throws {
        try database.execute("UPDATE pending_media SET src = ?, poster_src = ?, live_src = ? WHERE id = ?", src, poster, live, id)
    }

    /// The server address of uploaded media, for a `diarum-local://` one.
    func uploadedAddress(_ local: String) throws -> String? {
        guard let id = PendingMedia.ids(in: local).first else { return nil }
        let column = local.hasSuffix("/poster") ? "poster_src" : local.hasSuffix("/live") ? "live_src" : "src"
        return try database.query("SELECT \(column) FROM pending_media WHERE id = ? AND src != ''", id) { $0.string(0) }
            .first.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The HTML with local addresses of media that is uploaded by now
    /// replaced by the server's.
    func resolvingUploads(_ html: String) throws -> String {
        var html = html
        for id in PendingMedia.ids(in: html) {
            guard let addresses = try database.query("SELECT src, poster_src, live_src FROM pending_media WHERE id = ? AND src != ''", id, map: {
                ($0.string(0), $0.string(1), $0.string(2))
            }).first else { continue }
            let local = "\(PendingMedia.scheme)://\(id)"
            for (from, to) in [(local + "/poster", addresses.1), (local + "/live", addresses.2), (local, addresses.0)] {
                html = html.replacingOccurrences(of: from, with: HTML.escapeAttribute(to))
            }
        }
        return html
    }

    /// Puts server addresses into an entry for its media uploaded by now.
    /// Returns whether anything was replaced.
    func replaceUploaded(_ date: String) throws -> Bool {
        let replaced = try database.transaction { () -> Bool in
            guard var content = try entry(date) else { return true }
            let html = try resolvingUploads(content.html)
            guard html != content.html else { return false }
            content.html = html
            try write(date, content, deleted: false)
            return true
        }
        if replaced { onChange?([date]) }
        return replaced
    }

    /// Media that was never uploaded and that no entry shows any more, because
    /// it was removed again before a sync. Recent ones may still be in an
    /// editor that has not saved yet.
    func orphanedMedia(olderThan cutoff: Date) throws -> [PendingMedia] {
        let candidates = try pendingMedia(where: "src = '' AND created < ?", cutoff.timeIntervalSince1970)
        guard !candidates.isEmpty else { return [] }
        let used = try database.query("SELECT content FROM entries WHERE deleted = 0 AND content LIKE ?", "%\(PendingMedia.scheme)://%") {
            PendingMedia.ids(in: $0.string(0))
        }.reduce(into: Set<String>()) { $0.formUnion($1) }
        return candidates.filter { !used.contains($0.id) }
    }

    func removePendingMedia(_ id: String) throws {
        try database.execute("DELETE FROM pending_media WHERE id = ?", id)
    }

    // MARK: Meta

    public subscript(meta key: String) -> String? {
        get { try? database.query("SELECT value FROM meta WHERE key = ?", key) { $0.string(0) }.first }
        set {
            if let newValue {
                try? database.execute("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", key, newValue)
            } else {
                try? database.execute("DELETE FROM meta WHERE key = ?", key)
            }
        }
    }

    // Base64 images stay out of the summary: lists would load megabytes.
    private static let maximumSummaryAddress = 2048

    private static func encodeMedia(_ media: [MediaTag]) -> String {
        let rows = media.filter { $0.src.utf8.count <= maximumSummaryAddress }
            .map { [$0.isVideo ? "v" : "i"] + $0.attributes.flatMap { [$0.name, $0.value] } }
        return (try? JSONEncoder().encode(rows)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    private static func decodeMedia(_ json: String) -> [MediaTag] {
        guard json != "[]", let rows = try? JSONDecoder().decode([[String]].self, from: Data(json.utf8)) else { return [] }
        return rows.map { row in
            MediaTag(isVideo: row.first == "v", attributes: stride(from: 1, to: row.count - 1, by: 2).map { HTMLAttribute(row[$0], row[$0 + 1]) })
        }
    }
}

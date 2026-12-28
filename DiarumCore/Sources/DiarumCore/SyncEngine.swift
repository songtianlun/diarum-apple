import Foundation

public enum SyncState: Equatable, Sendable {
    case idle
    case syncing
    case offline
    /// The session expired; edits stay on the device until signing in again.
    case signedOut
    /// The server is too old to sync with.
    case unsupportedServer
    case failed(String)
}

/// Keeps the diary on this device and on the server the same.
///
/// A pass first uploads new media, then sends edits, then fetches what
/// changed on the server. Every step leaves the local database consistent, so
/// a pass can stop anywhere and simply run again.
public actor SyncEngine {
    private let store: LocalStore
    private let media: MediaCache
    private let server: SyncServer
    private let report: @Sendable (SyncState) -> Void
    private var running: Task<SyncState, Never>?
    private var again = false

    public init(store: LocalStore, media: MediaCache, server: SyncServer, report: @escaping @Sendable (SyncState) -> Void = { _ in }) {
        self.store = store
        self.media = media
        self.server = server
        self.report = report
    }

    /// Runs a pass. If one is running already, another follows it, since that
    /// one may have missed the edit this call is about.
    @discardableResult
    public func sync() async -> SyncState {
        if let running {
            again = true
            return await running.value
        }
        let task = Task { () -> SyncState in
            report(.syncing)
            var state: SyncState
            repeat {
                again = false
                state = await pass()
            } while again && state == .idle
            running = nil
            report(state)
            return state
        }
        running = task
        return await task.value
    }

    private func pass() async -> SyncState {
        do {
            let problem = try await push()
            try await pull()
            try await media.removeOrphans()
            store[meta: "sync.last"] = String(Date().timeIntervalSince1970)
            return problem.map(SyncState.failed) ?? .idle
        } catch let error as APIError {
            switch error {
            case .offline: return .offline
            case .unauthorized: return .signedOut
            case .unsupportedServer: return .unsupportedServer
            case .server(let status): return .failed("HTTP \(status)")
            case .rejected(_, let message): return .failed(message)
            }
        } catch is CancellationError {
            return .offline
        } catch {
            return .failed("\(error)")
        }
    }

    // MARK: Sending

    /// Sends every edit. An entry the server refuses does not hold up the
    /// others; the last such problem is returned.
    private func push() async throws -> String? {
        var problem: String?
        for date in try store.pendingEntries().map(\.date) {
            do {
                try await push(date)
            } catch APIError.rejected(let status, let message) {
                problem = "\(date): \(message) (\(status))"
            } catch APIError.server(let status) {
                problem = "\(date): HTTP \(status)"
            } catch is CocoaError {
                problem = "\(date): a photo or video file is missing"
            }
        }
        return problem
    }

    private func push(_ date: String) async throws {
        // A conflict is merged and sent again; more than a few in a row means
        // someone is typing there right now, so leave it to the next pass.
        for _ in 0..<4 {
            guard let entry = try store.pendingEntry(date) else { return }
            if !entry.deleted {
                let waiting = PendingMedia.ids(in: entry.content.html)
                if !waiting.isEmpty {
                    try await upload(waiting)
                    // Read again: the entry may have been edited meanwhile.
                    if try store.replaceUploaded(date) { continue }
                    throw APIError.rejected(status: 0, message: "unknown photo or video")
                }
            }
            switch try await server.push(date: date, base: entry.baseVersion, content: entry.content, deleted: entry.deleted) {
            case .saved(let remote):
                try store.markSent(entry, remote: remote)
                return
            case .conflict(let remote):
                try store.applyRemote(date, remote)
            }
        }
    }

    private func upload(_ ids: [String]) async throws {
        for id in ids {
            guard let pending = try store.pendingMedia(id), try store.uploadedAddress(pending.src) == nil else { continue }
            let remote = try await server.upload(pending, folder: media.pendingFolder)
            try await media.adopt(pending, as: remote)
        }
    }

    // MARK: Fetching

    private func pull() async throws {
        let manifest = try await server.manifest(cursor: store[meta: "sync.cursor"] ?? "")
        guard !manifest.unchanged, let entries = manifest.entries else { return }
        let known = try store.knownVersions()
        let current = Dictionary(entries.map { ($0.date, $0.updated) }, uniquingKeysWith: { first, _ in first })

        let changed = entries.filter { known[$0.date] != $0.updated }.map(\.date)
        for start in stride(from: 0, to: changed.count, by: 50) {
            let dates = Array(changed[start..<min(start + 50, changed.count)])
            for entry in try await server.pull(dates) { try store.applyRemote(entry.date, entry) }
        }
        for date in known.keys where current[date] == nil { try store.applyRemote(date, nil) }
        // Only now: an interrupted pull must compare everything again.
        store[meta: "sync.cursor"] = manifest.cursor
    }
}

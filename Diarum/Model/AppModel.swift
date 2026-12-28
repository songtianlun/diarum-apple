import CryptoKit
import DiarumCore
import Foundation
import Network
import Observation
import UIKit

/// Who is signed in.
@MainActor @Observable
final class AppModel {
    private(set) var diary: DiaryModel?
    /// Why the signed-in account's diary could not be opened, if so.
    private(set) var problem: String?

    init() {
        if let session = Keychain.session { open(session) }
    }

    func signIn(_ session: Session) {
        Keychain.session = session
        diary?.close()
        open(session)
        diary?.becomeActive()
    }

    private func open(_ session: Session) {
        do {
            diary = try DiaryModel(session: session, folder: Self.folder(for: session))
            problem = nil
        } catch {
            diary = nil
            problem = "\(error)"
        }
    }

    /// Signs out and removes the account's diary from this device.
    func signOut() {
        guard let diary else { return }
        diary.close()
        self.diary = nil
        Keychain.session = nil
        ImageLoader.shared.clear()
        try? FileManager.default.removeItem(at: Self.folder(for: diary.session))
    }

    /// Each account of each server has a folder of its own.
    private static func folder(for session: Session) -> URL {
        let hash = SHA256.hash(data: Data("\(session.server.absoluteString)|\(session.user.id)".utf8))
        let name = hash.prefix(8).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "accounts/\(name)")
    }
}

/// The signed-in account's diary: what the views show, and when to sync.
@MainActor @Observable
final class DiaryModel {
    let session: Session
    @ObservationIgnored let store: LocalStore
    @ObservationIgnored let media: MediaCache
    @ObservationIgnored private let engine: SyncEngine
    @ObservationIgnored private let client: APIClient

    /// Every entry, newest first.
    private(set) var entries: [EntrySummary] = []
    private(set) var byDate: [String: EntrySummary] = [:]
    /// Whether `entries` was read from the database yet.
    private(set) var isLoaded = false
    private(set) var state = SyncState.idle
    private(set) var lastSync: Date?
    private(set) var moods = ["😊", "😌", "🥳", "💪", "🤔", "😴", "😔", "😤"]
    private(set) var weathers = ["☀️", "⛅", "☁️", "🌧️", "⛈️", "🌫️", "❄️", "🌬️"]
    /// Grows whenever an entry changed, by an edit or a sync.
    private(set) var revision = 0
    var signingInAgain = false

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var isOnline = true
    @ObservationIgnored private var isExpensive = false
    @ObservationIgnored private var reloading: Task<Void, Never>?
    @ObservationIgnored private var pendingSync: Task<Void, Never>?
    @ObservationIgnored private var regularSync: Task<Void, Never>?
    @ObservationIgnored private var prefetching: Task<Void, Never>?

    init(session: Session, folder: URL) throws {
        self.session = session
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        store = try LocalStore(path: folder.appending(path: "diary.db").path)
        var cache = folder.appending(path: "media")
        media = try MediaCache(store: store, server: session.server, folder: cache, pendingFolder: folder.appending(path: "pending"))
        // Copies of what the server has do not belong in the phone's backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? cache.setResourceValues(values)
        client = APIClient(server: session.server, token: session.token)

        let reporter = Reporter()
        engine = SyncEngine(store: store, media: media, server: client) { state in
            Task { @MainActor in reporter.model?.didReport(state) }
        }
        reporter.model = self
        store.onChange = { [weak self] _ in Task { @MainActor in self?.didChange() } }

        lastSync = store[meta: "sync.last"].flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
        moods = store[meta: "moods"].map { $0.components(separatedBy: "\n") } ?? moods
        weathers = store[meta: "weathers"].map { $0.components(separatedBy: "\n") } ?? weathers

        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied, expensive = path.isExpensive || path.isConstrained
            Task { @MainActor in self?.networkChanged(online: online, expensive: expensive) }
        }
        monitor.start(queue: .global(qos: .utility))
        reload()
    }

    /// Lets the engine's callback reach the model without keeping it alive.
    private final class Reporter: @unchecked Sendable { @MainActor weak var model: DiaryModel? }

    func close() {
        monitor.cancel()
        store.onChange = nil
        [reloading, pendingSync, regularSync, prefetching].forEach { $0?.cancel() }
    }

    // MARK: Showing

    private func didChange() {
        reload()
        // Typing saves every second or so; send once it pauses.
        if store.unsentCount > 0 {
            pendingSync?.cancel()
            pendingSync = Task {
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { await sync() }
            }
        }
    }

    private func reload() {
        // One at a time; a change during a load is picked up by the next.
        let previous = reloading
        let store = store
        reloading = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let loaded = await Task.detached { (try? store.summaries()) ?? [] }.value
            guard !Task.isCancelled else { return }
            if loaded != entries {
                entries = loaded
                byDate = Dictionary(uniqueKeysWithValues: loaded.map { ($0.date, $0) })
            }
            isLoaded = true
            revision += 1
        }
    }

    var unsentCount: Int { entries.filter(\.needsUpload).count }

    /// Days in a row with an entry, up to today or yesterday.
    var streak: Int {
        var day = Day.today
        if byDate[day.key] == nil { day = day.adding(days: -1) }
        var count = 0
        while byDate[day.key] != nil {
            count += 1
            day = day.adding(days: -1)
        }
        return count
    }

    /// Entries of earlier years on this month and day.
    var onThisDay: [EntrySummary] {
        let today = Day.today.key
        return entries.filter { $0.date.suffix(5) == today.suffix(5) && $0.date < today }
    }

    // MARK: Syncing

    func sync() async {
        await engine.sync()
        prefetch()
    }

    private func didReport(_ state: SyncState) {
        self.state = state
        if state == .idle || state == .syncing {
            lastSync = store[meta: "sync.last"].flatMap(Double.init).map(Date.init(timeIntervalSince1970:)) ?? lastSync
        }
    }

    func becomeActive() {
        regularSync?.cancel()
        regularSync = Task {
            await loadChoices()
            while !Task.isCancelled {
                if isOnline { await sync() }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func enterBackground() {
        regularSync?.cancel()
        guard store.unsentCount > 0 else { return }
        // Ask for the time to send what was just written.
        let time = BackgroundTime()
        Task {
            await engine.sync()
            time.end()
        }
    }

    private func networkChanged(online: Bool, expensive: Bool) {
        let returned = online && !isOnline, cheaper = !expensive && isExpensive
        isOnline = online
        isExpensive = expensive
        if returned { Task { await sync() } } else if cheaper { prefetch() }
    }

    func prefetch() {
        guard isOnline, prefetching == nil else { return }
        let expensive = isExpensive
        prefetching = Task {
            let policy = await media.policy
            if policy.prefetch == .always || (policy.prefetch == .wifi && !expensive) { await media.prefetch() }
            prefetching = nil
        }
    }

    private func loadChoices() async {
        if let options = try? await client.emojiOptions("diary.mood_options") {
            moods = options
            store[meta: "moods"] = options.joined(separator: "\n")
        }
        if let options = try? await client.emojiOptions("diary.weather_options") {
            weathers = options
            store[meta: "weathers"] = options.joined(separator: "\n")
        }
    }
}

/// Keeps the app running for a while after it left the screen.
@MainActor
private final class BackgroundTime {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init() {
        identifier = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

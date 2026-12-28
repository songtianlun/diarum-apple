import Foundation

/// Mood, weather and content of an entry: what can be edited and merged.
public struct EntryContent: Equatable, Sendable {
    public var html: String
    public var mood: String
    public var weather: String

    public init(html: String = "", mood: String = "", weather: String = "") {
        self.html = html
        self.mood = mood
        self.weather = weather
    }

    public var isBlank: Bool {
        mood.trimmingCharacters(in: .whitespaces).isEmpty
            && weather.trimmingCharacters(in: .whitespaces).isEmpty
            && DiaryDocument(html: html).isBlank
    }
}

/// Three-way merge of an entry edited in two places.
///
/// Changes to different blocks are combined. Where both sides changed the
/// same block, both versions are kept, this device's first: a duplicate
/// paragraph is easy to delete, a lost one is gone.
public enum Merge {
    public static func merge(base: EntryContent, local: EntryContent, remote: EntryContent) -> EntryContent {
        if local == remote || local == base { return remote }
        if remote == base { return local }
        func field(_ path: KeyPath<EntryContent, String>) -> String {
            local[keyPath: path] == base[keyPath: path] ? remote[keyPath: path] : local[keyPath: path]
        }
        let html: String
        if local.html == remote.html || local.html == base.html {
            html = remote.html
        } else if remote.html == base.html {
            html = local.html
        } else {
            html = DiaryDocument(blocks: merge(
                base: DiaryDocument(html: base.html).blocks,
                local: DiaryDocument(html: local.html).blocks,
                remote: DiaryDocument(html: remote.html).blocks
            )).html
        }
        return EntryContent(html: html, mood: field(\.mood), weather: field(\.weather))
    }

    static func merge(base: [Block], local: [Block], remote: [Block]) -> [Block] {
        let toLocal = matches(base, local), toRemote = matches(base, remote)
        var out: [Block] = []
        var b = 0, l = 0, r = 0
        while true {
            // The next base block both sides still have ends this hunk.
            var anchor = b
            while anchor < base.count, toLocal[anchor] == nil || toRemote[anchor] == nil { anchor += 1 }
            let localEnd = anchor < base.count ? toLocal[anchor]! : local.count
            let remoteEnd = anchor < base.count ? toRemote[anchor]! : remote.count
            out += resolve(Array(base[b..<anchor]), Array(local[l..<localEnd]), Array(remote[r..<remoteEnd]))
            guard anchor < base.count else { return out }
            out.append(base[anchor])
            (b, l, r) = (anchor + 1, localEnd + 1, remoteEnd + 1)
        }
    }

    private static func resolve(_ base: [Block], _ local: [Block], _ remote: [Block]) -> [Block] {
        if local == remote || remote == base { return local }
        if local == base { return remote }
        // One side only typed on from what the other has.
        if local.count == 1, remote.count == 1, local[0].kind == remote[0].kind, local[0].kind.isText,
           local[0].runs.count <= 1, remote[0].runs.count <= 1, local[0].runs.first?.marks == remote[0].runs.first?.marks {
            if remote[0].text.hasPrefix(local[0].text) { return remote }
            if local[0].text.hasPrefix(remote[0].text) { return local }
        }
        let isEmpty = { (block: Block) in block.kind.isText && block.text.isEmpty }
        return local + remote.filter { !local.contains($0) && !isEmpty($0) }
    }

    /// For each block of `old`, where it is in `new`, if it is still there.
    private static func matches(_ old: [Block], _ new: [Block]) -> [Int?] {
        let difference = new.difference(from: old)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var result = [Int?](repeating: nil, count: old.count)
        var j = 0
        for i in old.indices where !removed.contains(i) {
            while inserted.contains(j) { j += 1 }
            result[i] = j
            j += 1
        }
        return result
    }
}

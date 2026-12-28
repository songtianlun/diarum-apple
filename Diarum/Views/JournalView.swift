import DiarumCore
import SwiftUI

/// Where to go from a list: a day, perhaps to write at once.
struct Destination: Hashable {
    var day: Day
    var writes = false
}

/// The home screen: today, memories, and every entry by month.
struct JournalView: View {
    @Environment(DiaryModel.self) private var diary
    @State private var path: [Destination] = []
    @State private var query = ""
    @State private var results: [EntrySummary] = []

    private struct Month: Identifiable {
        let id: String
        var entries: [EntrySummary]
    }

    private var months: [Month] {
        var months: [Month] = []
        for entry in diary.entries {
            let key = String(entry.date.prefix(7))
            if months.last?.id == key { months[months.count - 1].entries.append(entry) } else { months.append(Month(id: key, entries: [entry])) }
        }
        return months
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10, pinnedViews: .sectionHeaders) {
                    if query.isEmpty { journal } else { searchResults }
                }
                .padding(.bottom, 90)
            }
            .background(Color.paper.ignoresSafeArea())
            .overlay(alignment: .bottomTrailing) { if query.isEmpty { writeButton } }
            .navigationTitle("日记")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { SyncBadge() } }
            .searchable(text: $query, prompt: "搜索日记")
            .refreshable { await diary.sync() }
            .navigationDestination(for: Destination.self) { EntryView(day: $0.day, startsWriting: $0.writes) }
            .task(id: "\(query)|\(diary.revision)") {
                guard !query.isEmpty else { return }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                let store = diary.store, query = query
                results = await Task.detached { (try? store.search(query)) ?? [] }.value
            }
        }
    }

    @ViewBuilder private var journal: some View {
        TodayCard { path.append($0) }.padding(.horizontal, 16)
        if !diary.onThisDay.isEmpty { MemoriesStrip(entries: diary.onThisDay) }
        ForEach(months) { month in
            Section {
                ForEach(month.entries) { entry in
                    NavigationLink(value: Destination(day: Day(entry.date))) { EntryRow(entry: entry) }
                        .buttonStyle(PressableStyle())
                        .padding(.horizontal, 16)
                }
            } header: {
                HStack {
                    Text(Day(month.id + "-01").monthTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.ink)
                    Spacer()
                    Text("\(month.entries.count) 篇").font(.caption).foregroundStyle(.faded)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Color.paper.opacity(0.95))
            }
        }
        if diary.isLoaded, diary.entries.isEmpty, diary.state != .syncing {
            Text("写下第一篇，之后每天的记录都会出现在这里。")
                .font(.subheadline).foregroundStyle(.faded).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity).padding(40)
        }
    }

    @ViewBuilder private var searchResults: some View {
        if results.isEmpty {
            ContentUnavailableView.search(text: query).padding(.top, 60)
        } else {
            ForEach(results) { entry in
                NavigationLink(value: Destination(day: Day(entry.date))) { EntryRow(entry: entry, showsMonth: true) }
                    .buttonStyle(PressableStyle())
                    .padding(.horizontal, 16)
            }
        }
    }

    private var writeButton: some View {
        Button { path.append(Destination(day: .today, writes: true)) } label: {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color.paper)
                .frame(width: 60, height: 60)
                .background(Color.accent, in: .circle)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        }
        .buttonStyle(PressableStyle())
        .padding(20)
        .accessibilityLabel("写今天的日记")
        .accessibilityIdentifier("write-today")
    }
}

/// Today's date with an invitation to write, or how today's entry begins.
private struct TodayCard: View {
    let open: (Destination) -> Void
    @Environment(DiaryModel.self) private var diary

    private var greeting: LocalizedStringKey {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<11: "早上好，今天有什么期待？"
        case 11..<14: "中午好，上午过得怎么样？"
        case 14..<18: "下午好，记下此刻吧"
        case 18..<23: "晚上好，今天过得怎么样？"
        default: "夜深了，写完早点休息"
        }
    }

    var body: some View {
        let today = Day.today
        let entry = diary.byDate[today.key]
        Button { open(Destination(day: today, writes: entry == nil)) } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(today.monthAndDay) \(today.date.formatted(.dateTime.weekday(.wide)))").font(.caption.weight(.medium)).opacity(0.75)
                        Text(entry == nil ? greeting : "今天已经写了 \(entry!.words) 字")
                            .font(.system(.title3, design: .serif, weight: .semibold))
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 8)
                    if let entry { Text(entry.mood + entry.weather).font(.title3) }
                }
                HStack(spacing: 18) {
                    figure(diary.streak, "连续天数")
                    figure(diary.entries.count, "篇日记")
                    Spacer()
                    Text(entry == nil ? "开始写" : "继续写").font(.subheadline.weight(.semibold))
                    Image(systemName: "arrow.right").font(.footnote.weight(.semibold))
                }
            }
            .foregroundStyle(Color(uiColor: UIColor(white: 1, alpha: 0.96)))
            .padding(18)
            .background(LinearGradient(colors: [Color(red: 0.62, green: 0.39, blue: 0.22), Color(red: 0.36, green: 0.22, blue: 0.13)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: 22))
        }
        .buttonStyle(PressableStyle())
    }

    private func figure(_ value: Int, _ title: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("\(value)").font(.system(.title2, design: .rounded, weight: .semibold))
            Text(title).font(.caption).opacity(0.75)
        }
    }
}

private struct MemoriesStrip: View {
    let entries: [EntrySummary]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("那年今日", systemImage: "clock.arrow.circlepath")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.ink).padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(entries) { entry in
                        NavigationLink(value: Destination(day: Day(entry.date))) { card(entry) }.buttonStyle(PressableStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 6)
    }

    private func card(_ entry: EntrySummary) -> some View {
        let years = (Int(Day.today.key.prefix(4)) ?? 0) - (Int(entry.date.prefix(4)) ?? 0)
        return HStack(spacing: 0) {
            if let tag = entry.media.first { MediaThumbnail(tag: tag).frame(width: 84) }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(years) 年前").font(.caption.weight(.semibold)).foregroundStyle(.accent)
                Text(entry.excerpt.isEmpty ? "\(entry.mood)\(entry.weather)" : entry.excerpt)
                    .font(.footnote).foregroundStyle(.ink).lineLimit(3).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 240, height: 96)
        .cardStyle(radius: 16)
        .clipShape(.rect(cornerRadius: 16))
    }
}

struct EntryRow: View {
    let entry: EntrySummary
    var showsMonth = false

    var body: some View {
        let day = Day(entry.date)
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 1) {
                Text("\(day.number)").font(.system(size: 26, weight: .semibold, design: .serif)).foregroundStyle(.ink)
                Text(day.weekday).font(.caption2).foregroundStyle(.faded)
                if !entry.mood.isEmpty { Text(entry.mood).font(.callout).padding(.top, 4) }
            }
            .frame(width: 40)
            VStack(alignment: .leading, spacing: 8) {
                if showsMonth { Text(day.long).font(.caption).foregroundStyle(.faded) }
                if !entry.excerpt.isEmpty {
                    Text(entry.excerpt).font(.subheadline).foregroundStyle(.ink).lineSpacing(3).lineLimit(entry.media.isEmpty ? 4 : 3)
                        .multilineTextAlignment(.leading)
                }
                if !entry.media.isEmpty { photos }
                HStack(spacing: 6) {
                    if !entry.weather.isEmpty { Text(entry.weather) }
                    if entry.words > 0 { Text("\(entry.words) 字") }
                    if entry.needsUpload {
                        Image(systemName: "icloud.and.arrow.up").accessibilityLabel("待同步")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.faded)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .cardStyle()
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var photos: some View {
        let shown = Array(entry.media.prefix(3).enumerated())
        return HStack(spacing: 5) {
            ForEach(shown, id: \.offset) { index, tag in
                MediaThumbnail(tag: tag)
                    .frame(maxWidth: .infinity)
                    .frame(height: shown.count == 1 ? 150 : 88)
                    .overlay {
                        if index == 2, entry.media.count > 3 {
                            Color.black.opacity(0.4)
                            Text("+\(entry.media.count - 3)").font(.headline).foregroundStyle(.white)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 10))
            }
        }
    }
}

/// Shows in the corner whether everything is safe on the server.
struct SyncBadge: View {
    @Environment(DiaryModel.self) private var diary
    @State private var isPresented = false

    var body: some View {
        Button { isPresented = true } label: {
            Image(systemName: diary.status.symbol)
                .symbolEffect(.pulse, isActive: diary.state == .syncing)
                .foregroundStyle(diary.status.isProblem ? Color.orange : Color.faded)
        }
        .accessibilityLabel(diary.status.title)
        .popover(isPresented: $isPresented) {
            VStack(alignment: .leading, spacing: 10) {
                Label(diary.status.title, systemImage: diary.status.symbol).font(.subheadline.weight(.semibold))
                Text(diary.status.detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if diary.state == .signedOut {
                    Button("重新登录") {
                        isPresented = false
                        diary.signingInAgain = true
                    }
                } else {
                    Button("立即同步") { Task { await diary.sync() } }.disabled(diary.state == .syncing)
                }
            }
            .frame(width: 240, alignment: .leading)
            .padding(16)
            .presentationCompactAdaptation(.popover)
        }
    }
}

extension DiaryModel {
    struct Status {
        var title: LocalizedStringKey
        var detail: LocalizedStringKey
        var symbol: String
        var isProblem = false
    }

    var status: Status {
        let unsent = unsentCount
        switch state {
        case .syncing: return Status(title: "正在同步", detail: "日记随时可以继续写。", symbol: "arrow.triangle.2.circlepath.icloud")
        case .idle:
            if unsent > 0 { return Status(title: "等待同步", detail: "\(unsent) 篇有未上传的修改。", symbol: "icloud.and.arrow.up") }
            guard let lastSync else { return Status(title: "尚未同步", detail: "日记保存在本机。", symbol: "icloud") }
            return Status(title: "已同步", detail: "上次同步：\(lastSync.formatted(.relative(presentation: .named)))", symbol: "checkmark.icloud")
        case .offline:
            return Status(title: "离线", detail: unsent > 0 ? "\(unsent) 篇有未上传的修改，联网后自动同步。" : "连不上服务器，日记保存在本机，联网后自动同步。", symbol: "icloud.slash")
        case .signedOut:
            return Status(title: "登录已过期", detail: "修改都保存在本机，重新登录后继续同步。", symbol: "person.crop.circle.badge.exclamationmark", isProblem: true)
        case .unsupportedServer:
            return Status(title: "服务器版本过旧", detail: "请把 Diarum 服务端升级到支持客户端同步的版本。", symbol: "exclamationmark.icloud", isProblem: true)
        case .failed(let message):
            return Status(title: "同步出错", detail: "稍后会自动重试。\(message)", symbol: "exclamationmark.icloud", isProblem: true)
        }
    }
}

import DiarumCore
import SwiftUI

/// Every photo and video of the diary, by month.
struct PhotosView: View {
    @Environment(DiaryModel.self) private var diary
    @State private var viewing: MediaItem?
    @State private var path: [Destination] = []

    private struct Month: Identifiable {
        let id: String
        var items: [MediaItem]
    }

    private var months: [Month] {
        var months: [Month] = []
        for entry in diary.entries where !entry.media.isEmpty {
            let key = String(entry.date.prefix(7))
            let items = entry.media.enumerated().map { MediaItem(tag: $1, date: entry.date, index: $0) }
            if months.last?.id == key { months[months.count - 1].items += items } else { months.append(Month(id: key, items: items)) }
        }
        return months
    }

    var body: some View {
        let months = months
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(months) { month in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(Day(month.id + "-01").monthTitle).font(.system(.headline, design: .serif)).foregroundStyle(.ink)
                                Spacer()
                                Text("\(month.items.count) 张").font(.caption).foregroundStyle(.faded)
                            }
                            .padding(.horizontal, 20)
                            grid(month.items)
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .overlay {
                if months.isEmpty {
                    ContentUnavailableView("还没有照片", systemImage: "photo.on.rectangle.angled", description: Text("日记里的照片和视频会汇集到这里"))
                }
            }
            .background(Color.paper.ignoresSafeArea())
            .navigationTitle("照片")
            .navigationDestination(for: Destination.self) { EntryView(day: $0.day) }
            .fullScreenCover(item: $viewing) { item in
                MediaViewer(items: months.flatMap(\.items), start: item, onOpenDay: { path.append(Destination(day: $0)) }).environment(diary)
            }
        }
    }

    private func grid(_ items: [MediaItem]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
            ForEach(items) { item in
                Button { viewing = item } label: {
                    MediaThumbnail(tag: item.tag).aspectRatio(1, contentMode: .fit)
                }
                .buttonStyle(PressableStyle())
            }
        }
        .clipShape(.rect(cornerRadius: 14))
        .padding(.horizontal, 12)
    }
}

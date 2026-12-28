import DiarumCore
import SwiftUI

/// A month at a time, with each day's photo or mood, and the chosen day below.
struct CalendarView: View {
    @Environment(DiaryModel.self) private var diary
    @State private var month = Day.today.month
    @State private var selected = Day.today
    @State private var path: [Destination] = []
    @State private var direction = Edge.trailing

    private var first: Day { Day(month + "-01") }

    /// The days of the month, with empty places before the first.
    private var cells: [Day?] {
        let calendar = Day.calendar
        let weekday = calendar.component(.weekday, from: first.date)
        let lead = (weekday - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: first.date)?.count ?? 30
        return Array(repeating: nil, count: lead) + (0..<count).map { first.adding(days: $0) }
    }

    private var weekdays: [String] {
        let symbols = Day.calendar.veryShortStandaloneWeekdaySymbols, start = Day.calendar.firstWeekday - 1
        return Array(symbols[start...] + symbols[..<start])
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 10) {
                        header
                        grid
                    }
                    .padding(14)
                    .cardStyle(radius: 22)
                    .gesture(DragGesture(minimumDistance: 30).onEnded { drag in
                        guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                        turn(by: drag.translation.width < 0 ? 1 : -1)
                    })
                    selectedDay
                }
                .padding(16)
            }
            .background(Color.paper.ignoresSafeArea())
            .navigationTitle("日历")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("今天") {
                        direction = month < Day.today.month ? .trailing : .leading
                        withAnimation(.snappy) {
                            month = Day.today.month
                            selected = .today
                        }
                    }
                    .disabled(month == Day.today.month && selected == .today)
                }
            }
            .navigationDestination(for: Destination.self) { EntryView(day: $0.day, startsWriting: $0.writes) }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(first.monthTitle).font(.system(.title3, design: .serif, weight: .semibold)).foregroundStyle(.ink)
                Text("写了 \(diary.entries.count { $0.date.hasPrefix(month) }) 天").font(.caption).foregroundStyle(.faded)
            }
            Spacer()
            Button { turn(by: -1) } label: { Image(systemName: "chevron.left").frame(width: 40, height: 40) }.accessibilityLabel("上个月")
            Button { turn(by: 1) } label: { Image(systemName: "chevron.right").frame(width: 40, height: 40) }.accessibilityLabel("下个月")
        }
        .padding(.leading, 6)
    }

    private var grid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
        return VStack(spacing: 4) {
            LazyVGrid(columns: columns) {
                ForEach(Array(weekdays.enumerated()), id: \.offset) { Text($1).font(.caption2.weight(.medium)).foregroundStyle(.faded) }
            }
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                    if let day { cell(day) } else { Color.clear.aspectRatio(0.86, contentMode: .fit) }
                }
            }
            .id(month)
            .transition(.push(from: direction))
        }
        .clipped()
    }

    private func cell(_ day: Day) -> some View {
        let entry = diary.byDate[day.key], photo = entry?.media.first
        let isSelected = day == selected, isToday = day == .today
        return Button { withAnimation(.snappy(duration: 0.2)) { selected = day } } label: {
            Color.clear
                .aspectRatio(0.86, contentMode: .fit)
                .background { if let photo { MediaThumbnail(tag: photo, pixels: 200).overlay(Color.black.opacity(0.28)) } else if entry != nil { Color.wash } }
                .overlay {
                    VStack(spacing: 1) {
                        Text("\(day.number)")
                            .font(.system(size: 15, weight: entry != nil || isToday ? .semibold : .regular, design: .rounded))
                            .foregroundStyle(photo != nil ? Color.white : isToday ? Color.accent : entry != nil ? Color.ink : Color.faded)
                        if let mood = entry?.mood, !mood.isEmpty { Text(mood).font(.system(size: 13)) }
                    }
                }
                .clipShape(.rect(cornerRadius: 10))
                .overlay { if isSelected { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accent, lineWidth: 2) } }
        }
        .buttonStyle(.plain)
        .opacity(day > .today ? 0.4 : 1)
        .accessibilityLabel(day.long)
        .accessibilityValue(entry == nil ? Text("没有日记") : Text("有日记"))
    }

    @ViewBuilder private var selectedDay: some View {
        if let entry = diary.byDate[selected.key] {
            NavigationLink(value: Destination(day: selected)) { EntryRow(entry: entry) }.buttonStyle(PressableStyle())
        } else {
            Button { path.append(Destination(day: selected, writes: true)) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(selected.monthAndDay).font(.subheadline.weight(.semibold)).foregroundStyle(.ink)
                        Text("这天还没有日记").font(.footnote).foregroundStyle(.faded)
                    }
                    Spacer()
                    Label("写一篇", systemImage: "square.and.pencil").font(.subheadline.weight(.semibold)).foregroundStyle(.accent)
                }
                .padding(16)
                .cardStyle()
            }
            .buttonStyle(PressableStyle())
        }
    }

    private func turn(by months: Int) {
        direction = months > 0 ? .trailing : .leading
        withAnimation(.snappy) { month = Day(Day.calendar.date(byAdding: .month, value: months, to: first.date)!).month }
    }
}

import DiarumCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(DiaryModel.self) private var diary
    @AppStorage("appearance") private var appearance = Appearance.system
    @State private var policy = MediaPolicy()
    @State private var usage = MediaCache.Usage()
    @State private var isSigningOut = false
    @State private var isClearing = false

    private static let limits: [Int?] = [256 << 20, 512 << 20, 1 << 30, 2 << 30, 5 << 30, 10 << 30, 20 << 30, nil]
    private static let ages: [Int?] = [7, 30, 90, 180, 365, nil]

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section { account }
                    Section("同步") {
                        LabeledContent {
                            if diary.state == .syncing { ProgressView() }
                        } label: {
                            Label(diary.status.title, systemImage: diary.status.symbol)
                            Text(diary.status.detail)
                        }
                        if diary.state == .signedOut {
                            Button("重新登录") { diary.signingInAgain = true }
                        } else {
                            Button("立即同步") { Task { await diary.sync() } }.disabled(diary.state == .syncing)
                        }
                    }
                    media
                    Section("外观") {
                        PalettePicker()
                        Picker("显示模式", selection: $appearance) { ForEach(Appearance.allCases, id: \.self) { Text($0.title) } }.modifier(MenuTint())
                    }
                    Section {
                        Button("退出登录", role: .destructive) { isSigningOut = true }
                    } footer: {
                        Text("Diarum \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                            .frame(maxWidth: .infinity).padding(.top, 12)
                    }
                }
                .listRowBackground(Color.card)
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper.ignoresSafeArea())
            .navigationTitle("设置")
            .task(id: diary.revision) {
                policy = await diary.media.policy
                usage = await diary.media.usage()
            }
            .confirmationDialog("退出登录？", isPresented: $isSigningOut, titleVisibility: .visible) {
                Button("退出并清除本机数据", role: .destructive) { model.signOut() }
            } message: {
                if diary.unsentCount > 0 {
                    Text("还有 \(diary.unsentCount) 篇修改没有同步到服务器，退出后会丢失！")
                } else {
                    Text("本机的日记和媒体会被清除，服务器上的不受影响。")
                }
            }
        }
    }

    private var account: some View {
        HStack(spacing: 14) {
            Text(diary.session.user.username.prefix(1).uppercased())
                .font(.system(.title2, design: .serif, weight: .semibold)).foregroundStyle(Color.onHero)
                .frame(width: 52, height: 52).background(.hero, in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(diary.session.user.username).font(.headline)
                Text(diary.session.server.absoluteString).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }

    private var media: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("已用空间")
                    Spacer()
                    Text(size(usage.bytes)).foregroundStyle(.secondary).monospacedDigit()
                }
                if let maximum = policy.maximumBytes {
                    ProgressView(value: min(Double(usage.bytes), Double(maximum)), total: Double(maximum)).tint(.accent)
                }
                Text(usage.pendingBytes > 0 ? "\(usage.count) 个文件，另有 \(size(usage.pendingBytes)) 等待上传" : "\(usage.count) 个文件")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
            Picker("容量上限", selection: change(\.maximumBytes)) {
                ForEach(Self.limits, id: \.self) { Text($0.map(size) ?? String(localized: "不限")).tag($0) }
            }
            .modifier(MenuTint())
            Picker("自动清理", selection: change(\.maximumAgeDays)) {
                ForEach(Self.ages, id: \.self) { days in
                    if let days { Text("\(days) 天未查看").tag(Int?.some(days)) } else { Text("从不").tag(Int?.none) }
                }
            }
            .modifier(MenuTint())
            Picker("自动下载", selection: change(\.prefetch)) {
                Text("始终").tag(MediaPolicy.Prefetch.always)
                Text("仅 Wi‑Fi").tag(MediaPolicy.Prefetch.wifi)
                Text("打开时下载").tag(MediaPolicy.Prefetch.never)
            }
            .modifier(MenuTint())
            Button("清空媒体缓存", role: .destructive) { isClearing = true }.disabled(usage.count == 0)
                .confirmationDialog("清空媒体缓存？", isPresented: $isClearing, titleVisibility: .visible) {
                    Button("清空", role: .destructive) {
                        Task {
                            try? await diary.media.clear()
                            ImageLoader.shared.clear()
                            usage = await diary.media.usage()
                        }
                    }
                } message: { Text("再次查看时会重新下载。等待上传的不受影响。") }
        } header: {
            Text("照片与视频")
        } footer: {
            Text("超过上限时，最久没有看过的先被清理。清理的只是本机副本，服务器上的原件始终保留；日记文字始终全部保存在本机。")
        }
    }

    private func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .memory)) }

    private func change<Value>(_ path: WritableKeyPath<MediaPolicy, Value>) -> Binding<Value> {
        Binding { policy[keyPath: path] } set: { value in
            policy[keyPath: path] = value
            let policy = policy
            Task {
                await diary.media.setPolicy(policy)
                usage = await diary.media.usage()
                diary.prefetch()
            }
        }
    }
}

/// The palette's colour for a picker's value. The menu button is made anew
/// with the palette, as it keeps the colour it was made with.
private struct MenuTint: ViewModifier {
    func body(content: Content) -> some View { content.tint(.accent).id(Theme.shared.palette) }
}

/// Every palette as a small picture of the home screen.
private struct PalettePicker: View {
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 14) {
            ForEach(Palette.allCases, id: \.self) { palette in
                let isChosen = palette == Theme.shared.palette
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) { Theme.shared.palette = palette }
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    VStack(spacing: 6) {
                        picture(PaletteColors.of(palette), isChosen: isChosen)
                        Text(palette.title).font(.caption.weight(isChosen ? .semibold : .regular)).foregroundStyle(isChosen ? .accent : .ink)
                    }
                    .contentShape(.rect)
                }
                // Without a style of its own, tapping the row would press them all.
                .buttonStyle(PressableStyle())
                .accessibilityIdentifier("palette-\(palette.rawValue)")
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .padding(.vertical, 8)
    }

    private func picture(_ colors: PaletteColors, isChosen: Bool) -> some View {
        VStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 7).fill(colors.gradient).frame(height: 28)
            HStack(spacing: 5) {
                Circle().fill(Color(uiColor: colors.accent)).frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(Color(uiColor: colors.ink).opacity(0.7)).frame(height: 3)
                    Capsule().fill(Color(uiColor: colors.faded).opacity(0.5)).frame(width: 26, height: 3)
                }
            }
            .padding(6)
            .background(Color(uiColor: colors.wash), in: .rect(cornerRadius: 7))
        }
        .padding(7)
        .background(Color(uiColor: colors.paper), in: .rect(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13).strokeBorder(Color(uiColor: isChosen ? colors.accent : colors.line), lineWidth: isChosen ? 2.5 : 1)
        }
    }
}

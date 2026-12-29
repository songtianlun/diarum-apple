import BackgroundTasks
import SwiftUI

@main
struct DiarumApp: App {
    static let refreshTask = "app.diarum.client.refresh"

    @State private var model = AppModel()
    @Environment(\.scenePhase) private var phase
    @AppStorage("appearance") private var appearance = Appearance.system

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(appearance.colorScheme)
        }
        .onChange(of: phase) { _, phase in
            switch phase {
            case .active: model.diary?.becomeActive()
            case .background:
                model.diary?.enterBackground()
                Self.scheduleRefresh()
            default: break
            }
        }
        .backgroundTask(.appRefresh(Self.refreshTask)) {
            await Self.scheduleRefresh()
            await model.diary?.sync()
        }
    }

    private static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

enum Appearance: String, CaseIterable {
    case system, light, dark

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let diary = model.diary {
                MainView().environment(diary).id(ObjectIdentifier(diary))
            } else {
                SignInView()
            }
        }
        .tint(.accent)
    }
}

struct MainView: View {
    @Environment(DiaryModel.self) private var diary

    var body: some View {
        TabView {
            JournalView().tabItem { Label("日记", systemImage: "book.closed") }
            CalendarView().tabItem { Label("日历", systemImage: "calendar") }
            PhotosView().tabItem { Label("照片", systemImage: "photo.on.rectangle.angled") }
            SettingsView().tabItem { Label("设置", systemImage: "gearshape") }
        }
        .sheet(isPresented: Bindable(diary).signingInAgain) { SignInView(expired: diary.session) }
    }
}

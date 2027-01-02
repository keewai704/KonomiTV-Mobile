import KonomiCore
import SwiftUI

/// 画面の行き先。どのタブの NavigationStack からでも同じ画面を開ける。
enum Route: Hashable {
    case videos
    case video(RecordedProgram)
    case seriesList
    case series(Int)
    case program(Program)
    case reservation(Reservation)
    case conditions
    case condition(ReservationCondition?)
    case ranking
    case captures
    case capturePrograms
    case captureProgram(CaptureProgram)
    /// 放送中の番組のキャプチャ。
    case programCaptures(CaptureQuery.Event, String)
    case recordedCaptures(Int, String)
    case captureTags
    case tagCaptures(CaptureTag)
    case offline
    case mylist
    case history
}

extension View {
    func withRoutes() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .videos: VideoListScreen()
            case .video(let p): VideoDetailScreen(program: p)
            case .seriesList: SeriesListScreen()
            case .series(let id): SeriesScreen(id: id)
            case .program(let p): ProgramDetailScreen(program: p, pushed: true)
            case .reservation(let r): ReservationDetailScreen(reservation: r)
            case .conditions: ConditionsScreen()
            case .condition(let c): ConditionEditor(condition: c)
            case .ranking: RankingScreen()
            case .captures: CapturesScreen()
            case .capturePrograms: CaptureProgramsScreen()
            case .captureProgram(let p): CapturesScreen(scope: .program(p))
            case .programCaptures(let e, let title): CapturesScreen(scope: .event(e, title))
            case .recordedCaptures(let id, let title): CapturesScreen(scope: .recorded(id, title))
            case .captureTags: CaptureTagsScreen()
            case .tagCaptures(let t): CapturesScreen(scope: .tag(t))
            case .offline: OfflineScreen()
            case .mylist: MyListScreen()
            case .history: HistoryScreen()
            }
        }
    }
}

/// 再生する対象。全画面のプレーヤーで開く。
enum PlaybackItem: Identifiable, Hashable {
    case live(LiveChannel)
    case video(RecordedProgram)

    var id: String {
        switch self {
        case .live(let c): "live-\(c.id)"
        case .video(let p): "video-\(p.id)"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.phase {
        case .setup:
            SetupScreen()
        case .connecting:
            ProgressView().controlSize(.large)
        case .ready:
            MainTabs()
        }
    }
}

enum AppTab: String, Hashable {
    case tv, videos, timetable, reservations, recordings, series, captures, offline, mylist, history, search
}

struct MainTabs: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @SceneStorage("selectedTab") private var tab: AppTab = .tv
    @AppStorage("tabCustomization") private var customization: TabViewCustomization

    var body: some View {
        @Bindable var model = model
        TabView(selection: $tab) {
            Tab("テレビ", systemImage: "tv", value: AppTab.tv) { stack { TVScreen() } }
                .customizationID("tv")
            Tab("ビデオ", systemImage: "play.rectangle.on.rectangle", value: AppTab.videos) { stack { VideosHomeScreen() } }
                .customizationID("videos")
            Tab("番組表", systemImage: "calendar", value: AppTab.timetable) { stack { TimetableScreen() } }
                .customizationID("timetable")
            Tab("録画予約", systemImage: "record.circle", value: AppTab.reservations) { stack { ReservationsScreen() } }
                .customizationID("reservations")

            // iPhone のタブバーは 5 つまで。ライブラリの各項目は「ビデオ」の先頭から開く
            if showsSidebarItems {
                TabSection("ライブラリ") {
                    Tab("録画番組", systemImage: "play.rectangle", value: AppTab.recordings) { stack { VideoListScreen() } }
                        .customizationID("recordings")
                    Tab("シリーズ", systemImage: "square.stack", value: AppTab.series) { stack { SeriesListScreen() } }
                        .customizationID("series")
                    Tab("キャプチャ", systemImage: "camera.viewfinder", value: AppTab.captures) { stack { CapturesScreen() } }
                        .customizationID("captures")
                    Tab("オフライン保存", systemImage: "arrow.down.circle", value: AppTab.offline) { stack { OfflineScreen() } }
                        .customizationID("offline")
                    Tab("マイリスト", systemImage: "star", value: AppTab.mylist) { stack { MyListScreen() } }
                        .customizationID("mylist")
                    Tab("視聴履歴", systemImage: "clock.arrow.circlepath", value: AppTab.history) { stack { HistoryScreen() } }
                        .customizationID("history")
                }
                .customizationID("librarySection")
                .defaultVisibility(.hidden, for: .tabBar)
            }

            Tab(value: AppTab.search, role: .search) { stack { SearchScreen() } }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabViewCustomization($customization)
        .accessibilityHidden(model.playing != nil && !model.playerMinimized)
        // 全画面の表示ではなく重ねて置く。PiP の間も閉じずに隠しておき、アプリに戻すときにそのまま出す。
        .overlay {
            if let item = model.playing {
                PlayerScreen(item: item)
                    .opacity(model.playerMinimized ? 0 : 1)
                    .allowsHitTesting(!model.playerMinimized)
                    .accessibilityHidden(model.playerMinimized)
                    .transition(.move(edge: .bottom))
            }
        }
        .overlay(alignment: .bottom) {
            ToastView().padding(.bottom, 56)
        }
        .sheet(isPresented: $model.showsAccount) { AccountSheet() }
        .animation(.smooth(duration: 0.3), value: model.playing != nil)
        .animation(.smooth(duration: 0.3), value: model.playerMinimized)
        // 幅が狭くなって項目が消えたら、同じものを開ける「ビデオ」に移る
        .onChange(of: showsSidebarItems, initial: true) { _, shown in
            if !shown, [.recordings, .series, .captures, .offline, .mylist, .history].contains(tab) { tab = .videos }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await RecordedStreamProxy.shared.recover() } }
            if phase == .active { Task { await model.refresh() } }
        }
    }

    private var showsSidebarItems: Bool { UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular }

    private func stack<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        NavigationStack { content().withRoutes() }
    }
}

/// 画面の下に短く出す知らせ。シートの上にも出せるよう、必要な画面に重ねる。
struct ToastView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let t = model.toast {
            Text(t)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
                .padding(.horizontal).padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
                .onAppear { AccessibilityNotification.Announcement(t).post() }
        }
    }
}

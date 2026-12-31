import KonomiCore
import SwiftUI

/// ライブラリ (iPhone のタブ)。iPad ではサイドバーに各項目が並ぶ。
struct LibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var offline = OfflineVideoStore.shared

    var body: some View {
        List {
            Section {
                NavigationLink(value: Route.captures) { Label("キャプチャ", systemImage: "camera.viewfinder") }
                NavigationLink(value: Route.offline) {
                    LabeledContent { Text("\(offline.items.count)") } label: {
                        Label("オフライン保存", systemImage: "arrow.down.circle")
                    }
                }
                NavigationLink(value: Route.mylist) {
                    LabeledContent { Text("\(settings.synced.mylist.count)") } label: { Label("マイリスト", systemImage: "star") }
                }
                NavigationLink(value: Route.history) { Label("視聴履歴", systemImage: "clock.arrow.circlepath") }
            }
            if !settings.synced.history.isEmpty {
                Section {
                    ResumeShelf()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle("ライブラリ")
        .accountToolbar()
    }
}

private struct ResumeShelf: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var items: [RecordedProgram] = []

    var body: some View {
        Shelf(title: "続きから再生", destination: .history) {
            ForEach(items) { p in
                VideoCardButton(program: p)
                    .modifier(ShelfItem())
            }
        }
        .padding(.vertical, 8)
        .task(id: settings.recentHistory.prefix(10).map(\.videoID)) {
            let ids = settings.recentHistory.prefix(10).map(\.videoID)
            guard let r = try? await model.client?.videos(ids: ids) else { return }
            let byID = Dictionary(r.recordedPrograms.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            items = ids.compactMap { byID[$0] }
        }
    }
}

// MARK: - マイリスト・視聴履歴

/// マイリストの 1 件。シリーズと録画番組が混ざる。
enum MyListEntry: Identifiable {
    case video(RecordedProgram, MyListItem)
    case series(Series, MyListItem)

    var item: MyListItem {
        switch self {
        case .video(_, let i), .series(_, let i): i
        }
    }
    var id: MyListItem { item }
    /// シリーズは、いちばん新しい回の放送日時で並べる。
    var date: Date {
        switch self {
        case .video(let p, _): p.startTime
        case .series(let s, _): s.allEpisodes.map(\.startTime).max() ?? .distantPast
        }
    }

    /// 渡した順に返す。削除された番組は飛ばす。
    static func load(_ items: [MyListItem], client: APIClient) async -> [MyListEntry] {
        let ids = items.filter { $0.type == .video }.map(\.id)
        var videos: [Int: RecordedProgram] = [:]
        for start in stride(from: 0, to: ids.count, by: 30) {
            guard let r = try? await client.videos(ids: Array(ids[start..<min(start + 30, ids.count)])) else { continue }
            for p in r.recordedPrograms { videos[p.id] = p }
        }
        let series = await withTaskGroup(of: Series?.self) { group in
            for i in items where i.type == .series { group.addTask { try? await client.series(i.id) } }
            var out: [Int: Series] = [:]
            for await s in group { if let s { out[s.id] = s } }
            return out
        }
        return items.compactMap { i in
            switch i.type {
            case .video: videos[i.id].map { .video($0, i) }
            case .series: series[i.id].map { .series($0, i) }
            }
        }
    }
}

struct MyListScreen: View {
    enum Order: String, CaseIterable, Identifiable {
        case addedDesc, addedAsc, recordedDesc, recordedAsc
        var id: String { rawValue }
        var label: String {
            switch self {
            case .addedDesc: "追加が新しい順"
            case .addedAsc: "追加が古い順"
            case .recordedDesc: "録画が新しい順"
            case .recordedAsc: "録画が古い順"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @AppStorage("mylist.order") private var order: Order = .addedDesc
    @State private var entries: [MyListEntry]?

    private struct Key: Hashable { var items: [MyListItem]; var version: Int }

    var body: some View {
        let items = settings.synced.mylist
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 320), spacing: 14, alignment: .top)], spacing: 20) {
                ForEach(sorted.filter { items.contains($0.item) }) { e in
                    switch e {
                    case .video(let p, _): VideoCardButton(program: p)
                    case .series(let s, _): SeriesCard(series: s)
                    }
                }
            }
            .padding()
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("マイリストは空です", systemImage: "star",
                                       description: Text("録画番組やシリーズを長押しして「マイリストに追加」を選ぶと、ここに並びます。"))
            } else if entries == nil { ProgressView().controlSize(.large) }
        }
        .navigationTitle("マイリスト")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("並び順", selection: $order) { ForEach(Order.allCases) { Text($0.label).tag($0) } }
                } label: { Label("並び順", systemImage: "arrow.up.arrow.down") }
            }
        }
        .task(id: Key(items: items, version: model.libraryVersion)) { await load(items) }
        .refreshable { await load(settings.synced.mylist) }
    }

    private func load(_ items: [MyListItem]) async {
        guard let c = model.client else { return }
        let e = await MyListEntry.load(items, client: c)
        if !Task.isCancelled { entries = e }
    }

    private var sorted: [MyListEntry] {
        let e = entries ?? []
        return switch order {
        case .addedDesc: e.sorted { $0.item.createdAt > $1.item.createdAt }
        case .addedAsc: e.sorted { $0.item.createdAt < $1.item.createdAt }
        case .recordedDesc: e.sorted { $0.date > $1.date }
        case .recordedAsc: e.sorted { $0.date < $1.date }
        }
    }
}

struct HistoryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var programs: [Int: RecordedProgram] = [:]
    @State private var loaded = false
    @State private var confirmsClear = false

    var body: some View {
        let ids = settings.recentHistory.map(\.videoID)
        List {
            ForEach(ids.compactMap { programs[$0] }) { p in
                VideoCardButton(program: p, row: true)
                    .swipeActions {
                        Button("履歴から削除", systemImage: "clock.badge.xmark", role: .destructive) {
                            settings.synced.history.removeAll { $0.videoID == p.id }
                        }
                    }
            }
        }
        .listStyle(.plain)
        .overlay {
            if ids.isEmpty {
                ContentUnavailableView("視聴履歴はありません", systemImage: "clock.arrow.circlepath",
                                       description: Text("録画番組を再生すると、ここに表示されます。"))
            } else if !loaded { ProgressView().controlSize(.large) }
        }
        .navigationTitle("視聴履歴")
        .toolbar {
            if !ids.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { Button("すべて消去", systemImage: "trash") { confirmsClear = true } }
            }
        }
        .confirmationDialog("視聴履歴をすべて消去しますか？", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("すべて消去", role: .destructive) { settings.synced.history.removeAll() }
        } message: { Text("続きから再生する位置も消えます。") }
        .task(id: ids) {
            let missing = ids.filter { programs[$0] == nil }
            if let c = model.client {
                for start in stride(from: 0, to: missing.count, by: 30) {
                    guard let r = try? await c.videos(ids: Array(missing[start..<min(start + 30, missing.count)])) else { continue }
                    for p in r.recordedPrograms { programs[p.id] = p }
                }
            }
            loaded = true
        }
    }
}

// MARK: - 検索

struct SearchScreen: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var scope = 0
    @State private var videos: [RecordedProgram]?
    @State private var videoTotal = 0
    @State private var page = 1
    @State private var programs: [Program]?
    @State private var shown: Program?
    @State private var searching = false
    @State private var error: String?
    @State private var condition = ProgramSearchCondition()
    @State private var editsCondition = false
    @State private var savesCondition = false
    @State private var channels: [Channel] = []
    @AppStorage("search.recent") private var recentData = Data()

    private var recents: [String] { (try? JSONDecoder().decode([String].self, from: recentData)) ?? [] }
    /// キーワード以外に指定した条件があるか。
    private var hasCondition: Bool {
        var c = condition
        c.keyword = ""
        return c != ProgramSearchCondition()
    }

    var body: some View {
        List {
            if scope == 0, let videos {
                ForEach(videos) { v in
                    VideoCardButton(program: v, row: true)
                        .onAppear { if v.id == videos.last?.id, videos.count < videoTotal { Task { await more() } } }
                }
            } else if scope == 1, let programs {
                ForEach(programs) { row($0) }
            } else if query.isEmpty, !recents.isEmpty {
                Section("最近の検索") {
                    ForEach(recents, id: \.self) { r in
                        Button { query = r; run() } label: { Label(r, systemImage: "clock.arrow.circlepath").foregroundStyle(Color.primary) }
                            .swipeActions { Button("削除", systemImage: "trash", role: .destructive) { remember(recents.filter { $0 != r }) } }
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if searching { ProgressView().controlSize(.large) }
            else if let error { ContentUnavailableView("検索できませんでした", systemImage: "exclamationmark.triangle", description: Text(error)) }
            else if scope == 0 ? videos?.isEmpty == true : programs?.isEmpty == true { ContentUnavailableView.search(text: query) }
            else if (scope == 0 ? videos == nil : programs == nil), recents.isEmpty || !query.isEmpty {
                ContentUnavailableView("録画番組と番組表を検索", systemImage: "magnifyingglass")
            }
        }
        .navigationTitle("検索")
        .searchable(text: $query, prompt: scope == 0 ? "録画番組" : "これから放送する番組")
        .searchScopes($scope, activation: .onSearchPresentation) {
            Text("録画番組").tag(0)
            Text("番組表").tag(1)
        }
        .onSubmit(of: .search) { run() }
        .onChange(of: scope) { run() }
        .onChange(of: query) { _, q in if q.isEmpty { videos = nil; programs = nil; error = nil } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("番組検索の条件", systemImage: hasCondition ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
                    condition.keyword = query
                    editsCondition = true
                }
            }
        }
        .sheet(item: $shown) { p in
            NavigationStack { ProgramDetailScreen(program: p, channel: channels.first { $0.id == p.channelID }).withRoutes() }
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $editsCondition) {
            NavigationStack {
                Form {
                    SearchConditionSections(condition: $condition, channels: channels, forReservation: false)
                    Section {
                        if model.isEDCB {
                            Button("この条件で自動予約を作成…") { editsCondition = false; savesCondition = true }
                                .disabled(condition.keyword.isEmpty)
                        }
                        Button("条件をリセット", role: .destructive) { condition = ProgramSearchCondition() }
                    }
                }
                .navigationTitle("番組検索の条件")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { editsCondition = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("検索") {
                            editsCondition = false
                            query = condition.keyword
                            if scope == 1 { run() } else { scope = 1 }
                        }
                        .buttonStyle(.glassProminent)
                    }
                }
            }
        }
        .sheet(isPresented: $savesCondition) {
            NavigationStack { ConditionEditor(condition: nil, initial: condition).withRoutes() }
        }
        .task { channels = (try? await model.client?.channels().all.map(\.channel)) ?? [] }
    }

    private func row(_ p: Program) -> some View {
        Button { shown = p } label: {
            HStack(alignment: .top, spacing: 12) {
                if let c = channels.first(where: { $0.id == p.channelID }) { ChannelLogo(channel: c, height: 30) }
                VStack(alignment: .leading, spacing: 3) {
                    Text([channels.first { $0.id == p.channelID }?.name, "\(p.startTime.monthDayWeekday) \(p.timeRange)"].compactMap { $0 }.joined(separator: "・"))
                        .font(.caption).foregroundStyle(.secondary)
                    Text(p.title).font(.headline)
                    if !p.description.isEmpty { Text(p.description).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func remember(_ list: [String]) { recentData = (try? JSONEncoder().encode(Array(list.prefix(10)))) ?? Data() }

    private func run() {
        guard !query.isEmpty || (scope == 1 && hasCondition) else { return }
        if !query.isEmpty { remember([query] + recents.filter { $0 != query }) }
        Task { await search() }
    }

    private func search() async {
        guard let c = model.client else { return }
        let q = query, s = scope
        searching = true
        defer { searching = false }
        do {
            if s == 0 {
                let r = try await c.searchVideos(q)
                guard q == query, s == scope else { return }
                (videos, videoTotal, page) = (r.recordedPrograms, r.total, 1)
            } else {
                condition.keyword = q
                let r = try await c.searchPrograms(condition).programs
                guard q == query, s == scope else { return }
                programs = r
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func more() async {
        let q = query
        guard let r = try? await model.client?.searchVideos(q, page: page + 1), q == query else { return }
        page += 1
        videos = (videos ?? []) + r.recordedPrograms.filter { p in videos?.contains { $0.id == p.id } != true }
    }
}

// MARK: - オフライン保存

struct OfflineScreen: View {
    @Environment(AppModel.self) private var model
    @State private var store = OfflineVideoStore.shared

    var body: some View {
        List {
            if !store.items.isEmpty {
                Section {
                    ForEach(store.items) { item in
                        Button {
                            if item.state == .done { model.playing = .video(item.program) }
                        } label: {
                            HStack(spacing: 12) {
                                VideoThumbnail(program: item.program, showsDuration: false).frame(width: 110)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.program.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                    status(item)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            NavigationLink(value: Route.video(item.program)) { Label("番組の詳細", systemImage: "info.circle") }
                            if item.state == .failed {
                                Button("再試行", systemImage: "arrow.clockwise") { store.retry(item.id, client: model.client) }
                            }
                            Button(item.state == .done || item.state == .failed ? "削除" : "保存をキャンセル", systemImage: "trash", role: .destructive) {
                                store.delete(item.id)
                            }
                        }
                        .swipeActions {
                            Button("削除", systemImage: "trash", role: .destructive) { store.delete(item.id) }
                            if item.state == .failed {
                                Button("再試行", systemImage: "arrow.clockwise") { store.retry(item.id, client: model.client) }
                            }
                        }
                    }
                } footer: {
                    Text("使用中 \(Format.bytes(store.totalBytes))。保存が終わるまで、アプリを開いたままにしてください。")
                }
            }
        }
        .overlay {
            if store.items.isEmpty {
                ContentUnavailableView("オフライン保存した番組はありません", systemImage: "arrow.down.circle",
                                       description: Text("録画番組の「オフライン」を押すと、通信なしで見られるように保存します。"))
            }
        }
        .navigationTitle("オフライン保存")
    }

    @ViewBuilder private func status(_ item: OfflineItem) -> some View {
        switch item.state {
        case .waiting:
            Text("待機中").font(.caption).foregroundStyle(.secondary)
        case .downloading:
            ProgressView(value: item.progress) {
                Text("\(Int(item.progress * 100))%・\(Format.bytes(item.bytes))").font(.caption).foregroundStyle(.secondary)
            }
        case .done:
            Text("\(item.qualityLabel)・\(Format.bytes(item.bytes))").font(.caption).foregroundStyle(.secondary)
        case .failed:
            Label(item.error ?? "失敗しました", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
        }
    }
}

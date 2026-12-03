import KonomiCore
import SwiftUI

// MARK: - ビデオのホーム

struct VideosHomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    private struct Home {
        var latest: [RecordedProgram]
        var resume: [RecordedProgram]
        var mylist: [RecordedProgram]
    }

    var body: some View {
        Loader(id: settings.history.count + settings.mylist.count * 1000) {
            guard let c = model.client else { throw APIError.invalidServerURL }
            async let latest = c.videos(page: 1)
            let resumeIDs = Array(settings.history.prefix(15).map(\.videoID))
            let mylistIDs = Array(settings.mylist.prefix(15).map(\.id))
            let byID = Dictionary(
                ((try? await c.videos(ids: resumeIDs + mylistIDs))?.recordedPrograms ?? []).map { ($0.id, $0) },
                uniquingKeysWith: { a, _ in a })
            return Home(latest: (try await latest).recordedPrograms,
                        resume: resumeIDs.compactMap { byID[$0] },
                        mylist: mylistIDs.compactMap { byID[$0] })
        } content: { home in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    shelf("新着の録画番組", .videos, home.latest)
                    if !home.resume.isEmpty { shelf("続きから再生", .history, home.resume) }
                    if !home.mylist.isEmpty { shelf("マイリスト", .mylist, home.mylist) }
                    if home.latest.isEmpty {
                        ContentUnavailableView("録画番組がありません", systemImage: "play.rectangle.on.rectangle")
                    }
                }
                .padding(.vertical)
            }
        }
        .navigationTitle("ビデオ")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: Route.seriesList) {
                    Label("シリーズ", systemImage: "square.grid.2x2")
                }
            }
        }
        .accountToolbar()
    }

    private func shelf(_ title: String, _ route: Route, _ items: [RecordedProgram]) -> some View {
        Shelf(title: title, destination: route) {
            ForEach(items) { p in
                VideoCardButton(program: p)
                    .containerRelativeFrame(.horizontal) { w, _ in w < 500 ? w * 0.56 : min(w * 0.3, 300) }
            }
        }
    }
}

/// カードを押すと再生、長押しで操作。
struct VideoCardButton: View {
    let program: RecordedProgram
    var row = false
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Button {
            model.playing = .video(program)
        } label: {
            if row { VideoRow(program: program) } else { VideoCard(program: program) }
        }
        .buttonStyle(.plain)
        .contextMenu {
            let inList = settings.isInMyList(program.id)
            Button(inList ? "マイリストから削除" : "マイリストに追加", systemImage: inList ? "star.slash" : "star") {
                settings.toggleMyList(program.id)
            }
            NavigationLink(value: Route.video(program)) { Label("番組の詳細", systemImage: "info.circle") }
            if let s = program.seriesID {
                NavigationLink(value: Route.series(s)) { Label("シリーズを表示", systemImage: "square.stack") }
            }
        }
    }
}

// MARK: - 録画番組の一覧

struct VideoListScreen: View {
    @Environment(AppModel.self) private var model
    @AppStorage("videos.order") private var order: VideoOrder = .desc
    @AppStorage("videos.grid") private var grid = true
    @State private var query = ""
    @State private var items: [RecordedProgram] = []
    @State private var total = 0
    @State private var page = 0
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            if grid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 320), spacing: 14, alignment: .top)],
                          spacing: 20) { cells }
                    .padding(.horizontal)
            } else {
                LazyVStack(alignment: .leading, spacing: 14) { rows }
                    .padding(.horizontal)
            }
        }
        .overlay {
            if items.isEmpty {
                if let error { ContentUnavailableView("読み込めませんでした", systemImage: "exclamationmark.triangle", description: Text(error)) }
                else if loading { ProgressView().controlSize(.large) }
                else if !query.isEmpty { ContentUnavailableView.search(text: query) }
                else { ContentUnavailableView("録画番組がありません", systemImage: "play.rectangle.on.rectangle") }
            }
        }
        .navigationTitle("録画番組")
        .navigationSubtitle(total > 0 ? "\(Format.count(total)) 番組" : "")
        .searchable(text: $query, prompt: "録画番組を検索")
        .onSubmit(of: .search) { Task { await reload() } }
        .onChange(of: query) { _, q in if q.isEmpty { Task { await reload() } } }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("並び順", selection: $order) {
                        ForEach(VideoOrder.allCases) { Text($0.label).tag($0) }
                    }
                } label: { Label("並び順", systemImage: "arrow.up.arrow.down") }
                Button(grid ? "リスト表示" : "グリッド表示", systemImage: grid ? "list.bullet" : "square.grid.2x2") {
                    grid.toggle()
                }
            }
        }
        .refreshable { await reload() }
        .task(id: order) { await reload() }
    }

    @ViewBuilder private var cells: some View {
        ForEach(items) { p in
            VideoCardButton(program: p).onAppear { more(after: p) }
        }
    }

    @ViewBuilder private var rows: some View {
        ForEach(items) { p in
            VideoCardButton(program: p, row: true).onAppear { more(after: p) }
            Divider()
        }
    }

    private func more(after p: RecordedProgram) {
        if p.id == items.last?.id, items.count < total { Task { await load(page: page + 1) } }
    }

    private func reload() async {
        page = 0
        await load(page: 1, replace: true)
    }

    private func load(page: Int, replace: Bool = false) async {
        guard let c = model.client, !loading || replace else { return }
        loading = true
        defer { loading = false }
        do {
            let r = query.isEmpty ? try await c.videos(order: order, page: page)
                                  : try await c.searchVideos(query, order: order, page: page)
            if replace { items = r.recordedPrograms } else { items += r.recordedPrograms.filter { n in !items.contains { $0.id == n.id } } }
            total = r.total
            self.page = page
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - 録画番組の詳細

struct VideoDetailScreen: View {
    let program: RecordedProgram
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Button { model.playing = .video(program) } label: {
                    VideoThumbnail(program: program, showsDuration: false)
                        .overlay {
                            Image(systemName: "play.fill")
                                .font(.title)
                                .frame(width: 64, height: 64)
                                .glassEffect(.regular.interactive(), in: .circle)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("再生")
                VideoInfoView(program: program)
            }
            .padding()
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(program.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 録画番組の題名・操作・説明。詳細画面とプレーヤーの下で使う。
struct VideoInfoView: View {
    let program: RecordedProgram
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var showsFileInfo = false
    @State private var confirmsDelete = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(program.title).font(.title3.bold())
                Text([program.channel?.name, "\(program.startTime.longDateTime) 〜 \(program.endTime.hourMinute)"]
                    .compactMap { $0 }.joined(separator: "・"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            actions
            Picker("表示", selection: $tab) {
                Text("番組情報").tag(0)
                if program.seriesID != nil { Text("シリーズ").tag(1) }
            }
            .pickerStyle(.segmented)
            if tab == 0 {
                ProgramDescription(description: program.description, detail: program.detail, genres: program.genres)
            } else if let s = program.seriesID {
                SeriesEpisodes(id: s, current: program.id)
            }
        }
        .sheet(isPresented: $showsFileInfo) { FileInfoSheet(program: program) }
        .confirmationDialog("この録画番組をサーバーから削除しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("削除", role: .destructive) { run { try await $0.deleteVideo(program.id) }; dismiss() }
        } message: {
            Text("録画ファイルも削除され、元に戻せません。")
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {}
    }

    private var actions: some View {
        let inList = settings.isInMyList(program.id)
        return HStack(spacing: 8) {
            ActionTile(title: "マイリスト", systemImage: inList ? "star.fill" : "star") { settings.toggleMyList(program.id) }
            ActionTile(title: "オフライン", systemImage: "arrow.down.circle") {
                OfflineVideoStore.shared.download(program, client: model.client, quality: settings.videoQualityWiFi)
                message = "オフライン保存を始めました。"
            }
            if let c = model.client {
                ShareLink(item: c.downloadURL(program.id)) {
                    ActionTileLabel(title: "ダウンロード", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.plain)
            }
            ActionTile(title: "ファイル情報", systemImage: "info.circle") { showsFileInfo = true }
            Menu {
                if model.isAdmin {
                    Button("メタデータを再解析", systemImage: "arrow.clockwise") {
                        run { try await $0.reanalyzeVideo(program.id) }
                        message = "再解析を始めました。"
                    }
                    Button("サムネイルを再作成", systemImage: "photo") {
                        run { try await $0.regenerateThumbnail(program.id) }
                        message = "サムネイルの再作成を始めました。"
                    }
                    Button("録画ファイルを削除", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                }
                if let s = program.seriesID {
                    NavigationLink(value: Route.series(s)) { Label("シリーズを表示", systemImage: "square.stack") }
                }
            } label: {
                ActionTileLabel(title: "その他", systemImage: "ellipsis")
            }
            .buttonStyle(.plain)
        }
    }

    private func run(_ f: @escaping @Sendable (APIClient) async throws -> Void) {
        guard let c = model.client else { return }
        Task {
            do { try await f(c) } catch { message = error.localizedDescription }
        }
    }
}

struct ActionTile: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { ActionTileLabel(title: title, systemImage: systemImage) }
            .buttonStyle(.plain)
    }
}

struct ActionTileLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage).font(.title3).foregroundStyle(.tint)
            Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 58)
        .background(.fill.tertiary, in: .rect(cornerRadius: 14))
        .contentShape(.rect)
    }
}

/// 番組の説明と詳細 (出演者など)。
struct ProgramDescription: View {
    let description: String
    let detail: [String: String]
    let genres: [Genre]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !description.isEmpty {
                Text(description).font(.callout).textSelection(.enabled)
            }
            ForEach(detail.keys.sorted(), id: \.self) { key in
                VStack(alignment: .leading, spacing: 4) {
                    Text(key).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Text(detail[key] ?? "").font(.callout).textSelection(.enabled)
                }
            }
            if !genres.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("ジャンル").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(genres, id: \.self) { g in
                        Text("\(g.major) / \(g.middle)").font(.callout)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FileInfoSheet: View {
    let program: RecordedProgram
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let v = program.recordedVideo
        NavigationStack {
            List {
                Section("ファイル") {
                    LabeledContent("ファイル名", value: v.fileName)
                    LabeledContent("パス") { Text(v.filePath).textSelection(.enabled) }
                    LabeledContent("サイズ", value: Format.bytes(v.fileSize))
                    LabeledContent("形式", value: v.containerFormat)
                    if let s = v.recordingStartTime, let e = v.recordingEndTime {
                        LabeledContent("録画期間", value: "\(s.longDateTime) 〜 \(e.hourMinute)")
                    }
                    LabeledContent("長さ", value: Format.clock(v.duration))
                    if program.isPartiallyRecorded { LabeledContent("状態", value: "一部のみ録画") }
                }
                Section("映像") {
                    LabeledContent("コーデック", value: [v.videoCodec, v.videoCodecProfile].compactMap { $0 }.joined(separator: " "))
                    LabeledContent("解像度", value: "\(v.videoResolutionWidth)×\(v.videoResolutionHeight)\(v.videoScanType == "Interlaced" ? "i" : "p")")
                    if let f = v.videoFrameRate { LabeledContent("フレームレート", value: String(format: "%.2f fps", f)) }
                }
                Section("音声") {
                    LabeledContent("主音声", value: "\(v.primaryAudioCodec) \(v.primaryAudioChannel)")
                    if let c = v.secondaryAudioCodec {
                        LabeledContent("副音声", value: "\(c) \(v.secondaryAudioChannel ?? "")")
                    }
                }
                if let cm = v.cmSections, !cm.isEmpty {
                    Section("CM 区間") {
                        ForEach(cm, id: \.self) { s in
                            Text("\(Format.clock(s.startTime)) 〜 \(Format.clock(s.endTime))").monospacedDigit()
                        }
                    }
                }
            }
            .navigationTitle("ファイル情報")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完了", systemImage: "checkmark") { dismiss() } }
            }
        }
    }
}

// MARK: - シリーズ

struct SeriesListScreen: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var submitted = ""

    var body: some View {
        Loader(id: submitted) {
            guard let c = model.client else { throw APIError.invalidServerURL }
            return submitted.isEmpty ? try await c.series() : try await c.searchSeries(submitted)
        } content: { list in
            List(list.seriesList) { s in
                NavigationLink(value: Route.series(s.id)) {
                    HStack(spacing: 12) {
                        if let first = s.allEpisodes.first {
                            VideoThumbnail(program: first, showsDuration: false).frame(width: 110)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.title).font(.headline).lineLimit(2)
                            Text("\(s.allEpisodes.count) 話").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .overlay {
                if list.seriesList.isEmpty { ContentUnavailableView("シリーズがありません", systemImage: "square.stack") }
            }
        }
        .navigationTitle("シリーズ")
        .searchable(text: $query, prompt: "シリーズを検索")
        .onSubmit(of: .search) { submitted = query }
        .onChange(of: query) { _, q in if q.isEmpty { submitted = "" } }
    }
}

struct SeriesScreen: View {
    let id: Int
    @Environment(AppModel.self) private var model

    var body: some View {
        Loader(id: id) {
            guard let c = model.client else { throw APIError.invalidServerURL }
            return try await c.series(id)
        } content: { s in
            List {
                if !s.description.isEmpty {
                    Section { Text(s.description).font(.callout) }
                }
                ForEach(s.broadcastPeriods, id: \.self) { period in
                    Section("\(period.channel.name)・\(period.startDate) 〜 \(period.endDate)") {
                        ForEach(period.recordedPrograms) { p in VideoCardButton(program: p, row: true) }
                    }
                }
            }
            .navigationTitle(s.title)
        }
    }
}

/// プレーヤーの下に出すシリーズの他の回。
struct SeriesEpisodes: View {
    let id: Int
    let current: Int
    @Environment(AppModel.self) private var model
    @State private var series: Series?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if let series {
                ForEach(series.allEpisodes) { p in
                    VideoCardButton(program: p, row: true)
                        .opacity(p.id == current ? 0.5 : 1)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .task(id: id) { series = try? await model.client?.series(id) }
    }
}

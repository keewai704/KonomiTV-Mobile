import KonomiCore
import SwiftUI

// MARK: - ビデオのホーム

struct VideosHomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    private struct Home {
        var latest: [RecordedProgram]
        var resume: [RecordedProgram]
        var mylist: [MyListEntry]
    }

    private struct Key: Hashable {
        var history: [Int]
        var mylist: [MyListItem]
        var version: Int
    }

    var body: some View {
        let history = settings.recentHistory.prefix(15).map(\.videoID)
        let mylist = Array(settings.synced.mylist.sorted { $0.createdAt > $1.createdAt }.prefix(15))
        Loader(id: Key(history: history, mylist: mylist, version: model.libraryVersion), header: AnyView(LibraryLinks())) {
            guard let c = model.client else { throw APIError.invalidServerURL }
            async let latest = c.videos(page: 1)
            async let entries = MyListEntry.load(mylist, client: c)
            let byID = Dictionary(((try? await c.videos(ids: history))?.recordedPrograms ?? []).map { ($0.id, $0) },
                                  uniquingKeysWith: { a, _ in a })
            return Home(latest: try await latest.recordedPrograms, resume: history.compactMap { byID[$0] }, mylist: await entries)
        } content: { home in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    // 見るものを先に出し、一覧への入り口はその後に置く
                    if !home.resume.isEmpty { shelf("続きから再生", .history) { ForEach(home.resume) { card($0) } } }
                    if !home.latest.isEmpty { shelf("新着の録画番組", .videos) { ForEach(home.latest) { card($0) } } }
                    if !home.mylist.isEmpty {
                        shelf("マイリスト", .mylist) {
                            ForEach(home.mylist) { e in
                                switch e {
                                case .video(let p, _): card(p)
                                case .series(let s, _): SeriesCard(series: s).modifier(ShelfItem())
                                }
                            }
                        }
                    }
                    if home.latest.isEmpty {
                        ContentUnavailableView("録画番組がありません", systemImage: "play.rectangle.on.rectangle")
                    }
                    LibraryLinks()
                }
                .padding(.vertical)
            }
        }
        .navigationTitle("ビデオ")
        .menuToolbar()
    }

    private func card(_ p: RecordedProgram) -> some View { VideoCardButton(program: p).modifier(ShelfItem()) }

    private func shelf<C: View>(_ title: String, _ route: Route, @ViewBuilder _ content: @escaping () -> C) -> some View {
        Shelf(title: title, destination: route, content: content)
    }
}

/// 横に並べるカードの幅。
struct ShelfItem: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        let large = typeSize.isAccessibilitySize
        content.containerRelativeFrame(.horizontal) { w, _ in w < 500 ? w * (large ? 0.85 : 0.56) : min(w * (large ? 0.45 : 0.3), large ? 420 : 300) }
    }
}

/// カードを押すと再生、長押しで操作。
struct VideoCardButton: View {
    let program: RecordedProgram
    var row = false
    @Environment(AppModel.self) private var model
    @State private var sheet: VideoSheet?

    var body: some View {
        Button {
            model.playing = .video(program)
        } label: {
            if row { VideoRow(program: program).padding(.trailing, 44).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) } else { VideoCard(program: program) }
        }
        .buttonStyle(.plain)
        .contextMenu { VideoMenuItems(program: program, sheet: $sheet) }
        // 長押しを知らなくても同じ操作にたどり着けるようにする
        .overlay(alignment: row ? .trailing : .bottomTrailing) {
            Menu { VideoMenuItems(program: program, sheet: $sheet) } label: {
                Image(systemName: "ellipsis").font(.body).foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(program.title.withoutProgramMarks)の操作")
        }
        .videoSheets(program, sheet: $sheet)
    }
}

// MARK: - 録画番組の一覧

struct VideoListScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 300 : 160, maximum: typeSize.isAccessibilitySize ? 500 : 320),
                                             spacing: 14, alignment: .top)],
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
                .tint(.primary)
                Button(grid ? "リスト表示" : "グリッド表示", systemImage: grid ? "list.bullet" : "square.grid.2x2") {
                    grid.toggle()
                }
                .tint(.primary)
            }
        }
        .refreshable { await reload() }
        .task(id: "\(order.rawValue)-\(model.libraryVersion)") { await reload() }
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
    @Environment(AppSettings.self) private var settings

    private var resume: Double? { settings.position(for: program.id).flatMap { $0 > 1 ? $0 : nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VideoThumbnail(program: program, showsDuration: false)
                Button { model.playing = .video(program) } label: {
                    Label(resume.map { "続きから再生 (\(Format.clock($0)))" } ?? "再生", systemImage: "play.fill")
                        .font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                VideoInfoView(program: program)
            }
            .padding()
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(program.title.withoutProgramMarks)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 録画番組の題名・操作・説明。詳細画面とプレーヤーの下で使う。
struct VideoInfoView: View {
    let program: RecordedProgram
    /// プレーヤーではシリーズを別のタブに出す。
    var inPlayer = false
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var sheet: VideoSheet?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(program.title.withoutProgramMarks).font(.title3.bold()).textSelection(.enabled)
                if inPlayer, let c = program.channel { ChannelLogo(channel: c, height: 24) }
                Text([program.channel?.name, "\(program.startTime.longDateTime) 〜 \(program.endTime.hourMinute) (\(Format.duration(program.duration)))"]
                    .compactMap { $0 }.joined(separator: "・"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            actions
            ProgramMarkLine(title: program.title)
            ProgramDescription(description: program.description, detail: program.detail, genres: program.genres)
            if !inPlayer, let s = program.seriesID {
                Text("シリーズ").font(.title3.bold()).padding(.top, 8)
                SeriesEpisodes(id: s, current: program.id)
            }
        }
        .videoSheets(program, sheet: $sheet) {
            if inPlayer { model.playing = nil } else { dismiss() }
        }
    }

    private var actions: some View {
        let inList = settings.isInMyList(.video, program.id)
        let saved = OfflineVideoStore.shared.items.first { $0.id == program.id }
        return HStack(spacing: 8) {
            ActionTile(title: "マイリスト", systemImage: inList ? "star.fill" : "star") { settings.toggleMyList(.video, program.id) }
            switch saved?.state {
            case .done: ActionTile(title: "保存済み", systemImage: "checkmark.circle.fill") { sheet = .deleteOffline }
            case .waiting: ActionTile(title: "待機中", systemImage: "stop.circle") { sheet = .cancelOffline }
            case .downloading: ActionTile(title: "保存中 \(Int((saved?.progress ?? 0) * 100))%", systemImage: "stop.circle") { sheet = .cancelOffline }
            case .failed, nil:
                ActionTile(title: "オフライン", systemImage: "arrow.down.circle") { sheet = .offline }.disabled(program.isRecording)
            }
            NavigationLink(value: Route.recordedCaptures(program.id, program.title)) {
                ActionTileLabel(title: "キャプチャ", systemImage: "photo.on.rectangle")
            }
            .buttonStyle(.plain)
            Menu { VideoMenuItems(program: program, sheet: $sheet, showsDetailLink: false) } label: {
                ActionTileLabel(title: "その他", systemImage: "ellipsis")
            }
            .buttonStyle(.plain)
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
                Text(description.linked).font(.callout).textSelection(.enabled)
            }
            ForEach(detail.keys.sorted(), id: \.self) { key in
                VStack(alignment: .leading, spacing: 4) {
                    Text(key).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Text((detail[key] ?? "").linked).font(.callout).textSelection(.enabled)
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
                ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
            }
        }
    }
}

// MARK: - シリーズ

struct SeriesListScreen: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var submitted = ""
    @State private var ascending = false
    @State private var items: [Series] = []
    @State private var total = 0
    @State private var page = 0
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 320), spacing: 14, alignment: .top)], spacing: 20) {
                ForEach(items) { s in
                    SeriesCard(series: s).onAppear {
                        if s.id == items.last?.id, items.count < total { Task { await load(page + 1) } }
                    }
                }
            }
            .padding()
        }
        .overlay {
            if items.isEmpty {
                if loading { ProgressView().controlSize(.large) }
                else if let error { ContentUnavailableView("読み込めませんでした", systemImage: "exclamationmark.triangle", description: Text(error)) }
                else if !submitted.isEmpty { ContentUnavailableView.search(text: submitted) }
                else { ContentUnavailableView("シリーズがありません", systemImage: "square.stack") }
            }
        }
        .navigationTitle("シリーズ")
        .navigationSubtitle(total > 0 ? "\(Format.count(total)) シリーズ" : "")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("並び順", selection: $ascending) {
                        Text("更新が新しい順").tag(false)
                        Text("更新が古い順").tag(true)
                    }
                } label: { Label("並び順", systemImage: "arrow.up.arrow.down") }
                .tint(.primary)
            }
        }
        .searchable(text: $query, prompt: "シリーズを検索")
        .onSubmit(of: .search) { submitted = query }
        .onChange(of: query) { _, q in if q.isEmpty { submitted = "" } }
        .refreshable { await load(1) }
        .task(id: "\(submitted)-\(ascending)") { items = []; await load(1) }
    }

    private func load(_ n: Int) async {
        guard let c = model.client, !loading || n == 1 else { return }
        loading = true
        defer { loading = false }
        do {
            let r = try await c.seriesList(query: submitted, ascending: ascending, page: n)
            items = n == 1 ? r.seriesList : items + r.seriesList.filter { s in !items.contains { $0.id == s.id } }
            total = r.total
            page = n
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct SeriesCard: View {
    let series: Series
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let inList = settings.isInMyList(.series, series.id)
        NavigationLink(value: Route.series(series.id)) {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if let first = series.allEpisodes.first { VideoThumbnail(program: first, showsDuration: false) }
                    else { Color(.tertiarySystemFill).aspectRatio(16 / 9, contentMode: .fit).clipShape(.rect(cornerRadius: 12)) }
                }
                Text(series.title).font(.subheadline.weight(.semibold)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                Label("\(series.allEpisodes.count) 話", systemImage: "square.stack").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(inList ? "マイリストから削除" : "マイリストに追加", systemImage: inList ? "star.slash" : "star") {
                settings.toggleMyList(.series, series.id)
            }
        }
    }
}

struct SeriesScreen: View {
    let id: Int
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let inList = settings.isInMyList(.series, id)
        Loader(id: "\(id)-\(model.libraryVersion)") {
            guard let c = model.client else { throw APIError.invalidServerURL }
            return try await c.series(id)
        } content: { s in
            List {
                if !s.description.isEmpty || !s.genres.isEmpty {
                    Section { ProgramDescription(description: s.description, detail: [:], genres: s.genres) }
                }
                ForEach(s.broadcastPeriods, id: \.self) { period in
                    Section("\(period.channel.name)・\(period.startDate) 〜 \(period.endDate)") {
                        ForEach(period.recordedPrograms) { p in VideoCardButton(program: p, row: true) }
                    }
                }
            }
            .navigationTitle(s.title)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(inList ? "マイリストから削除" : "マイリストに追加", systemImage: inList ? "star.fill" : "star") {
                    settings.toggleMyList(.series, id)
                }
            }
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

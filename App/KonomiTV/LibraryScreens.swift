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
                    LabeledContent { Text("\(settings.mylist.count)") } label: { Label("マイリスト", systemImage: "star") }
                }
                NavigationLink(value: Route.history) { Label("視聴履歴", systemImage: "clock.arrow.circlepath") }
            }
            if !settings.history.isEmpty {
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
                    .containerRelativeFrame(.horizontal) { w, _ in w < 500 ? w * 0.56 : min(w * 0.3, 300) }
            }
        }
        .padding(.vertical, 8)
        .task(id: settings.history.first?.videoID) {
            let ids = Array(settings.history.prefix(10).map(\.videoID))
            guard let r = try? await model.client?.videos(ids: ids) else { return }
            let byID = Dictionary(r.recordedPrograms.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            items = ids.compactMap { byID[$0] }
        }
    }
}

// MARK: - マイリスト・視聴履歴

struct MyListScreen: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        IDVideoList(ids: settings.mylist.map(\.id), empty: "マイリストは空です",
                    emptyDetail: "録画番組の「マイリスト」を押すと、ここに追加されます。", emptyImage: "star") { id in
            settings.toggleMyList(id)
        }
        .navigationTitle("マイリスト")
    }
}

struct HistoryScreen: View {
    @Environment(AppSettings.self) private var settings
    @State private var confirmsClear = false

    var body: some View {
        IDVideoList(ids: settings.history.map(\.videoID), empty: "視聴履歴はありません",
                    emptyDetail: "録画番組を再生すると、ここに表示されます。", emptyImage: "clock.arrow.circlepath") { id in
            settings.history.removeAll { $0.videoID == id }
        }
        .navigationTitle("視聴履歴")
        .toolbar {
            if !settings.history.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("消去", systemImage: "trash") { confirmsClear = true }
                }
            }
        }
        .confirmationDialog("視聴履歴をすべて消去しますか？", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("すべて消去", role: .destructive) { settings.history.removeAll() }
        }
    }
}

/// 番組 ID の並びを読み込んで表示する一覧 (マイリスト・視聴履歴)。
private struct IDVideoList: View {
    let ids: [Int]
    let empty: String
    let emptyDetail: String
    let emptyImage: String
    let remove: (Int) -> Void
    @Environment(AppModel.self) private var model
    @State private var programs: [Int: RecordedProgram] = [:]

    var body: some View {
        List {
            ForEach(ids.compactMap { programs[$0] }) { p in
                VideoCardButton(program: p, row: true)
                    .swipeActions { Button("削除", systemImage: "trash", role: .destructive) { remove(p.id) } }
            }
        }
        .listStyle(.plain)
        .overlay {
            if ids.isEmpty {
                ContentUnavailableView(empty, systemImage: emptyImage, description: Text(emptyDetail))
            }
        }
        .task(id: ids) {
            let missing = ids.filter { programs[$0] == nil }
            guard !missing.isEmpty, let c = model.client else { return }
            for chunk in stride(from: 0, to: missing.count, by: 50).map({ Array(missing[$0..<min($0 + 50, missing.count)]) }) {
                guard let r = try? await c.videos(ids: chunk) else { continue }
                for p in r.recordedPrograms { programs[p.id] = p }
            }
        }
    }
}

// MARK: - キャプチャ

struct CapturesScreen: View {
    var program: CaptureProgram?
    @Environment(AppModel.self) private var model
    @State private var captures: [Capture] = []
    @State private var cursor: String?
    @State private var done = false
    @State private var favoritesOnly = false
    @State private var tag: CaptureTag?
    @State private var tags: [CaptureTag] = []
    @State private var query = ""
    @State private var submitted = ""
    @State private var shown: Capture?
    @State private var error: String?

    private var key: String { "\(favoritesOnly)-\(tag?.id ?? 0)-\(submitted)-\(program?.id ?? 0)" }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 2)], spacing: 2) {
                ForEach(captures) { c in
                    Button { shown = c } label: {
                        RemoteImage(url: model.client?.captureImageURL(c))
                            .aspectRatio(16 / 9, contentMode: .fill)
                            .clipped()
                            .overlay(alignment: .topTrailing) {
                                if c.isFavorite == true {
                                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(.white).padding(4)
                                        .shadow(radius: 2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .onAppear { if c.id == captures.last?.id { Task { await load() } } }
                }
            }
        }
        .overlay {
            if captures.isEmpty && done {
                if let error { ContentUnavailableView("読み込めませんでした", systemImage: "exclamationmark.triangle", description: Text(error)) }
                else { ContentUnavailableView("キャプチャはありません", systemImage: "camera.viewfinder") }
            }
        }
        .navigationTitle(program?.title ?? "キャプチャ")
        .searchable(text: $query, prompt: "字幕のテキストで検索")
        .onSubmit(of: .search) { submitted = query }
        .onChange(of: query) { _, q in if q.isEmpty { submitted = "" } }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if program == nil {
                    NavigationLink(value: Route.capturePrograms) { Label("放送回", systemImage: "rectangle.stack") }
                }
                Menu {
                    Toggle("お気に入りのみ", systemImage: "heart", isOn: $favoritesOnly)
                    Picker("タグ", selection: $tag) {
                        Text("すべてのタグ").tag(CaptureTag?.none)
                        ForEach(tags) { Text("\($0.name) (\($0.captureCount))").tag(CaptureTag?.some($0)) }
                    }
                } label: { Label("絞り込み", systemImage: "line.3.horizontal.decrease") }
            }
        }
        .task(id: key) {
            captures = []
            cursor = nil
            done = false
            await load()
            tags = (try? await model.client?.captureTags()) ?? tags
        }
        .refreshable {
            captures = []; cursor = nil; done = false
            await load()
        }
        .sheet(item: $shown) { c in
            CaptureViewer(capture: c, tags: tags) { updated in
                if let i = captures.firstIndex(where: { $0.id == c.id }) {
                    if let updated { captures[i] = updated } else { captures.remove(at: i) }
                }
            }
        }
    }

    private func load() async {
        guard !done, let c = model.client else { return }
        do {
            let r = try await c.captures(favoritesOnly: favoritesOnly, cursor: cursor, tagID: tag?.id,
                                         programID: program?.id, query: submitted)
            captures += r.captures.filter { n in !captures.contains { $0.id == n.id } }
            cursor = r.nextCursor
            done = r.nextCursor == nil
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            done = true
        }
    }
}

struct CaptureProgramsScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Loader {
            guard let c = model.client else { throw APIError.invalidServerURL }
            return try await c.capturePrograms(limit: 100).programs
        } content: { programs in
            List(programs) { p in
                NavigationLink(value: Route.captureProgram(p)) {
                    HStack(spacing: 12) {
                        if let cover = p.coverCapture {
                            RemoteImage(url: model.client?.captureImageURL(cover))
                                .frame(width: 96, height: 54).clipShape(.rect(cornerRadius: 8))
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(p.title).font(.headline).lineLimit(2)
                            Text([p.channel?.name, p.startTime.shortDateTime, p.captureCount.map { "\($0) 枚" }]
                                .compactMap { $0 }.joined(separator: "・"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .overlay { if programs.isEmpty { ContentUnavailableView("放送回はありません", systemImage: "rectangle.stack") } }
        }
        .navigationTitle("放送回")
    }
}

/// キャプチャを大きく表示し、お気に入り・タグ・共有・削除を行う。
struct CaptureViewer: View {
    let capture: Capture
    let tags: [CaptureTag]
    let onChange: (Capture?) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var current: Capture
    @State private var image: UIImage?
    @State private var confirmsDelete = false
    @State private var newTag = ""
    @State private var addsTag = false

    init(capture: Capture, tags: [CaptureTag], onChange: @escaping (Capture?) -> Void) {
        self.capture = capture
        self.tags = tags
        self.onChange = onChange
        _current = State(initialValue: capture)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    RemoteImage(url: model.client?.captureImageURL(capture), contentMode: .fit)
                        .aspectRatio(CGFloat(capture.imageWidth) / CGFloat(max(capture.imageHeight, 1)), contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 12))
                    if let t = current.captionText, !t.isEmpty {
                        Text(t).font(.callout)
                    }
                    LabeledContent("撮影日時", value: current.capturedAt.longDateTime)
                    if let b = current.broadcastAt { LabeledContent("放送日時", value: b.longDateTime) }
                    if !tags.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("タグ").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            FlowTags(tags: tags, selected: Set(current.tagIDs ?? [])) { tag, on in
                                Task {
                                    try? await model.client?.setTag(tag.id, on: [capture.id], on)
                                    var ids = Set(current.tagIDs ?? [])
                                    if on { ids.insert(tag.id) } else { ids.remove(tag.id) }
                                    current.tagIDs = Array(ids)
                                    onChange(current)
                                }
                            }
                        }
                    }
                    Button("タグを作成…", systemImage: "tag") { addsTag = true }
                }
                .padding()
            }
            .navigationTitle("キャプチャ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button(current.isFavorite == true ? "お気に入りを外す" : "お気に入り",
                           systemImage: current.isFavorite == true ? "heart.fill" : "heart") {
                        let on = current.isFavorite != true
                        Task {
                            try? await model.client?.setFavorite([capture.id], on)
                            current.isFavorite = on
                            onChange(current)
                        }
                    }
                    Spacer()
                    if let image {
                        ShareLink(item: Image(uiImage: image), preview: SharePreview("キャプチャ", image: Image(uiImage: image)))
                    }
                    Spacer()
                    Button("削除", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                }
            }
            .confirmationDialog("このキャプチャを削除しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("削除", role: .destructive) {
                    Task {
                        try? await model.client?.deleteCaptures([capture.id])
                        onChange(nil)
                        dismiss()
                    }
                }
            }
            .alert("タグを作成", isPresented: $addsTag) {
                TextField("タグの名前", text: $newTag)
                Button("作成") {
                    let name = newTag
                    newTag = ""
                    Task {
                        if let t = try? await model.client?.createCaptureTag(name) {
                            try? await model.client?.setTag(t.id, on: [capture.id], true)
                            current.tagIDs = (current.tagIDs ?? []) + [t.id]
                            onChange(current)
                        }
                    }
                }
                Button("キャンセル", role: .cancel) {}
            }
            .task {
                if let url = model.client?.captureImageURL(capture) {
                    image = await ImageLoader.shared.image(url, token: nil)
                }
            }
        }
    }
}

private struct FlowTags: View {
    let tags: [CaptureTag]
    let selected: Set<Int>
    let toggle: (CaptureTag, Bool) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(tags) { t in
                    let on = selected.contains(t.id)
                    Button { toggle(t, !on) } label: {
                        Label(t.name, systemImage: on ? "checkmark" : "tag")
                            .font(.subheadline)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(on ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.fill.tertiary), in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - 検索

struct SearchScreen: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var scope = 0
    @State private var videos: [RecordedProgram]?
    @State private var programs: [Program]?
    @State private var shown: Program?
    @State private var searching = false
    @State private var condition = ProgramSearchCondition()
    @State private var editsCondition = false
    @State private var channels: [Channel] = []
    @State private var savesCondition = false

    var body: some View {
        List {
            if scope == 0, let videos {
                ForEach(videos) { VideoCardButton(program: $0, row: true) }
            } else if scope == 1, let programs {
                ForEach(programs) { p in
                    Button { shown = p } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(p.startTime.monthDayWeekday) \(p.timeRange)").font(.caption).foregroundStyle(.secondary)
                            Text(p.title).font(.headline)
                            if !p.description.isEmpty {
                                Text(p.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if searching { ProgressView().controlSize(.large) }
            else if query.isEmpty {
                ContentUnavailableView("録画番組と番組表を検索", systemImage: "magnifyingglass")
            } else if (scope == 0 ? videos?.isEmpty : programs?.isEmpty) == true {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle("検索")
        .searchable(text: $query, prompt: scope == 0 ? "録画番組" : "これから放送する番組")
        .searchScopes($scope, activation: .onSearchPresentation) {
            Text("録画番組").tag(0)
            Text("番組表").tag(1)
        }
        .onSubmit(of: .search) { Task { await search() } }
        .onChange(of: scope) { Task { await search() } }
        .toolbar {
            if scope == 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("検索の条件", systemImage: "line.3.horizontal.decrease") { editsCondition = true }
                }
            }
        }
        .sheet(item: $shown) { p in
            NavigationStack { ProgramDetailScreen(program: p) }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $editsCondition) {
            NavigationStack {
                Form {
                    SearchConditionSections(condition: $condition, channels: channels)
                    if model.isEDCB {
                        Section {
                            Button("この条件で自動予約を作成") { editsCondition = false; savesCondition = true }
                        }
                    }
                }
                .navigationTitle("番組検索の条件")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("検索") {
                            query = condition.keyword
                            editsCondition = false
                            Task { await search() }
                        }
                        .buttonStyle(.glassProminent)
                    }
                }
            }
            .task { channels = (try? await model.client?.channels().all.map(\.channel)) ?? [] }
        }
        .sheet(isPresented: $savesCondition) {
            NavigationStack { ConditionEditor(condition: nil, initial: condition) }
        }
    }

    private func search() async {
        guard let c = model.client, !query.isEmpty else { return }
        searching = true
        defer { searching = false }
        if scope == 0 {
            videos = (try? await c.searchVideos(query))?.recordedPrograms ?? []
        } else {
            var cond = condition
            cond.keyword = query
            condition.keyword = query
            programs = (try? await c.searchPrograms(cond))?.programs ?? []
        }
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
                        .swipeActions {
                            Button("削除", systemImage: "trash", role: .destructive) { store.delete(item.id) }
                            if item.state == .failed {
                                Button("再試行", systemImage: "arrow.clockwise") { store.retry(item.id, client: model.client) }
                            }
                        }
                    }
                } footer: {
                    Text("使用中 \(Format.bytes(store.totalBytes))")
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
            Text("\(item.quality)・\(Format.bytes(item.bytes))").font(.caption).foregroundStyle(.secondary)
        case .failed:
            Label(item.error ?? "失敗しました", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
        }
    }
}

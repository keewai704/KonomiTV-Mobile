import KonomiCore
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// どのキャプチャを並べるか。
enum CaptureScope: Hashable {
    case all
    case program(CaptureProgram)
    case event(CaptureQuery.Event, String)
    case recorded(Int, String)
    case tag(CaptureTag)

    var title: String {
        switch self {
        case .all: "キャプチャ"
        case .program(let p): p.title
        case .event(_, let t), .recorded(_, let t): t
        case .tag(let t): "#\(t.name)"
        }
    }

    /// 1 つの番組に絞った画面では、日付で分けずに番組の流れに沿って並べる。
    var isProgram: Bool {
        switch self {
        case .program, .event, .recorded: true
        case .all, .tag: false
        }
    }

    var query: CaptureQuery {
        var q = CaptureQuery()
        switch self {
        case .all: break
        case .program(let p): q.programID = p.id
        case .event(let e, _): q.event = e
        case .recorded(let id, _): q.recordedProgramID = id
        case .tag(let t): q.tagIDs = [t.id]
        }
        if isProgram { q.order = .position }
        return q
    }
}

// MARK: - 一覧の中身

/// 日付ごとの枚数を先に読み、見えた日の中身だけを読み込む。
@Observable
final class CaptureLibrary {
    private(set) var sections: [CaptureSections.Section] = []
    private(set) var loaded: [String: [Capture]] = [:]
    private(set) var failed: Set<String> = []
    private(set) var programs: [Int: CaptureProgram] = [:]
    private(set) var total = 0
    private(set) var isLoading = true
    private(set) var error: String?
    @ObservationIgnored private var query = CaptureQuery()
    @ObservationIgnored private var client: APIClient?
    @ObservationIgnored private var running: Set<String> = []
    @ObservationIgnored private var generation = 0

    /// 読み込んだものを上から順に並べたもの。
    var flat: [Capture] { sections.flatMap { loaded[$0.date] ?? [] } }

    func reset(_ q: CaptureQuery, client: APIClient?) async {
        guard let client else { return }
        generation += 1
        let g = generation
        query = q
        self.client = client
        running = []
        isLoading = true
        defer { if g == generation { isLoading = false } }
        do {
            let r = try await client.captureSections(q)
            guard g == generation else { return }
            loaded = [:]
            failed = []
            total = r.total
            if r.total == 0 { sections = [] }
            else if q.order == .position { sections = [.init(date: "", count: r.total)] }
            else { sections = q.order == .capturedAsc || q.order == .broadcastAsc ? r.sections.reversed() : r.sections }
            error = nil
            // 開いてすぐ見える分は、灰色の枠を出さずに済むよう続けて読む
            if let first = sections.first { await load(first.date) }
        } catch {
            if g == generation, !Task.isCancelled { self.error = error.localizedDescription; sections = []; loaded = [:] }
        }
    }

    func load(_ day: String) async {
        guard let client, loaded[day] == nil, running.insert(day).inserted else { return }
        let g = generation, q = query
        failed.remove(day)
        do {
            var all: [Capture] = [], cursor: String?
            repeat {
                let r = try await client.captures(q, cursor: cursor, date: day.isEmpty ? nil : day, limit: 200)
                guard g == generation else { return }
                all += r.captures
                for p in r.programs { programs[p.id] = p }
                cursor = r.nextCursor
            } while cursor != nil
            loaded[day] = all
        } catch {
            if g == generation { failed.insert(day) }
        }
        if g == generation { running.remove(day) }
    }

    /// `id` の前後の日も読んでおく (1 枚表示で続けてめくれるように)。
    func loadNeighbors(of id: Int) async {
        guard let i = sections.firstIndex(where: { loaded[$0.date]?.contains { $0.id == id } == true }),
              let day = loaded[sections[i].date], let j = day.firstIndex(where: { $0.id == id }) else { return }
        if j + 3 >= day.count, i + 1 < sections.count { await load(sections[i + 1].date) }
        if j < 3, i > 0 { await load(sections[i - 1].date) }
    }

    func update(_ ids: Set<Int>, _ f: (inout Capture) -> Void) {
        for (day, list) in loaded where list.contains(where: { ids.contains($0.id) }) {
            loaded[day] = list.map { c in
                guard ids.contains(c.id) else { return c }
                var c = c
                f(&c)
                return c
            }
        }
    }

    func remove(_ ids: Set<Int>) {
        for i in sections.indices {
            guard let list = loaded[sections[i].date] else { continue }
            let rest = list.filter { !ids.contains($0.id) }
            total -= list.count - rest.count
            sections[i].count = rest.count
            loaded[sections[i].date] = rest
        }
        sections.removeAll { $0.count == 0 }
    }
}

/// キャプチャへの操作。一覧の複数選択と 1 枚表示で共用する。
struct CaptureActions {
    let model: AppModel
    let library: CaptureLibrary

    static let needsLogin = "お気に入りとタグを使うには、ログインが必要です。"

    func setFavorite(_ ids: Set<Int>, _ on: Bool) async {
        guard model.isLoggedIn, let c = model.client else { return model.show(Self.needsLogin) }
        library.update(ids) { $0.isFavorite = on }
        do { try await c.setFavorite(Array(ids), on) } catch {
            library.update(ids) { $0.isFavorite = !on }
            model.show(error.localizedDescription)
        }
    }

    func setTag(_ tag: CaptureTag, _ ids: Set<Int>, _ on: Bool) async -> Bool {
        guard let c = model.client else { return false }
        do {
            try await c.setTag(tag.id, on: Array(ids), on)
            library.update(ids) { cap in
                var t = (cap.tagIDs ?? []).filter { $0 != tag.id }
                if on { t.append(tag.id) }
                cap.tagIDs = t
            }
            return true
        } catch {
            model.show(error.localizedDescription)
            return false
        }
    }

    func delete(_ ids: Set<Int>) async {
        guard let c = model.client else { return }
        do {
            let r = try await c.deleteCaptures(Array(ids))
            library.remove(Set(r.deletedCaptureIDs))
            model.show(r.failedCaptureIDs.isEmpty ? "\(r.deletedCaptureIDs.count) 枚のキャプチャを削除しました。"
                                                 : "\(r.failedCaptureIDs.count) 枚のキャプチャを削除できませんでした。")
        } catch { model.show(error.localizedDescription) }
    }

    /// 元の画像のまま写真ライブラリに保存する。
    func save(_ captures: [Capture]) async {
        guard let client = model.client else { return }
        if captures.count > 1 { model.show("\(captures.count) 枚を保存しています…") }
        var problem: String?, saved = 0
        for c in captures {
            do {
                let data = try await SharedCapture.data(client.captureImageURL(c))
                if let e = await CaptureService.saveToPhotos(data, name: c.fileName(data)) { problem = e } else { saved += 1 }
            } catch { problem = error.localizedDescription }
        }
        model.show(problem ?? "\(saved) 枚を写真に保存しました。")
    }

    /// 写真やファイルから選んだ画像をサーバーに送る。
    func upload(_ images: [(data: Data, name: String?, modified: Date?)]) async {
        guard let client = model.client, !images.isEmpty else { return }
        model.show("\(images.count) 枚をアップロードしています…")
        var problem: String?, sent = 0
        for (i, image) in images.enumerated() {
            guard let (data, type) = Self.supported(image.data) else { problem = "読み込めない画像がありました。"; continue }
            let stem = image.name.map { ($0 as NSString).deletingPathExtension }
                ?? CaptureFilename.sample.string(pattern: "Upload_%date%-%time%") + (images.count > 1 ? "-\(i + 1)" : "")
            do {
                try await client.uploadCapture(data, filename: stem + (type == .png ? ".png" : ".jpg"),
                                               mime: type == .png ? "image/png" : "image/jpeg", modifiedAt: image.modified)
                sent += 1
            } catch { problem = error.localizedDescription }
        }
        model.show(problem ?? "\(sent) 枚をアップロードしました。")
    }

    /// サーバーが受け付けるのは JPEG と PNG だけなので、ほかの形式 (HEIC など) は JPEG に直す。
    private static func supported(_ data: Data) -> (Data, UTType)? {
        if data.starts(with: [0xFF, 0xD8]) { return (data, .jpeg) }
        if data.starts(with: [0x89, 0x50]) { return (data, .png) }
        return UIImage(data: data)?.jpegData(compressionQuality: 0.95).map { ($0, .jpeg) }
    }
}

extension Capture {
    func fileName(_ data: Data? = nil) -> String {
        let c = Calendar.tokyo.dateComponents([.year, .month, .day, .hour, .minute, .second], from: capturedAt)
        return String(format: "Capture_%04d%02d%02d-%02d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
            + (data?.starts(with: [0x89, 0x50]) == true ? ".png" : ".jpg")
    }
}

/// 共有するキャプチャ。共有先が決まってから画像を取りに行く。
nonisolated struct SharedCapture: Transferable, Identifiable, Sendable {
    let id: Int
    let url: URL
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .jpeg) { c in
            var data = try await Self.data(c.url)
            if !data.starts(with: [0xFF, 0xD8]), let j = UIImage(data: data)?.jpegData(compressionQuality: 0.95) { data = j }
            let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: c.name)
            try data.write(to: file)
            return SentTransferredFile(file)
        }
    }

    static func data(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

nonisolated struct DroppedImage: Transferable, Sendable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { DroppedImage(data: $0) }
    }
}

// MARK: - 一覧の画面

struct CapturesScreen: View {
    let scope: CaptureScope
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var library = CaptureLibrary()
    @State private var query: CaptureQuery
    @State private var text = ""
    @State private var version = 0
    @State private var selecting = false
    @State private var selected: Set<Int> = []
    @State private var shown: ShownCapture?
    @State private var showsFilters = false
    @State private var tagging: TagTarget?
    @State private var confirmsDelete = false
    @State private var picksPhotos = false
    @State private var picksFiles = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var pushed: CaptureProgram?

    init(scope: CaptureScope = .all) {
        self.scope = scope
        _query = State(initialValue: scope.query)
    }

    private struct Key: Hashable { var query: CaptureQuery; var version: Int; var user: Int? }
    private var actions: CaptureActions { CaptureActions(model: model, library: library) }
    private var effectiveQuery: CaptureQuery {
        var q = query
        q.dayStartHour = settings.synced.uses28HourClock ? 4 : 0
        return q
    }
    private var filterCount: Int { query.filterCount - (scope.query.tagIDs.isEmpty ? 0 : 1) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if scope.isProgram, let p = program { CaptureProgramHeader(program: p, count: library.total).padding() }
                grid
            }
            .toolbar { toolbar(proxy) }
        }
        .overlay { emptyState }
        .navigationTitle(selecting ? "\(selected.count) 枚を選択中" : scope.title)
        .navigationBarTitleDisplayMode(scope == .all && !selecting ? .automatic : .inline)
        .searchable(text: $text, prompt: "字幕・番組名で検索")
        .onSubmit(of: .search) { query.text = text }
        .onChange(of: text) { _, t in if t.isEmpty { query.text = "" } }
        .toolbarVisibility(selecting ? .hidden : .automatic, for: .tabBar)
        .task(id: Key(query: effectiveQuery, version: version, user: model.user?.id)) {
            await library.reset(effectiveQuery, client: model.client)
        }
        .refreshable { await library.reset(effectiveQuery, client: model.client) }
        .fullScreenCover(item: $shown) { s in
            CaptureViewer(library: library, start: s.id) { pushed = $0 }
        }
        .navigationDestination(item: $pushed) { CapturesScreen(scope: .program($0)) }
        .sheet(isPresented: $showsFilters) { CaptureFilterSheet(query: $query, scope: scope) }
        .sheet(item: $tagging) { CaptureTagSheet(library: library, ids: $0.ids) }
        .photosPicker(isPresented: $picksPhotos, selection: $photos, maxSelectionCount: 50, matching: .images)
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            Task {
                var images: [(data: Data, name: String?, modified: Date?)] = []
                for i in items { if let d = try? await i.loadTransferable(type: Data.self) { images.append((d, nil, nil)) } }
                await upload(images)
            }
        }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            guard let urls = try? result.get() else { return }
            let images = urls.compactMap { u -> (data: Data, name: String?, modified: Date?)? in
                let scoped = u.startAccessingSecurityScopedResource()
                defer { if scoped { u.stopAccessingSecurityScopedResource() } }
                guard let d = try? Data(contentsOf: u) else { return nil }
                return (d, u.lastPathComponent, (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)
            }
            Task { await upload(images) }
        }
        .dropDestination(for: DroppedImage.self) { images, _ in
            guard !images.isEmpty else { return false }
            Task { await upload(images.map { ($0.data, nil, nil) }) }
            return true
        }
    }

    private var program: CaptureProgram? {
        if case .program(let p) = scope { p } else { library.programs.values.first }
    }

    // MARK: 並べた画像

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .regular ? 190 : 112), spacing: 2)], spacing: 2, pinnedViews: .sectionHeaders) {
            ForEach(library.sections) { s in
                Section {
                    if let items = library.loaded[s.date] {
                        ForEach(items) { cell($0) }
                    } else {
                        ForEach(0..<s.count, id: \.self) { _ in
                            Color(.tertiarySystemFill)
                                .aspectRatio(16 / 9, contentMode: .fit)
                                .onAppear { Task { await library.load(s.date) } }
                        }
                    }
                } header: {
                    if !s.date.isEmpty { header(s).id(s.date) }
                }
            }
        }
    }

    private func header(_ s: CaptureSections.Section) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(CaptureDay.label(s.date)).font(.headline)
            Text("\(s.count) 枚").font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            if library.failed.contains(s.date) {
                Button("再読み込み") { Task { await library.load(s.date) } }.font(.subheadline)
            } else if selecting, let items = library.loaded[s.date] {
                let ids = Set(items.map(\.id)), all = ids.isSubset(of: selected)
                Button(all ? "選択を解除" : "すべて選択") { if all { selected.subtract(ids) } else { selected.formUnion(ids) } }.font(.subheadline)
            }
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
    }

    private func cell(_ c: Capture) -> some View {
        let on = selected.contains(c.id)
        return Button {
            if !selecting { shown = ShownCapture(id: c.id) } else if on { selected.remove(c.id) } else { selected.insert(c.id) }
        } label: {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { RemoteImage(url: model.client?.captureImageURL(c), maxPixel: 480) }
                .clipped()
                .overlay(alignment: .topTrailing) {
                    if selecting {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .font(.title3).symbolRenderingMode(.palette)
                            .foregroundStyle(.white, on ? AnyShapeStyle(.tint) : AnyShapeStyle(.black.opacity(0.3)))
                            .padding(6)
                    } else if c.isFavorite == true {
                        Image(systemName: "heart.fill").font(.caption).foregroundStyle(.white).shadow(radius: 2).padding(6)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 4) {
                        if c.isCaptionComposited == true { Image(systemName: "captions.bubble.fill") }
                        if c.isCommentComposited == true { Image(systemName: "text.bubble.fill") }
                    }
                    .font(.caption2).foregroundStyle(.white).shadow(radius: 2).padding(6)
                }
                .overlay { if on { Rectangle().strokeBorder(.tint, lineWidth: 3) } }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !selecting {
                Button(c.isFavorite == true ? "お気に入りを外す" : "お気に入り", systemImage: c.isFavorite == true ? "heart.slash" : "heart") {
                    Task { await actions.setFavorite([c.id], c.isFavorite != true) }
                }
                Button("タグ…", systemImage: "tag") { tag([c.id]) }
                Button("写真に保存", systemImage: "square.and.arrow.down") { Task { await actions.save([c]) } }
                Button("選択", systemImage: "checkmark.circle") { selecting = true; selected = [c.id] }
            }
        }
        .accessibilityLabel([c.capturedAt.longDateTime, c.captionText, c.isFavorite == true ? "お気に入り" : nil].compactMap { $0 }.joined(separator: "、"))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var emptyState: some View {
        if library.sections.isEmpty {
            if library.isLoading { ProgressView().controlSize(.large) }
            else if let e = library.error {
                ContentUnavailableView {
                    Label("読み込めませんでした", systemImage: "exclamationmark.triangle")
                } description: { Text(e) } actions: { Button("再読み込み") { version += 1 }.buttonStyle(.bordered) }
            } else if filterCount > 0 || !query.text.isEmpty {
                ContentUnavailableView {
                    Label("条件に合うキャプチャはありません", systemImage: "line.3.horizontal.decrease")
                } actions: {
                    Button("絞り込みをすべて解除") { clearFilters() }.buttonStyle(.bordered)
                }
            } else {
                ContentUnavailableView("キャプチャはありません", systemImage: "camera.viewfinder",
                                       description: Text("視聴中にカメラのボタンを押すと、ここに並びます。"))
            }
        }
    }

    // MARK: ツールバー

    @ToolbarContentBuilder private func toolbar(_ proxy: ScrollViewProxy) -> some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完了") { selecting = false; selected = [] }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                let items = library.flat.filter { selected.contains($0.id) }
                let allFavorite = !items.isEmpty && items.allSatisfy { $0.isFavorite == true }
                Group {
                    Button(allFavorite ? "お気に入りを外す" : "お気に入り", systemImage: allFavorite ? "heart.fill" : "heart") {
                        Task { await actions.setFavorite(selected, !allFavorite) }
                    }
                    Button("タグ", systemImage: "tag") { tag(selected) }
                    ShareLink(items: items.compactMap(shared)) { SharePreview($0.name) }
                    Button("写真に保存", systemImage: "square.and.arrow.down") { Task { await actions.save(items) } }
                    if model.isAdmin {
                        Button("削除", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                            .confirmationDialog("\(selected.count) 枚のキャプチャを削除しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
                                Button("\(selected.count) 枚を削除", role: .destructive) {
                                    let ids = selected
                                    selected = []
                                    Task { await actions.delete(ids) }
                                }
                            } message: { Text("サーバーに保存した画像ファイルも削除されます。元に戻せません。") }
                    }
                }
                .disabled(selected.isEmpty)
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("並べ替えと絞り込み", systemImage: filterCount > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
                    showsFilters = true
                }
                .tint(filterCount > 0 ? Color.accentColor : .primary)
                Menu {
                    Button("選択", systemImage: "checkmark.circle") { selecting = true }.disabled(library.total == 0)
                    if library.sections.count > 1 { jumpMenu(proxy) }
                    if scope == .all {
                        Section {
                            NavigationLink(value: Route.capturePrograms) { Label("番組別", systemImage: "rectangle.stack") }
                            NavigationLink(value: Route.captureTags) { Label("タグ別", systemImage: "tag") }
                        }
                        Section {
                            Button("写真からアップロード", systemImage: "photo.badge.plus") { picksPhotos = true }
                            Button("ファイルからアップロード", systemImage: "folder.badge.plus") { picksFiles = true }
                        }
                    }
                } label: { Label("その他", systemImage: "ellipsis") }
                .tint(.primary)
            }
        }
    }

    private func jumpMenu(_ proxy: ScrollViewProxy) -> some View {
        Menu("日付へ移動", systemImage: "calendar") {
            let months = Dictionary(grouping: library.sections, by: { String($0.date.prefix(7)) })
            ForEach(months.keys.sorted(by: >), id: \.self) { m in
                Menu(CaptureDay.month(m)) {
                    ForEach(months[m] ?? []) { s in
                        Button("\(CaptureDay.label(s.date)) (\(s.count) 枚)") { withAnimation { proxy.scrollTo(s.date, anchor: .top) } }
                    }
                }
            }
        }
    }

    private func shared(_ c: Capture) -> SharedCapture? {
        model.client.map { SharedCapture(id: c.id, url: $0.captureImageURL(c), name: c.fileName()) }
    }

    private func tag(_ ids: Set<Int>) {
        if model.isLoggedIn { tagging = TagTarget(ids: ids) } else { model.show(CaptureActions.needsLogin) }
    }

    private func clearFilters() {
        let order = query.order
        text = ""
        query = scope.query
        query.order = order
    }

    private func upload(_ images: [(data: Data, name: String?, modified: Date?)]) async {
        await actions.upload(images)
        version += 1
    }
}

struct ShownCapture: Identifiable { let id: Int }
struct TagTarget: Identifiable { let ids: Set<Int>; var id: Set<Int> { ids } }

/// サーバーの日付 (yyyy-MM-dd) の見せ方。
enum CaptureDay {
    static func date(_ s: String) -> Date? {
        let n = s.split(separator: "-").compactMap { Int($0) }
        guard n.count == 3 else { return nil }
        // 28 時間表記で前の日にずれないよう、正午にする
        return Calendar.tokyo.date(from: DateComponents(year: n[0], month: n[1], day: n[2], hour: 12))
    }

    static func label(_ s: String) -> String {
        guard let d = date(s) else { return s }
        let year = Calendar.tokyo.component(.year, from: d)
        return year == Calendar.tokyo.component(.year, from: .now) ? d.monthDayWeekday : "\(year)/\(d.monthDayWeekday)"
    }

    static func month(_ s: String) -> String {
        let n = s.split(separator: "-").compactMap { Int($0) }
        return n.count == 2 ? "\(n[0])年\(n[1])月" : s
    }
}

private struct CaptureProgramHeader: View {
    let program: CaptureProgram
    let count: Int
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text([program.channel?.name, program.startTime.longDateTime + (program.endTime.map { " 〜 \($0.hourMinute)" } ?? ""), "\(count) 枚"]
                .compactMap { $0 }.joined(separator: "・"))
                .font(.subheadline).foregroundStyle(.secondary)
            if !program.description.isEmpty { Text(program.description).font(.subheadline).lineLimit(4) }
            if let id = program.recordedProgramIDs.first {
                Button("録画を再生", systemImage: "play.fill") {
                    Task {
                        do { if let v = try await model.client?.video(id) { model.playing = .video(v) } }
                        catch { model.show(error.localizedDescription) }
                    }
                }
                .buttonStyle(.glassProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 並べ替えと絞り込み

private struct CaptureFilterSheet: View {
    @Binding var query: CaptureQuery
    let scope: CaptureScope
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var tags: [CaptureTag] = []
    @State private var channels: [CaptureChannel] = []

    var body: some View {
        NavigationStack {
            Form {
                Picker("並び順", selection: $query.order) {
                    ForEach(CaptureQuery.Order.allCases.filter { $0 != .position || scope.isProgram }) { Text($0.label).tag($0) }
                }
                if model.isLoggedIn {
                    Section {
                        Toggle("お気に入りのみ", isOn: $query.favoritesOnly)
                        if !tags.isEmpty {
                            NavigationLink {
                                MultiPicker(title: "タグ", footer: "選んだタグがすべて付いているキャプチャを表示します。",
                                            items: tags.map { ($0.id, "\($0.name) (\($0.captureCount))") }, selection: $query.tagIDs)
                            } label: {
                                LabeledContent("タグ", value: query.tagIDs.isEmpty ? "すべて"
                                    : tags.filter { query.tagIDs.contains($0.id) }.map(\.name).joined(separator: "、"))
                            }
                        }
                    }
                }
                if !scope.isProgram {
                    Section {
                        if !channels.isEmpty {
                            NavigationLink {
                                MultiPicker(title: "チャンネル", items: channels.map { ($0.id, $0.name) }, selection: $query.channelIDs)
                            } label: {
                                LabeledContent("チャンネル", value: query.channelIDs.isEmpty ? "すべて" : "\(query.channelIDs.count) 局")
                            }
                        }
                        optionalDate("開始日", $query.startDate)
                        optionalDate("終了日", $query.endDate)
                    }
                }
                Section {
                    choice("字幕の合成", $query.captionComposited)
                    choice("コメントの合成", $query.commentComposited)
                    choice("字幕のテキスト", $query.hasCaptionText)
                }
                Section {
                    ForEach(CaptureQuery.Target.allCases) { t in
                        Toggle(t.label, isOn: Binding(get: { query.targets.contains(t) },
                                                      set: { if $0 { query.targets.insert(t) } else { query.targets.remove(t) } }))
                    }
                } header: { Text("検索する範囲") } footer: {
                    Text("何も選ばないと、チャンネル名とファイル名も含めたすべての項目から探します。")
                }
                Section {
                    Button("絞り込みをすべて解除", role: .destructive) {
                        let (order, text) = (query.order, query.text)
                        query = scope.query
                        query.order = order
                        query.text = text
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("並べ替えと絞り込み")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            .task {
                guard let c = model.client else { return }
                if model.isLoggedIn { tags = (try? await c.captureTags()) ?? [] }
                channels = (try? await c.captureChannels()) ?? []
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func choice(_ title: String, _ value: Binding<Bool?>) -> some View {
        Picker(title, selection: value) {
            Text("すべて").tag(Bool?.none)
            Text("あり").tag(Bool?.some(true))
            Text("なし").tag(Bool?.some(false))
        }
    }

    @ViewBuilder private func optionalDate(_ title: String, _ value: Binding<Date?>) -> some View {
        Toggle(title, isOn: Binding(get: { value.wrappedValue != nil }, set: { value.wrappedValue = $0 ? .now : nil }))
        if value.wrappedValue != nil {
            DatePicker(title, selection: Binding(get: { value.wrappedValue ?? .now }, set: { value.wrappedValue = $0 }),
                       in: ...Date.now, displayedComponents: .date)
                .labelsHidden()
                .environment(\.timeZone, Calendar.tokyo.timeZone)
        }
    }
}

/// 複数選べる一覧。
struct MultiPicker<ID: Hashable>: View {
    let title: String
    var footer = ""
    let items: [(id: ID, name: String)]
    @Binding var selection: Set<ID>

    init(title: String, footer: String = "", items: [(ID, String)], selection: Binding<Set<ID>>) {
        self.title = title
        self.footer = footer
        self.items = items.map { (id: $0.0, name: $0.1) }
        _selection = selection
    }

    var body: some View {
        List {
            Section {
                ForEach(items, id: \.id) { i in
                    let on = selection.contains(i.id)
                    Button { if on { selection.remove(i.id) } else { selection.insert(i.id) } } label: {
                        HStack {
                            Text(i.name).foregroundStyle(Color.primary)
                            Spacer()
                            if on { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            } footer: { if !footer.isEmpty { Text(footer) } }
        }
        .navigationTitle(title)
    }
}

// MARK: - タグ付け

struct CaptureTagSheet: View {
    let library: CaptureLibrary
    let ids: Set<Int>
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var tags: [CaptureTag]?
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        let captures = library.flat.filter { ids.contains($0.id) }
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("新しいタグの名前", text: $name).onSubmit(create)
                        Button("追加", action: create).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } footer: { if let error { Text(error).foregroundStyle(.red) } }
                Section {
                    ForEach(tags ?? []) { t in
                        let count = captures.filter { $0.tagIDs?.contains(t.id) == true }.count, all = count == captures.count && count > 0
                        Button { Task { _ = await actions.setTag(t, ids, !all); await reload() } } label: {
                            HStack {
                                Label(t.name, systemImage: "tag").foregroundStyle(Color.primary)
                                Spacer()
                                Text("\(t.captureCount) 枚").font(.caption).foregroundStyle(.secondary)
                                Image(systemName: all ? "checkmark.circle.fill" : count > 0 ? "minus.circle.fill" : "circle")
                                    .foregroundStyle(count > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                            }
                        }
                        .accessibilityAddTraits(all ? .isSelected : [])
                    }
                }
            }
            .overlay {
                if tags == nil { ProgressView() }
                else if tags?.isEmpty == true {
                    ContentUnavailableView("タグはまだありません", systemImage: "tag", description: Text("作品名やキャラクター名などのタグを追加できます。"))
                }
            }
            .navigationTitle("タグを付ける")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
            .task { await reload() }
        }
        .presentationDetents([.medium, .large])
    }

    private var actions: CaptureActions { CaptureActions(model: model, library: library) }

    private func reload() async { tags = (try? await model.client?.captureTags()) ?? tags ?? [] }

    private func create() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let c = model.client else { return }
        Task {
            do {
                let t = try await c.createCaptureTag(n)
                name = ""
                error = nil
                _ = await actions.setTag(t, ids, true)
                await reload()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct CaptureTagsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var version = 0
    @State private var query = ""
    @State private var edited: CaptureTag?
    @State private var creates = false
    @State private var deleted: CaptureTag?
    @State private var name = ""

    var body: some View {
        Group {
            if model.isLoggedIn { list } else {
                ContentUnavailableView("ログインが必要です", systemImage: "tag",
                                       description: Text("タグはアカウントごとに保存されます。右上のアカウントのボタンからログインしてください。"))
            }
        }
        .navigationTitle("タグ別")
        .toolbar {
            if model.isLoggedIn {
                ToolbarItem(placement: .topBarTrailing) { Button("タグを作成", systemImage: "plus") { name = ""; creates = true } }
            }
        }
        .alert("タグを作成", isPresented: $creates) {
            TextField("タグの名前", text: $name)
            Button("作成") { let n = name; act { _ = try await $0.createCaptureTag(n) } }
            Button("キャンセル", role: .cancel) {}
        }
        .alert("名前を変更", isPresented: Binding(get: { edited != nil }, set: { if !$0 { edited = nil } }), presenting: edited) { t in
            TextField("タグの名前", text: $name)
            Button("変更") { let n = name; act { try await $0.renameCaptureTag(t.id, n) } }
            Button("キャンセル", role: .cancel) {}
        }
        .confirmationDialog("タグ「\(deleted?.name ?? "")」を削除しますか？", isPresented: Binding(get: { deleted != nil }, set: { if !$0 { deleted = nil } }),
                            titleVisibility: .visible, presenting: deleted) { t in
            Button("タグを削除", role: .destructive) { act { try await $0.deleteCaptureTag(t.id) } }
        } message: { _ in Text("すべてのキャプチャからこのタグが外れます。キャプチャの画像は削除されません。") }
    }

    private var list: some View {
        Loader(id: version) {
            guard let c = model.client else { throw APIError.invalidServerURL }
            return try await c.captureTags()
        } content: { tags in
            let shown = query.isEmpty ? tags : tags.filter { $0.name.localizedStandardContains(query) }
            List(shown) { t in
                NavigationLink(value: Route.tagCaptures(t)) {
                    LabeledContent { Text("\(t.captureCount) 枚") } label: { Label(t.name, systemImage: "tag") }
                }
                .swipeActions {
                    Button("削除", systemImage: "trash", role: .destructive) { deleted = t }
                    Button("名前を変更", systemImage: "pencil") { name = t.name; edited = t }
                }
                .contextMenu {
                    Button("名前を変更", systemImage: "pencil") { name = t.name; edited = t }
                    Button("削除", systemImage: "trash", role: .destructive) { deleted = t }
                }
            }
            .searchable(text: $query, prompt: "タグの名前で絞り込む")
            .overlay {
                if tags.isEmpty { ContentUnavailableView("タグはまだありません", systemImage: "tag") }
                else if shown.isEmpty { ContentUnavailableView.search(text: query) }
            }
        }
    }

    private func act(_ f: @escaping (APIClient) async throws -> Void) {
        guard let c = model.client else { return }
        Task {
            do { try await f(c) } catch { model.show(error.localizedDescription) }
            version += 1
        }
    }
}

// MARK: - 番組別

struct CaptureProgramsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var programs: [CaptureProgram] = []
    @State private var cursor: String?
    @State private var loading = true
    @State private var error: String?
    @State private var text = ""
    @State private var filter = Filter()

    private struct Filter: Hashable {
        var query = ""
        var hasRecording: Bool?
        var ascending = false
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 320), spacing: 14, alignment: .top)], spacing: 20) {
                ForEach(programs) { p in
                    NavigationLink(value: Route.captureProgram(p)) { card(p) }
                        .buttonStyle(.plain)
                        .onAppear { if p.id == programs.last?.id, cursor != nil { Task { await load(more: true) } } }
                }
            }
            .padding()
        }
        .overlay {
            if programs.isEmpty {
                if loading { ProgressView().controlSize(.large) }
                else if let error { ContentUnavailableView("読み込めませんでした", systemImage: "exclamationmark.triangle", description: Text(error)) }
                else if filter.query.isEmpty { ContentUnavailableView("番組はありません", systemImage: "rectangle.stack") }
                else { ContentUnavailableView.search(text: filter.query) }
            }
        }
        .navigationTitle("番組別")
        .searchable(text: $text, prompt: "番組名・チャンネル名")
        .onSubmit(of: .search) { filter.query = text }
        .onChange(of: text) { _, t in if t.isEmpty { filter.query = "" } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("並び順", selection: $filter.ascending) {
                        Text("放送が新しい順").tag(false)
                        Text("放送が古い順").tag(true)
                    }
                    Picker("録画番組", selection: $filter.hasRecording) {
                        Text("すべての番組").tag(Bool?.none)
                        Text("録画番組あり").tag(Bool?.some(true))
                        Text("録画番組なし").tag(Bool?.some(false))
                    }
                } label: { Label("並べ替えと絞り込み", systemImage: "line.3.horizontal.decrease") }
            }
        }
        .task(id: filter) { await load(more: false) }
        .refreshable { await load(more: false) }
    }

    private func card(_ p: CaptureProgram) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Color(.tertiarySystemFill)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { if let c = p.coverCapture { RemoteImage(url: model.client?.captureImageURL(c), maxPixel: 640) } }
                .overlay(alignment: .bottomTrailing) {
                    if let n = p.captureCount {
                        Text("\(n) 枚").font(.caption2.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.7), in: .capsule).padding(6)
                    }
                }
                .clipShape(.rect(cornerRadius: 12))
            Text(p.title.withoutProgramMarks).font(.subheadline.weight(.semibold)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            Text([p.channel?.name, p.startTime.shortDateTime].compactMap { $0 }.joined(separator: "・"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(.rect)
    }

    private func load(more: Bool) async {
        guard let c = model.client, !more || !loading else { return }
        loading = true
        defer { loading = false }
        let f = filter
        do {
            let r = try await c.capturePrograms(cursor: more ? cursor : nil, query: f.query, hasRecording: f.hasRecording, ascending: f.ascending)
            guard f == filter else { return }
            programs = more ? programs + r.programs.filter { p in !programs.contains { $0.id == p.id } } : r.programs
            cursor = r.nextCursor
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription; if !more { programs = [] } }
        }
    }
}

// MARK: - 1 枚表示

struct CaptureViewer: View {
    let library: CaptureLibrary
    let onShowProgram: (CaptureProgram) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var current: Int?
    @State private var zoomed = false
    @State private var hidesControls = false
    @State private var showsInfo = false
    @State private var tagging: TagTarget?
    @State private var confirmsDelete = false
    @FocusState private var focused: Bool

    init(library: CaptureLibrary, start: Int, onShowProgram: @escaping (CaptureProgram) -> Void) {
        self.library = library
        self.onShowProgram = onShowProgram
        _current = State(initialValue: start)
    }

    private var actions: CaptureActions { CaptureActions(model: model, library: library) }

    var body: some View {
        let items = library.flat
        let capture = items.first { $0.id == current }
        NavigationStack {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(items) { c in
                        ZoomableImage(url: model.client?.captureImageURL(c)) { zoomed = $0 }
                            .containerRelativeFrame([.horizontal, .vertical])
                            .onTapGesture { withAnimation { hidesControls.toggle() } }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .scrollIndicators(.hidden)
            .scrollDisabled(zoomed)
            .background(.black)
            .ignoresSafeArea()
            .navigationTitle(capture?.capturedAt.longDateTime ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if let capture { toolbar(capture) } }
            .toolbarVisibility(hidesControls ? .hidden : .visible, for: .navigationBar, .bottomBar)
            .statusBarHidden(hidesControls)
        }
        .environment(\.colorScheme, .dark)
        .inspector(isPresented: $showsInfo) {
            if let capture {
                CaptureInfoPanel(capture: capture) { p in
                    dismiss()
                    onShowProgram(p)
                } onPlay: { video, position in
                    dismiss()
                    if let position { model.play(video, at: position) } else { model.playing = .video(video) }
                }
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
        }
        .overlay(alignment: .bottom) { ToastView().padding(.bottom, 56) }
        .sheet(item: $tagging) { CaptureTagSheet(library: library, ids: $0.ids) }
        .task(id: current) { if let current { await library.loadNeighbors(of: current) } }
        .focusable(interactions: .edit)
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress { press($0, capture) }
    }

    @ToolbarContentBuilder private func toolbar(_ c: Capture) -> some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("写真に保存", systemImage: "square.and.arrow.down") { Task { await actions.save([c]) } }
                Button("画像をコピー", systemImage: "doc.on.doc") { copy(c) }
                if let t = c.captionText, !t.isEmpty {
                    Button("字幕をコピー", systemImage: "text.quote") { UIPasteboard.general.string = t; model.show("字幕をコピーしました。") }
                }
                if let video = c.captureProgramID.flatMap({ library.programs[$0]?.recordedProgramIDs.first }) {
                    Button("録画番組のサムネイルにする", systemImage: "photo.badge.checkmark") { setThumbnail(c, video) }
                }
                if model.isAdmin {
                    Divider()
                    Button("キャプチャを削除…", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                }
            } label: { Label("その他", systemImage: "ellipsis") }
            .confirmationDialog("このキャプチャを削除しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("キャプチャを削除", role: .destructive) { Task { await delete(c) } }
            } message: { Text("サーバーに保存した画像ファイルも削除されます。同じ画像がほかのフォルダーにもあれば、それも削除されます。") }
        }
        ToolbarItemGroup(placement: .bottomBar) {
            Button(c.isFavorite == true ? "お気に入りを外す" : "お気に入り", systemImage: c.isFavorite == true ? "heart.fill" : "heart") {
                Task { await actions.setFavorite([c.id], c.isFavorite != true) }
            }
            Button("タグ", systemImage: c.tagIDs?.isEmpty == false ? "tag.fill" : "tag") { tag(c) }
            Spacer()
            if let u = model.client?.captureImageURL(c) {
                ShareLink(item: SharedCapture(id: c.id, url: u, name: c.fileName()), preview: SharePreview(c.fileName()))
            }
            Button("情報", systemImage: showsInfo ? "info.circle.fill" : "info.circle") { showsInfo.toggle() }
        }
    }

    private func press(_ p: KeyPress, _ c: Capture?) -> KeyPress.Result {
        guard let c else { return .ignored }
        switch p.key {
        case .leftArrow: step(-1)
        case .rightArrow: step(1)
        case .escape: dismiss()
        case .delete, .deleteForward: if model.isAdmin { confirmsDelete = true }
        case "f": Task { await actions.setFavorite([c.id], c.isFavorite != true) }
        case "t": tag(c)
        case "d": Task { await actions.save([c]) }
        case "i": showsInfo.toggle()
        default: return .ignored
        }
        return .handled
    }

    private func step(_ n: Int) {
        let items = library.flat
        guard let i = items.firstIndex(where: { $0.id == current }), items.indices.contains(i + n) else { return }
        withAnimation { current = items[i + n].id }
    }

    private func tag(_ c: Capture) {
        if model.isLoggedIn { tagging = TagTarget(ids: [c.id]) } else { model.show(CaptureActions.needsLogin) }
    }

    private func copy(_ c: Capture) {
        guard let u = model.client?.captureImageURL(c) else { return }
        Task {
            guard let i = await ImageLoader.shared.image(u, token: nil) else { return }
            UIPasteboard.general.image = i
            model.show("画像をコピーしました。")
        }
    }

    private func setThumbnail(_ c: Capture, _ video: Int) {
        guard let client = model.client else { return }
        Task {
            do {
                try await client.setThumbnail(video, captureID: c.id)
                await ImageLoader.shared.remove(client.thumbnailURL(video))
                model.libraryVersion += 1
                model.show("録画番組のサムネイルにしました。")
            } catch { model.show(error.localizedDescription) }
        }
    }

    private func delete(_ c: Capture) async {
        let items = library.flat
        let i = items.firstIndex { $0.id == c.id } ?? 0
        let next = items.indices.contains(i + 1) ? items[i + 1].id : i > 0 ? items[i - 1].id : nil
        await actions.delete([c.id])
        if !library.flat.contains(where: { $0.id == c.id }) {
            if let next { current = next } else { dismiss() }
        }
    }
}

private struct CaptureInfoPanel: View {
    let capture: Capture
    let onShowProgram: (CaptureProgram) -> Void
    let onPlay: (RecordedProgram, Double?) -> Void
    @Environment(AppModel.self) private var model
    @State private var detail: CaptureDetail?

    var body: some View {
        List {
            if let t = capture.captionText, !t.isEmpty {
                Section("字幕") { Text(t).textSelection(.enabled) }
            }
            Section("番組") {
                if let p = detail?.program {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(p.title).font(.headline)
                        Text([p.channel?.name, p.startTime.shortDateTime].compactMap { $0 }.joined(separator: "・"))
                            .font(.caption).foregroundStyle(.secondary)
                        if !p.description.isEmpty { Text(p.description).font(.subheadline) }
                    }
                    if let id = p.recordedProgramIDs.first {
                        Button(capture.playbackPosition == nil ? "録画を再生" : "この場面から再生", systemImage: "play.fill") {
                            Task {
                                do { if let v = try await model.client?.video(id) { onPlay(v, capture.playbackPosition) } }
                                catch { model.show(error.localizedDescription) }
                            }
                        }
                    }
                    Button("この番組のキャプチャ", systemImage: "photo.on.rectangle") { onShowProgram(p) }
                } else if detail != nil {
                    Text("この画像には番組の情報が記録されていません。").foregroundStyle(.secondary)
                } else { ProgressView() }
            }
            Section("画像") {
                LabeledContent("撮影日時", value: capture.capturedAt.longDateTime)
                if let b = capture.broadcastAt { LabeledContent("放送日時", value: b.longDateTime) }
                if let s = capture.playbackPosition { LabeledContent("再生位置", value: "開始から \(Format.clock(s))") }
                LabeledContent("サイズ", value: "\(capture.imageWidth)×\(capture.imageHeight)・\(Format.bytes(capture.fileSize))")
                if composed != "" { LabeledContent("合成", value: composed) }
            }
            if let files = detail?.files, !files.isEmpty {
                Section("保存場所") {
                    ForEach(files, id: \.self) { f in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f.filePath).font(.caption.monospaced()).textSelection(.enabled)
                            if f.status != "Available" {
                                Text(f.status == "Missing" ? "ファイルが見つかりません" : "ファイルを読み込めません").font(.caption).foregroundStyle(.orange)
                            }
                        }
                    }
                }
            }
        }
        .task(id: capture.id) {
            detail = nil
            detail = try? await model.client?.capture(capture.id)
        }
    }

    private var composed: String {
        [capture.isCaptionComposited == true ? "字幕" : nil, capture.isCommentComposited == true ? "コメント" : nil]
            .compactMap { $0 }.joined(separator: "・")
    }
}

import KonomiCore
import Observation
import SwiftUI

/// 番組表: 横にチャンネル、縦に時間。すべての日をつなげて並べ、番組は見えている日の分だけ読む。
struct TimetableScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalClass
    @SceneStorage("timetable.type") private var typeRaw = "GR"
    /// 表の先頭。最初の日の 4:00。
    @State private var origin: Date?
    @State private var dayCount = 1
    /// 読み込んだ番組表 (先頭から何日目か)。
    @State private var tables: [Int: TimeTable] = [:]
    /// 読み直す日。読み終わるまでは前の内容を出しておく。
    @State private var stale: Set<Int> = []
    @State private var loadedSource: String?
    @State private var columns: [Column] = []
    /// 画面の上端に見えている日 (その日の 4:00)。
    @State private var visibleDay = Date.now
    @State private var types: [ChannelType] = ChannelType.allCases
    @State private var error: String?
    @State private var selected: SelectedProgram?
    @State private var position = ScrollPosition()
    @State private var offset = ScrollOffset()
    /// 見えている範囲を 1 マスの大きさで丸めたもの。この周りの番組だけを置く。
    @State private var window = Window()
    @State private var scrolledToNow = false
    /// タブを離れたときの位置。戻ると先頭に戻ってしまうので、これで元に戻す。
    @State private var leftAt: CGPoint?
    /// 表の配置が終わったか。それまでは動かしても無視される。
    @State private var laidOut = false
    @State private var showsSettings = false

    /// 文字の大きさに合わせてマスも広げる。上限より大きい文字は、表の中だけ上限の大きさで出す。
    @ScaledMetric(relativeTo: .caption) private var typeScale: CGFloat = 1
    private static let largestType = DynamicTypeSize.accessibility2
    private var cellScale: CGFloat { min(max(typeScale, 1), 1.8) }
    private var hourColumn: CGFloat { 34 * min(cellScale, 1.5) }
    private var header: CGFloat { 52 * min(cellScale, 1.5) }
    private var type: ChannelType? { ChannelType(rawValue: typeRaw) }
    private var columnWidth: CGFloat { Self.columnWidth(settings.synced.timetableChannelWidth, regular: sizeClass == .regular) * cellScale }
    private var hourHeight: CGFloat { Self.hourHeight(settings.synced.timetableHourHeight, regular: sizeClass == .regular) * cellScale }

    static func columnWidth(_ o: SizeOption, regular: Bool) -> CGFloat {
        switch o {
        case .wide: regular ? 180 : 120
        case .normal: regular ? 150 : 100
        case .narrow: regular ? 120 : 80
        }
    }

    static func hourHeight(_ o: SizeOption, regular: Bool) -> CGFloat {
        switch o {
        case .wide: regular ? 240 : 160
        case .normal: regular ? 180 : 120
        case .narrow: regular ? 120 : 80
        }
    }

    struct SelectedProgram: Identifiable {
        let program: Program
        let channel: Channel
        var id: String { program.id }
    }

    /// 見出しを固定するためのスクロール位置。見出しだけが読むので、番組のマスは描き直されない。
    @Observable
    final class ScrollOffset { var point = CGPoint.zero }

    /// hours は表の先頭からの時間。
    struct Window: Equatable {
        var columns = 0...8
        var hours = 0...24
    }

    struct Column: Identifiable {
        let channel: Channel
        var programs: [TimeTableProgram]
        var id: String { channel.id }
    }

    private struct LoadKey: Equatable {
        var source: String
        var origin: Date?
        var days: ClosedRange<Int>
    }

    static func broadcastDay(of date: Date) -> Date {
        let shifted = date.addingTimeInterval(-4 * 3600)
        return Calendar.tokyo.startOfDay(for: shifted).addingTimeInterval(4 * 3600)
    }

    var body: some View {
        Group {
            if let origin {
                grid(from: origin).dynamicTypeSize(...Self.largestType)
            } else if let error {
                ContentUnavailableView {
                    Label("番組表を読み込めませんでした", systemImage: "calendar.badge.exclamationmark")
                } description: { Text(error) } actions: {
                    Button("再読み込み") { Task { await load() } }.buttonStyle(.bordered)
                }
            } else {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            // 横向きの iPhone では番組表の高さを優先し、日付はメニューで選ぶ
            if verticalClass != .compact {
                FilterChips(items: days.map { (id: Self.key($0), label: label($0)) },
                            selection: Binding(get: { Self.key(visibleDay) }, set: { k in if let d = days.first(where: { Self.key($0) == k }) { go(to: d) } }))
                    .background(.bar)
            }
        }
        .navigationTitle("番組表")
        .navigationSubtitle("\(label(visibleDay))・\(type?.label ?? "ピン留め")")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("現在時刻へ", systemImage: "clock") { scrollToNow() }.tint(.primary)
                Menu {
                    Picker("放送波", selection: $typeRaw) {
                        if !settings.synced.pinnedChannelIDs.isEmpty { Text("ピン留め").tag("pinned") }
                        ForEach(types) { Text($0.label).tag($0.rawValue) }
                    }
                    if verticalClass == .compact {
                        Picker("日付", selection: Binding(get: { visibleDay }, set: { go(to: $0) })) { ForEach(days, id: \.self) { Text(label($0)).tag($0) } }.pickerStyle(.menu)
                    }
                    Button("番組表の表示設定…", systemImage: "slider.horizontal.3") { showsSettings = true }
                } label: { Label("表示", systemImage: "line.3.horizontal.decrease") }
                .tint(.primary)
            }
        }
        .menuToolbar()
        .task(id: LoadKey(source: source, origin: origin, days: neededDays)) { await load() }
        .task {
            if let t = try? await model.client?.channels().availableTypes, !t.isEmpty { types = t }
        }
        .sheet(item: $selected, onDismiss: { Task { await reload() } }) { s in
            NavigationStack { ProgramDetailScreen(program: s.program, channel: s.channel).withRoutes() }
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showsSettings) {
            NavigationStack {
                TimetableSettingsScreen()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { showsSettings = false } } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: 日付

    private static func key(_ d: Date) -> String { String(Int(d.timeIntervalSince1970)) }
    private func label(_ d: Date) -> String { d == labelledDay(of: .now) ? "今日 \(d.monthDayWeekday)" : d.monthDayWeekday }

    /// 日付が変わる時刻。28 時間表記なら 4 時、そうでなければ 0 時。
    private var firstHour: Int { settings.synced.uses28HourClock ? 4 : 0 }

    /// その時刻の日付 (その日の 4:00 で表す)。
    private func labelledDay(of date: Date) -> Date {
        firstHour == 4 ? Self.broadcastDay(of: date) : Calendar.tokyo.startOfDay(for: date).addingTimeInterval(4 * 3600)
    }

    private var days: [Date] {
        guard let origin else { return [labelledDay(of: .now)] }
        return (0..<dayCount).map { origin.addingTimeInterval(Double($0) * 86400) }
    }

    private func go(to d: Date) {
        if d == labelledDay(of: .now) { scrollToNow() } else { scroll(to: d) }
    }

    private func scrollToNow() { scroll(to: .now.addingTimeInterval(-1800)) }

    private func scroll(to date: Date) {
        guard let origin else { return }
        let p = CGPoint(x: offset.point.x, y: max(0, y(date, from: origin)))
        // 遠い日まで動かすと途中の日をすべて通るので、すぐに移る
        if abs(p.y - offset.point.y) < 36 * hourHeight { withAnimation { position.scrollTo(point: p) } } else { position.scrollTo(point: p) }
    }

    // MARK: 読み込み

    private var source: String { type?.rawValue ?? settings.synced.pinnedChannelIDs.joined(separator: ",") }

    /// 番組を読んでおく日。見えている範囲の前後 6 時間まで含める。
    private var neededDays: ClosedRange<Int> {
        let last = dayCount - 1
        let low = min(max(0, (window.hours.lowerBound - 6) / 24), last)
        return low...max(low, min(last, (window.hours.upperBound + 6) / 24))
    }

    private func load() async {
        guard let c = model.client else { return }
        if type == nil, settings.synced.pinnedChannelIDs.isEmpty { typeRaw = "GR"; return }
        let key = source, wave = type
        let pinned = wave == nil ? settings.synced.pinnedChannelIDs : []
        error = nil
        func fetch(_ day: Date) async throws -> TimeTable {
            let t = try await c.timetable(start: day, end: day.addingTimeInterval(86400), type: wave, pinnedChannelIDs: pinned)
            try Task.checkCancellation()
            return t
        }
        do {
            if origin == nil || loadedSource != key {
                let day = origin.map { $0.addingTimeInterval(Double(neededDays.lowerBound) * 86400) } ?? Self.broadcastDay(of: .now)
                start(try await fetch(day), day: day, source: key)
            }
            guard let origin else { return }
            // 見えている日を先に読み、前後の日も続けて読んでおく
            let near = max(0, neededDays.lowerBound - 1)...min(dayCount - 1, neededDays.upperBound + 1)
            let order = [shownDay] + Array(neededDays) + Array(near)
            for i in order where tables[i] == nil || stale.contains(i) {
                let t = try await fetch(origin.addingTimeInterval(Double(i) * 86400))
                tables[i] = t
                stale.remove(i)
                rebuild()
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func reload() async {
        stale = Set(tables.keys)
        await load()
    }

    /// 最初に読んだ 1 日分から、表の範囲を決める。
    private func start(_ t: TimeTable, day: Date, source: String) {
        let today = Self.broadcastDay(of: .now)
        // 過去の番組表が長く残っているサーバーでも、2 週間前までに抑える
        let first = min(max(Self.broadcastDay(of: t.dateRange.earliest), today.addingTimeInterval(-14 * 86400)), day)
        let last = max(Self.broadcastDay(of: t.dateRange.latest), day)
        if let old = origin, old != first {
            // 先頭の日が変わっても、見ている時刻を保つ
            position.scrollTo(point: CGPoint(x: offset.point.x, y: max(0, offset.point.y + y(old, from: first))))
        }
        origin = first
        dayCount = min(Int((last.timeIntervalSince(first) / 86400).rounded()) + 1, 32)
        tables = [Int((day.timeIntervalSince(first) / 86400).rounded()): t]
        stale = []
        loadedSource = source
        rebuild()
    }

    /// 読んだ日をつなげて、チャンネルごとの列にする。日をまたぐ番組は両方の日に入っているので、1 つにする。
    private func rebuild() {
        var out: [Column] = []
        for (_, t) in tables.sorted(by: { $0.key < $1.key }) {
            var at = 0
            for c in Self.columns(of: t) {
                if let i = out.firstIndex(where: { $0.id == c.id }) {
                    let known = Set(out[i].programs.map(\.id))
                    out[i].programs += c.programs.filter { !known.contains($0.id) }
                    at = i + 1
                } else {
                    out.insert(c, at: at)
                    at += 1
                }
            }
        }
        columns = out
    }

    private static func columns(of t: TimeTable) -> [Column] {
        t.channels.flatMap { c in
            [Column(channel: c.channel, programs: c.programs)] + (c.subchannels ?? []).map { Column(channel: $0.channel, programs: $0.programs) }
        }
    }

    /// 開いたときは今の時刻、タブを戻ったときは前の位置を出す。
    private func showInitialPosition() {
        guard laidOut, let origin else { return }
        if let p = leftAt {
            leftAt = nil
            position.scrollTo(point: p)
        } else if !scrolledToNow {
            scrolledToNow = true
            position.scrollTo(point: CGPoint(x: 0, y: max(0, y(.now.addingTimeInterval(-1800), from: origin))))
        }
    }

    // MARK: 表

    private func y(_ date: Date, from origin: Date) -> CGFloat { CGFloat(date.timeIntervalSince(origin) / 3600) * hourHeight }

    private func grid(from origin: Date) -> some View {
        let width = CGFloat(columns.count) * columnWidth
        let total = dayCount * 24
        let height = CGFloat(total) * hourHeight
        let hours = window.hours.clamped(to: 0...total)
        let from = origin.addingTimeInterval(Double(hours.lowerBound) * 3600), to = origin.addingTimeInterval(Double(hours.upperBound) * 3600)
        return ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(columns.enumerated()).filter { window.columns.contains($0.offset) }, id: \.element.id) { i, column in
                    ForEach(column.programs.filter { $0.program.startTime < to && $0.program.endTime > from }) { p in
                        cell(p, channel: column.channel, x: hourColumn + CGFloat(i) * columnWidth, origin: origin, height: height)
                    }
                }
                ForEach(dayBreaks(hours), id: \.self) { h in
                    Rectangle().fill(.secondary).frame(width: width, height: 1).offset(x: hourColumn, y: header + CGFloat(h) * hourHeight - 1)
                }
                .allowsHitTesting(false)
                .zIndex(1)
                TimelineView(.periodic(from: .now, by: 60)) { ctx in
                    let ny = y(ctx.date, from: origin)
                    if ny > 0 && ny < height {
                        Rectangle().fill(.red).frame(width: width, height: 1.5)
                            .overlay(alignment: .leading) { Circle().fill(.red).frame(width: 8, height: 8).offset(x: -4) }
                            .offset(x: hourColumn, y: header + ny)
                    }
                }
                .allowsHitTesting(false)
                .zIndex(2)
                Pinned(offset: offset, horizontal: true) { hourLabels(hours, origin: origin) }
                    .offset(y: header + CGFloat(hours.lowerBound) * hourHeight).zIndex(3)
                Pinned(offset: offset, vertical: true) { channelLabels(columns.map(\.channel)) }.offset(x: hourColumn).zIndex(4)
                Pinned(offset: offset, horizontal: true, vertical: true) { Rectangle().fill(.bar).frame(width: hourColumn, height: header) }.zIndex(5)
            }
            .frame(width: hourColumn + width, height: header + height, alignment: .topLeading)
        }
        .scrollPosition($position)
        .onDisappear { leftAt = offset.point }
        .onAppear { Task { showInitialPosition() } }
        .onScrollGeometryChange(for: Bool.self) { $0.containerSize.height > 0 && $0.contentSize.height > $0.containerSize.height } action: { _, ready in
            laidOut = ready
            // 配置の途中で動かすと無視されるので、次の周期で動かす
            Task { showInitialPosition() }
        }
        .onScrollGeometryChange(for: CGRect.self) { g in
            CGRect(x: max(0, g.contentOffset.x + g.contentInsets.leading), y: max(0, g.contentOffset.y + g.contentInsets.top),
                   width: g.containerSize.width, height: g.containerSize.height)
        } action: { _, r in
            offset.point = r.origin
            let c = Int(r.minX / columnWidth), h = Int(r.minY / hourHeight)
            let w = Window(columns: max(0, c - 2)...(c + Int(r.width / columnWidth) + 2), hours: max(0, h - 2)...(h + Int(r.height / hourHeight) + 3))
            if w != window { window = w }
            updateVisibleDay(top: r.minY)
        }
        // 大きさの設定を変えても、見ている時刻を保つ
        .onChange(of: hourHeight) { old, new in position.scrollTo(point: CGPoint(x: offset.point.x, y: offset.point.y * new / old)) }
        .refreshable { await reload() }
        .overlay {
            if loadedSource == source, tables[shownDay] != nil {
                if columns.isEmpty { ContentUnavailableView("チャンネルがありません", systemImage: "calendar") }
            } else if error != nil {
                Button("再読み込み", systemImage: "arrow.clockwise") { Task { await load() } }.buttonStyle(.glass)
            } else {
                ProgressView().controlSize(.large)
            }
        }
    }

    /// 上端に見えている日が、先頭から何日目か。
    private var shownDay: Int { min(max(0, (window.hours.lowerBound + 2) / 24), dayCount - 1) }

    private func updateVisibleDay(top: CGFloat) {
        guard let origin else { return }
        // 見出しのすぐ下に少しだけ残っている時間は数えない
        let d = labelledDay(of: origin.addingTimeInterval(Double(top / hourHeight) * 3600 + 600))
        let shown = min(d, origin.addingTimeInterval(Double(dayCount - 1) * 86400))
        if shown != visibleDay { visibleDay = shown }
    }

    /// 日付の変わり目 (先頭からの時間)。
    private func dayBreaks(_ hours: ClosedRange<Int>) -> [Int] { hours.filter { $0 > 0 && ($0 + 4) % 24 == firstHour } }

    private func hourLabels(_ hours: ClosedRange<Int>, origin: Date) -> some View {
        VStack(spacing: 0) {
            ForEach(hours.lowerBound..<hours.upperBound, id: \.self) { h in
                let clock = (h + 4) % 24
                VStack(spacing: 2) {
                    Text("\(firstHour == 4 && clock < 4 ? clock + 24 : clock)").font(.callout.weight(.bold).monospacedDigit())
                    if clock == firstHour {
                        let day = Calendar.tokyo.dateComponents([.month, .day], from: origin.addingTimeInterval(Double(h) * 3600))
                        Text("\(day.month ?? 0)/\(day.day ?? 0)").font(.caption2.weight(.semibold)).foregroundStyle(.tint)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                .padding(.top, 4)
                .frame(width: hourColumn, height: hourHeight, alignment: .top)
                .overlay(alignment: .top) { Divider() }
            }
        }
        .background(.bar)
    }

    private func channelLabels(_ channels: [Channel]) -> some View {
        HStack(spacing: 0) {
            ForEach(channels) { c in
                Menu {
                    let pinned = settings.synced.pinnedChannelIDs.contains(c.id)
                    Button("いま放送中の番組を見る", systemImage: "tv") {
                        Task { if let live = try? await model.client?.channel(c.id) { model.playing = .live(live) } }
                    }
                    Button(pinned ? "ピン留めを外す" : "ピン留め", systemImage: pinned ? "pin.slash" : "pin") { settings.togglePin(c.id) }
                } label: {
                    VStack(spacing: 3) {
                        ChannelLogo(channel: c, height: 22)
                        Text("\(c.numberLabel) \(c.name)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.horizontal, 4)
                    .frame(width: columnWidth, height: header)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .background(.bar)
    }

    private func cell(_ p: TimeTableProgram, channel: Channel, x: CGFloat, origin: Date, height: CGFloat) -> some View {
        let top = max(0, y(p.program.startTime, from: origin)), bottom = min(height, y(p.program.endTime, from: origin))
        return TimetableCell(item: p, width: columnWidth, height: max(0, bottom - top)) {
            selected = SelectedProgram(program: p.program, channel: channel)
        }
        .equatable()
        .offset(x: x, y: header + top)
    }
}

/// スクロールしても端に残る見出し。
private struct Pinned<Content: View>: View {
    let offset: TimetableScreen.ScrollOffset
    var horizontal = false
    var vertical = false
    @ViewBuilder let content: Content

    init(offset: TimetableScreen.ScrollOffset, horizontal: Bool = false, vertical: Bool = false, @ViewBuilder content: () -> Content) {
        self.offset = offset
        self.horizontal = horizontal
        self.vertical = vertical
        self.content = content()
    }

    var body: some View {
        content.offset(x: horizontal ? offset.point.x : 0, y: vertical ? offset.point.y : 0)
    }
}

private struct TimetableCell: View, Equatable {
    let item: TimeTableProgram
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void
    @Environment(AppSettings.self) private var settings
    @State private var hovered = false

    nonisolated static func == (a: TimetableCell, b: TimetableCell) -> Bool {
        a.item == b.item && a.width == b.width && a.height == b.height
    }

    var body: some View {
        let p = item.program
        let color = settings.synced.genreColor(p.genres.first)
        let ended = p.endTime < .now
        let dimmed = settings.synced.timetableDimsShopping && p.genres.contains { $0.middle == "ショッピング・通販" }
        let expanded = hovered && settings.synced.timetableHoverExpand
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(String(format: "%02d", Calendar.tokyo.component(.minute, from: p.startTime)))
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.secondary)
                    if let r = item.reservation {
                        Image(systemName: r.status == "Recording" ? "record.circle.fill" : "record.circle")
                            .font(.caption2)
                            .foregroundStyle(r.recordingAvailability == "Full" ? .red : .orange)
                    }
                    Text(p.title.withoutProgramMarks).font(.caption.weight(.semibold)).multilineTextAlignment(.leading)
                }
                if height > 70 || expanded, !p.description.isEmpty {
                    Text(p.description).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
            }
            .padding(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 4))
            .frame(width: width - 2, alignment: .topLeading)
            .frame(minHeight: max(height - 2, 0), maxHeight: expanded ? nil : max(height - 2, 0), alignment: .topLeading)
            .background(color.opacity(0.16))
            .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
            .overlay { if let r = item.reservation { RoundedRectangle(cornerRadius: 6).strokeBorder(r.recordingAvailability == "Full" ? .red : .orange, lineWidth: 1.5) } }
            .background(Color(.systemBackground))
            .clipShape(.rect(cornerRadius: 6))
            .shadow(radius: expanded ? 6 : 0)
            .opacity(dimmed ? 0.4 : ended ? 0.6 : 1)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: expanded)
        .onHover { hovered = $0 }
        .zIndex(expanded ? 1 : 0)
        .accessibilityLabel("\(p.startTime.hourMinute) \(p.title.withoutProgramMarks)\(item.reservation == nil ? "" : "、録画予約済み")")
    }
}

extension ClientSettings {
    /// 番組表のジャンルの色。サーバーの大分類名は「/」と「・」の両方の表記がある。
    func genreColor(_ g: Genre?) -> Color {
        guard let major = g?.major.replacingOccurrences(of: "/", with: "・") else { return GenreColor.white.color }
        return (timetableGenreColors.first { $0.key.replacingOccurrences(of: "/", with: "・") == major }?.value ?? .white).color
    }
}

extension GenreColor {
    var swatch: Image {
        Image(uiImage: UIImage(systemName: "circle.fill")!.withTintColor(UIColor(color), renderingMode: .alwaysOriginal))
    }

    var color: Color {
        switch self {
        case .white: .gray
        case .pink: Color(hex: "#f50094") ?? .pink
        case .red: Color(hex: "#e1512d") ?? .red
        case .orange: Color(hex: "#ff9800") ?? .orange
        case .yellow: Color(hex: "#f2d900") ?? .yellow
        case .lime: Color(hex: "#8bc34a") ?? .green
        case .teal: Color(hex: "#009688") ?? .teal
        case .cyan: Color(hex: "#03a9f4") ?? .cyan
        case .blue: Color(hex: "#4e7ac1") ?? .blue
        case .ochre: Color(hex: "#c59a2f") ?? .yellow
        case .brown: Color(hex: "#a3421f") ?? .brown
        }
    }
}

/// 番組表の大きさと色。
struct TimetableSettingsScreen: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                Picker("チャンネルの幅", selection: $s.synced.timetableChannelWidth) { ForEach(SizeOption.allCases) { Text($0.label).tag($0) } }
                Picker("1 時間の高さ", selection: $s.synced.timetableHourHeight) { ForEach(SizeOption.allCases) { Text($0.label).tag($0) } }
            }
            Section {
                Toggle("ショッピング番組を目立たなくする", isOn: $s.synced.timetableDimsShopping)
                if UIDevice.current.userInterfaceIdiom == .pad {
                    Toggle("ポインターを重ねた番組を広げる", isOn: $s.synced.timetableHoverExpand)
                }
            }
            Section("ジャンルの色") {
                ForEach(GenreTable.all.map(\.major), id: \.self) { major in
                    Picker(selection: Binding(get: { color(major) }, set: { set(major, $0) })) {
                        ForEach(GenreColor.allCases) { c in
                            Label { Text(c.label) } icon: { c.swatch }.tag(c)
                        }
                    } label: {
                        Label { Text(major) } icon: { Image(systemName: "circle.fill").foregroundStyle(color(major).color) }
                    }
                }
                Button("色を元に戻す") { settings.synced.timetableGenreColors = ClientSettings.defaultGenreColors }
            }
        }
        .navigationTitle("番組表")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func key(_ major: String) -> String {
        settings.synced.timetableGenreColors.keys.first {
            $0.replacingOccurrences(of: "/", with: "・") == major.replacingOccurrences(of: "/", with: "・")
        } ?? major
    }
    private func color(_ major: String) -> GenreColor { settings.synced.timetableGenreColors[key(major)] ?? .white }
    private func set(_ major: String, _ c: GenreColor) { settings.synced.timetableGenreColors[key(major)] = c }
}

// MARK: - 番組の詳細

struct ProgramDetailScreen: View {
    let program: Program
    @State var channel: Channel?
    /// 別の画面から進んで開いたとき (戻るボタンがあるので閉じるボタンを出さない)。
    var pushed = false
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var reservation: Reservation?
    @State private var presets: [RecordSettingsPresets.Preset] = []
    @State private var createsCondition = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    if let channel { ChannelLogo(channel: channel, height: 28) }
                    VStack(alignment: .leading, spacing: 1) {
                        if let channel { Text("\(channel.numberLabel)  \(channel.name)").font(.footnote).foregroundStyle(.secondary) }
                        Text("\(program.startTime.monthDayWeekday) \(program.timeRange) (\(Format.duration(program.duration)))")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Text(program.title.withoutProgramMarks).font(.title2.bold()).textSelection(.enabled)
                ProgramMarkLine(title: program.title)
                tags
                HStack(spacing: 12) {
                    if model.isEDCB { reserveButton }
                    if program.isOnAir(at: .now), channel?.isWatchable == true {
                        Button { watch() } label: {
                            Label("視聴する", systemImage: "tv").frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .controlSize(.large)
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                ProgramDescription(description: program.description, detail: program.detail, genres: program.genres)
                technical
                if model.isEDCB {
                    Button("この番組名で自動予約を作成…", systemImage: "wand.and.stars") { createsCondition = true }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .toolbar {
            if !pushed { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .sheet(isPresented: $createsCondition) {
            NavigationStack {
                ConditionEditor(condition: nil, initial: {
                    var c = ProgramSearchCondition()
                    c.keyword = program.title
                    return c
                }())
            }
        }
        .task {
            if channel == nil { channel = try? await model.client?.channel(program.channelID).channel }
        }
        .onAppear { Task { await findReservation() } }
    }

    private var tags: some View {
        HStack(spacing: 6) {
            ForEach((program.secondaryAudioType != nil ? ["副音声あり"] : []) + (program.isFree ? [] : ["有料"]), id: \.self) { t in
                Text(t).font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.fill.tertiary, in: .capsule)
            }
        }
    }

    @ViewBuilder private var technical: some View {
        let rows = [("映像", program.videoResolution), ("主音声", program.primaryAudioType), ("副音声", program.secondaryAudioType)]
            .compactMap { r in r.1.map { (r.0, $0) } }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(rows, id: \.0) { r in LabeledContent(r.0, value: r.1).font(.footnote) }
            }
        }
    }

    @ViewBuilder private var reserveButton: some View {
        if let reservation {
            NavigationLink(value: Route.reservation(reservation)) {
                Label(reservation.isRecordingInProgress ? "録画中" : reservation.recordSettings.isEnabled ? "予約済み" : "予約 (無効)",
                      systemImage: "record.circle.fill")
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.bordered)
            .tint(.red)
        } else if program.endTime > .now {
            if presets.count > 1 {
                Menu {
                    ForEach(presets) { p in Button(p.name) { Task { await reserve(p.recordSettings) } } }
                } label: { reserveLabel } primaryAction: { Task { await reserve(nil) } }
                    .menuStyle(.button)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
            } else {
                Button { Task { await reserve(nil) } } label: { reserveLabel }.buttonStyle(.borderedProminent).disabled(busy)
            }
        }
    }

    private var reserveLabel: some View {
        Group { if busy { ProgressView() } else { Label("録画予約", systemImage: "record.circle") } }
            .frame(maxWidth: .infinity, minHeight: 34)
    }

    private func findReservation() async {
        guard model.isEDCB, let c = model.client else { return }
        reservation = try? await c.reservations().reservations.first { $0.program.id == program.id }
        if presets.isEmpty { presets = (try? await c.recordSettingsPresets().presets) ?? [] }
    }

    private func reserve(_ settings: RecordSettings?) async {
        guard let c = model.client else { return }
        guard program.duration > 0 else { error = "放送時間が未定のため、録画予約できません。"; return }
        busy = true
        defer { busy = false }
        do {
            let s = if let settings { settings } else { await c.defaultRecordSettings() }
            try await c.addReservation(programID: program.id, settings: s)
            await findReservation()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func watch() {
        guard let c = model.client, let channel else { return }
        Task {
            if let live = try? await c.channel(channel.id) {
                if !pushed { dismiss() }
                model.playing = .live(live)
            }
        }
    }
}

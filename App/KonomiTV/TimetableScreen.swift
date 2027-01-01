import KonomiCore
import Observation
import SwiftUI

/// 番組表: 横にチャンネル、縦に時間。1日は 4:00 から翌 4:00 まで。
struct TimetableScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalClass
    @SceneStorage("timetable.type") private var typeRaw = "GR"
    @State private var day = TimetableScreen.broadcastDay(of: .now)
    @State private var table: TimeTable?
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

    struct Window: Equatable {
        var columns = 0...8
        var hours = 0...24
    }

    static func broadcastDay(of date: Date) -> Date {
        let shifted = date.addingTimeInterval(-4 * 3600)
        return Calendar.tokyo.startOfDay(for: shifted).addingTimeInterval(4 * 3600)
    }

    var body: some View {
        Group {
            if let table {
                grid(table).dynamicTypeSize(...Self.largestType)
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
                FilterChips(items: days.map { (id: Self.key($0), label: Self.label($0)) },
                            selection: Binding(get: { Self.key(day) }, set: { k in if let d = days.first(where: { Self.key($0) == k }) { day = d } }))
                    .background(.bar)
            }
        }
        .navigationTitle("番組表")
        .navigationSubtitle("\(Self.label(day))・\(type?.label ?? "ピン留め")")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("現在時刻へ", systemImage: "clock") {
                    let today = Self.broadcastDay(of: .now)
                    if day == today { scrollToNow() } else { scrolledToNow = false; day = today }
                }
                .tint(.primary)
                Menu {
                    Picker("放送波", selection: $typeRaw) {
                        if !settings.synced.pinnedChannelIDs.isEmpty { Text("ピン留め").tag("pinned") }
                        ForEach(types) { Text($0.label).tag($0.rawValue) }
                    }
                    if verticalClass == .compact {
                        Picker("日付", selection: $day) { ForEach(days, id: \.self) { Text(Self.label($0)).tag($0) } }.pickerStyle(.menu)
                    }
                    Button("番組表の表示設定…", systemImage: "slider.horizontal.3") { showsSettings = true }
                } label: { Label("表示", systemImage: "line.3.horizontal.decrease") }
                .tint(.primary)
            }
        }
        .accountToolbar()
        .task(id: "\(typeRaw)-\(day.timeIntervalSince1970)") { await load() }
        .task {
            if let t = try? await model.client?.channels().availableTypes, !t.isEmpty { types = t }
        }
        .sheet(item: $selected, onDismiss: { Task { await load() } }) { s in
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

    private static func key(_ d: Date) -> String { String(Int(d.timeIntervalSince1970)) }
    private static func label(_ d: Date) -> String {
        d == broadcastDay(of: .now) ? "今日 \(d.monthDayWeekday)" : d.monthDayWeekday
    }

    private var days: [Date] {
        let today = Self.broadcastDay(of: .now)
        let first = table.map { Self.broadcastDay(of: $0.dateRange.earliest) } ?? today
        let last = table.map { Self.broadcastDay(of: $0.dateRange.latest) } ?? today.addingTimeInterval(7 * 86400)
        // 過去の番組表が長く残っているサーバーでも、選べる日付は前後 2 週間ほどに抑える
        var d = max(min(first, today), today.addingTimeInterval(-14 * 86400))
        var out: [Date] = []
        while d <= last && out.count < 32 {
            out.append(d)
            d = d.addingTimeInterval(86400)
        }
        if !out.contains(day) { out.append(day) }
        return out.sorted()
    }

    private func load() async {
        guard let c = model.client else { return }
        if type == nil, settings.synced.pinnedChannelIDs.isEmpty { typeRaw = "GR"; return }
        do {
            table = try await c.timetable(start: day, end: day.addingTimeInterval(24 * 3600), type: type,
                                          pinnedChannelIDs: type == nil ? settings.synced.pinnedChannelIDs : [])
            error = nil
            showInitialPosition()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    /// 開いたときは今の時刻、タブを戻ったときは前の位置を出す。
    private func showInitialPosition() {
        guard laidOut else { return }
        if let p = leftAt {
            leftAt = nil
            position.scrollTo(point: p)
        } else if !scrolledToNow, day == Self.broadcastDay(of: .now) {
            scrolledToNow = true
            scrollToNow()
        }
    }

    private func scrollToNow() {
        let y = max(0, Date.now.timeIntervalSince(day) / 3600 * hourHeight - hourHeight * 0.5)
        withAnimation { position.scrollTo(point: CGPoint(x: offset.point.x, y: y)) }
    }

    private func columns(_ t: TimeTable) -> [(channel: Channel, programs: [TimeTableProgram])] {
        t.channels.flatMap { c in
            [(c.channel, c.programs)] + (c.subchannels ?? []).map { ($0.channel, $0.programs) }
        }
    }

    private func grid(_ t: TimeTable) -> some View {
        let cols = columns(t)
        let width = CGFloat(cols.count) * columnWidth
        let height = 24 * hourHeight
        let from = day.addingTimeInterval(Double(window.hours.lowerBound) * 3600), to = day.addingTimeInterval(Double(window.hours.upperBound) * 3600)
        return ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                ForEach(cols.indices.filter { window.columns.contains($0) }, id: \.self) { i in
                    ForEach(cols[i].programs.filter { $0.program.startTime < to && $0.program.endTime > from }) { p in
                        cell(p, channel: cols[i].channel, x: hourColumn + CGFloat(i) * columnWidth)
                    }
                }
                TimelineView(.periodic(from: .now, by: 60)) { ctx in
                    let ny = y(ctx.date)
                    if ny > 0 && ny < height {
                        Rectangle().fill(.red).frame(width: width, height: 1.5)
                            .overlay(alignment: .leading) { Circle().fill(.red).frame(width: 8, height: 8).offset(x: -4) }
                            .offset(x: hourColumn, y: header + ny)
                    }
                }
                .allowsHitTesting(false)
                .zIndex(2)
                Pinned(offset: offset, horizontal: true) { hourLabels }.offset(y: header).zIndex(3)
                Pinned(offset: offset, vertical: true) { channelLabels(cols.map(\.channel)) }.offset(x: hourColumn).zIndex(4)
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
        }
        .refreshable { await load() }
        .overlay {
            if cols.isEmpty { ContentUnavailableView("チャンネルがありません", systemImage: "calendar") }
        }
    }

    private var hourLabels: some View {
        VStack(spacing: 0) {
            ForEach(4..<28, id: \.self) { h in
                Text("\(settings.synced.uses28HourClock ? h : h % 24)")
                    .font(.callout.weight(.bold).monospacedDigit())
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

    private func y(_ date: Date) -> CGFloat { CGFloat(date.timeIntervalSince(day) / 3600) * hourHeight }

    private func cell(_ p: TimeTableProgram, channel: Channel, x: CGFloat) -> some View {
        let top = max(0, y(p.program.startTime)), bottom = min(24 * hourHeight, y(p.program.endTime))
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
            } footer: {
                if UIDevice.current.userInterfaceIdiom == .pad { Text("トラックパッドやマウスをつないでいるとき、短い番組の説明も読めるように広げます。") }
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

import KonomiCore
import SwiftUI

/// 番組表: 横にチャンネル、縦に時間。1日は 4:00 から翌 4:00 まで。
struct TimetableScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.horizontalSizeClass) private var sizeClass
    @SceneStorage("timetable.type") private var typeRaw = "GR"
    @State private var day = TimetableScreen.broadcastDay(of: .now)
    @State private var table: TimeTable?
    @State private var error: String?
    @State private var selected: SelectedProgram?
    @State private var position = ScrollPosition()
    @State private var scrolled = CGPoint.zero
    @State private var scrolledToNow = false

    private let hourColumn: CGFloat = 32
    private let header: CGFloat = 52
    private var columnWidth: CGFloat { sizeClass == .regular ? 180 : 122 }
    private var hourHeight: CGFloat { settings.timetableHourHeight }
    private var type: ChannelType? { ChannelType(rawValue: typeRaw) }

    struct SelectedProgram: Identifiable {
        let program: TimeTableProgram
        let channel: Channel
        var id: String { program.id }
    }

    static func broadcastDay(of date: Date) -> Date {
        let shifted = date.addingTimeInterval(-4 * 3600)
        return Calendar.tokyo.startOfDay(for: shifted).addingTimeInterval(4 * 3600)
    }

    var body: some View {
        Group {
            if let table {
                grid(table)
            } else if let error {
                ContentUnavailableView {
                    Label("番組表を読み込めませんでした", systemImage: "calendar.badge.exclamationmark")
                } description: { Text(error) } actions: {
                    Button("再読み込み") { Task { await load() } }.buttonStyle(.glass)
                }
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .navigationTitle(day.formatted(.dateTime.locale(Locale(identifier: "ja_JP")).month().day().weekday(.abbreviated)))
        .navigationSubtitle(type?.label ?? "ピン留め")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("日付", selection: $day) {
                        ForEach(days, id: \.self) { d in
                            Text(d.formatted(.dateTime.locale(Locale(identifier: "ja_JP")).month().day().weekday(.wide))).tag(d)
                        }
                    }
                    Button("現在時刻へ", systemImage: "clock") {
                        day = Self.broadcastDay(of: .now)
                        scrollToNow()
                    }
                } label: { Label("日付", systemImage: "calendar") }
                Menu {
                    Picker("放送波", selection: $typeRaw) {
                        if !settings.pinnedChannelIDs.isEmpty { Text("ピン留め").tag("pinned") }
                        ForEach(ChannelType.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Toggle("ジャンルで色分け", isOn: Binding(get: { settings.showsTimetableGenreColors },
                                                       set: { settings.showsTimetableGenreColors = $0 }))
                    Picker("1 時間の高さ", selection: Binding(get: { settings.timetableHourHeight },
                                                          set: { settings.timetableHourHeight = $0 })) {
                        Text("狭い").tag(120.0)
                        Text("標準").tag(180.0)
                        Text("広い").tag(260.0)
                    }
                } label: { Label("表示", systemImage: "line.3.horizontal.decrease") }
            }
        }
        .task(id: "\(typeRaw)-\(day.timeIntervalSince1970)") { await load() }
        .sheet(item: $selected) { s in
            NavigationStack { ProgramDetailScreen(program: s.program.program, channel: s.channel) }
                .presentationDetents([.medium, .large])
        }
    }

    private var days: [Date] {
        let today = Self.broadcastDay(of: .now)
        let first = table.map { Self.broadcastDay(of: $0.dateRange.earliest) } ?? today
        let last = table.map { Self.broadcastDay(of: $0.dateRange.latest) } ?? today.addingTimeInterval(7 * 86400)
        var out: [Date] = []
        var d = min(first, today)
        while d <= last && out.count < 32 {
            out.append(d)
            d = Calendar.tokyo.date(byAdding: .day, value: 1, to: d) ?? d.addingTimeInterval(86400)
        }
        if !out.contains(day) { out.append(day) }
        return out.sorted()
    }

    private func load() async {
        guard let c = model.client else { return }
        do {
            let end = day.addingTimeInterval(24 * 3600)
            table = try await c.timetable(start: day, end: end, type: type,
                                          pinnedChannelIDs: type == nil ? settings.pinnedChannelIDs : [])
            error = nil
            if !scrolledToNow { scrolledToNow = true; scrollToNow() }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func scrollToNow() {
        let y = max(0, Date.now.timeIntervalSince(day) / 3600 * hourHeight - hourHeight * 0.5)
        withAnimation { position.scrollTo(y: y) }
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
        return ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                // 番組
                ForEach(Array(cols.enumerated()), id: \.offset) { i, col in
                    ForEach(col.programs) { p in
                        programCell(p, channel: col.channel)
                            .offset(x: hourColumn + CGFloat(i) * columnWidth, y: header + y(p.program.startTime))
                    }
                }
                // 現在時刻
                TimelineView(.periodic(from: .now, by: 60)) { ctx in
                    let ny = y(ctx.date)
                    if ny > 0 && ny < height {
                        Rectangle().fill(.red).frame(width: width, height: 1.5)
                            .overlay(alignment: .leading) { Circle().fill(.red).frame(width: 8, height: 8).offset(x: -4) }
                            .offset(x: hourColumn, y: header + ny)
                    }
                }
                // 時刻の列 (左に固定)
                VStack(spacing: 0) {
                    ForEach(0..<24, id: \.self) { h in
                        Text("\((h + 4) % 24)")
                            .font(.callout.weight(.bold).monospacedDigit())
                            .frame(width: hourColumn, height: hourHeight, alignment: .top)
                            .padding(.top, 4)
                            .overlay(alignment: .top) { Divider() }
                    }
                }
                .background(.bar)
                .offset(x: scrolled.x, y: header)
                .zIndex(2)
                // チャンネルの行 (上に固定)
                HStack(spacing: 0) {
                    ForEach(Array(cols.enumerated()), id: \.offset) { _, col in
                        VStack(spacing: 3) {
                            ChannelLogo(channel: col.channel, height: 22)
                            Text(col.channel.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: columnWidth, height: header)
                    }
                }
                .background(.bar)
                .offset(x: hourColumn, y: scrolled.y)
                .zIndex(3)
                Rectangle().fill(.bar).frame(width: hourColumn, height: header)
                    .offset(x: scrolled.x, y: scrolled.y)
                    .zIndex(4)
            }
            .frame(width: hourColumn + width, height: header + height, alignment: .topLeading)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGPoint.self) { g in
            CGPoint(x: max(0, g.contentOffset.x + g.contentInsets.leading),
                    y: max(0, g.contentOffset.y + g.contentInsets.top))
        } action: { _, new in
            scrolled = new
        }
        .overlay {
            if cols.isEmpty { ContentUnavailableView("チャンネルがありません", systemImage: "calendar") }
        }
    }

    private func y(_ date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(day) / 3600) * hourHeight
    }

    private func programCell(_ p: TimeTableProgram, channel: Channel) -> some View {
        let top = max(0, y(p.program.startTime))
        let bottom = min(24 * hourHeight, y(p.program.endTime))
        let h = max(0, bottom - top)
        let tint = settings.showsTimetableGenreColors ? (p.program.genreMajor?.color ?? .gray) : .gray
        let past = p.program.endTime < .now
        return Button {
            selected = SelectedProgram(program: p, channel: channel)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(p.program.startTime.formatted(.dateTime.minute(.twoDigits)))
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.secondary)
                    if let r = p.reservation {
                        Image(systemName: r.status == "Recording" ? "record.circle.fill" : "record.circle")
                            .font(.caption2)
                            .foregroundStyle(r.recordingAvailability == "Full" ? .red : .orange)
                    }
                }
                Text(p.program.title)
                    .font(.caption.weight(.semibold))
                    .multilineTextAlignment(.leading)
                if h > 90 && !p.program.description.isEmpty {
                    Text(p.program.description)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(6)
            .frame(width: columnWidth - 3, height: max(h - 3, 0), alignment: .topLeading)
            .background(tint.opacity(past ? 0.08 : 0.18), in: .rect(cornerRadius: 8))
            .clipShape(.rect(cornerRadius: 8))
            .opacity(past ? 0.6 : 1)
        }
        .buttonStyle(.plain)
        .offset(y: top - y(p.program.startTime))
        .accessibilityLabel("\(p.program.startTime.hourMinute) \(p.program.title)")
    }
}

// MARK: - 番組の詳細

struct ProgramDetailScreen: View {
    let program: Program
    var channel: Channel?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var reservation: Reservation?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text([channel?.name, "\(program.startTime.monthDayWeekday) \(program.timeRange) (\(Int(program.duration / 60))分)"]
                    .compactMap { $0 }.joined(separator: "・"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(program.title).font(.title2.bold())
                tags
                HStack(spacing: 12) {
                    if model.isEDCB { reserveButton }
                    if program.isOnAir(at: .now), channel != nil {
                        Button { watch() } label: {
                            Label("視聴する", systemImage: "tv").frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(.glass)
                    }
                }
                .controlSize(.large)
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                ProgramDescription(description: program.description, detail: program.detail, genres: [])
            }
            .padding()
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(role: .close) { dismiss() }
            }
        }
        .task { await findReservation() }
    }

    private var tags: some View {
        var items: [String] = Array(program.genres.map(\.middle).prefix(3))
        if program.hasSecondaryAudio { items.append("二か国語") }
        if !program.isFree { items.append("有料") }
        return HStack(spacing: 6) {
            ForEach(items, id: \.self) { t in
                Text(t).font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.fill.tertiary, in: .capsule)
            }
        }
    }

    @ViewBuilder private var reserveButton: some View {
        if let reservation {
            NavigationLink(value: Route.reservation(reservation)) {
                Label(reservation.isRecordingInProgress ? "録画中" : "予約済み", systemImage: "record.circle.fill")
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.glass)
            .tint(.red)
        } else if program.endTime > .now {
            Button { Task { await reserve() } } label: {
                Group {
                    if busy { ProgressView() } else { Label("録画予約", systemImage: "record.circle") }
                }
                .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.glassProminent)
            .disabled(busy)
        }
    }

    private func findReservation() async {
        guard model.isEDCB, let c = model.client else { return }
        reservation = try? await c.reservations().reservations.first { $0.program.id == program.id }
    }

    private func reserve() async {
        guard let c = model.client else { return }
        busy = true
        defer { busy = false }
        do {
            let preset = try? await c.recordSettingsPresets().presets.first?.recordSettings
            try await c.addReservation(programID: program.id, settings: preset ?? RecordSettings())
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
                dismiss()
                model.playing = .live(live)
            }
        }
    }
}

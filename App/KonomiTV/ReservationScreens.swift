import KonomiCore
import SwiftUI

/// 録画予約: 予約一覧・自動予約・予約数ランキング。
struct ReservationsScreen: View {
    @Environment(AppModel.self) private var model
    @SceneStorage("reservations.mode") private var mode = 0
    @State private var addsCondition = false

    var body: some View {
        Group {
            if !model.isEDCB && mode != 2 {
                ContentUnavailableView("録画予約は EDCB バックエンドで使えます", systemImage: "record.circle",
                                       description: Text("サーバーのバックエンドが Mirakurun のときは、予約の一覧と自動予約を使えません。"))
            } else {
                switch mode {
                case 1: ConditionsList()
                case 2: RankingList()
                default: ReservationList()
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("表示", selection: $mode) {
                Text("予約").tag(0)
                Text("自動予約").tag(1)
                Text("ランキング").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .navigationTitle("録画予約")
        .toolbar {
            if model.isEDCB {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("自動予約を追加", systemImage: "plus") { addsCondition = true }
                }
            }
        }
        .accountToolbar()
        .sheet(isPresented: $addsCondition) {
            NavigationStack { ConditionEditor(condition: nil) }
        }
    }
}

struct ReservationList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Loader {
            guard let c = model.client else { throw APIError.invalidServerURL }
            return try await c.reservations().reservations
        } content: { items in
            let groups = Dictionary(grouping: items, by: \.group)
            List {
                ForEach(Reservation.Group.allCases, id: \.self) { g in
                    if let rows = groups[g]?.sorted(by: { $0.program.startTime < $1.program.startTime }), !rows.isEmpty {
                        Section(g.label) {
                            ForEach(rows) { r in
                                NavigationLink(value: Route.reservation(r)) { ReservationRow(reservation: r) }
                            }
                        }
                    }
                }
            }
            .overlay {
                if items.isEmpty { ContentUnavailableView("録画予約はありません", systemImage: "record.circle") }
            }
        }
    }
}

struct ReservationRow: View {
    let reservation: Reservation

    var body: some View {
        let p = reservation.program
        VStack(alignment: .leading, spacing: 3) {
            Text("\(reservation.channel.name)・\(dayLabel(p.startTime)) \(p.timeRange)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(p.title).font(.headline).lineLimit(2)
            switch reservation.group {
            case .recording:
                HStack(spacing: 6) {
                    Image(systemName: "record.circle.fill").foregroundStyle(.red)
                    ProgramProgress(program: p).tint(.red)
                }
                .font(.caption)
            case .shortage:
                Label(reservation.recordingAvailability == .partial ? "一部のみ録画" : "録画できません",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            case .disabled:
                Text("無効").font(.caption).foregroundStyle(.secondary)
            case .upcoming:
                Text("優先度 \(reservation.recordSettings.priority)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func dayLabel(_ d: Date) -> String {
        Calendar.tokyo.isDateInToday(d) ? "今日" : Calendar.tokyo.isDateInTomorrow(d) ? "明日" : d.monthDayWeekday
    }
}

struct ReservationDetailScreen: View {
    @State var reservation: Reservation
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var settings: RecordSettings
    @State private var confirmsDelete = false
    @State private var busy = false
    @State private var error: String?

    init(reservation: Reservation) {
        _reservation = State(initialValue: reservation)
        _settings = State(initialValue: reservation.recordSettings)
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(reservation.channel.name)・\(reservation.program.startTime.monthDayWeekday) \(reservation.program.timeRange)")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(reservation.program.title).font(.title3.bold())
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            RecordSettingsSections(settings: $settings)
            Section {
                LabeledContent("ファイル名", value: reservation.scheduledRecordingFileName)
                LabeledContent("推定サイズ", value: Format.bytes(reservation.estimatedRecordingFileSize))
                if !reservation.comment.isEmpty { LabeledContent("コメント", value: reservation.comment) }
            }
            Section {
                Button("予約を削除", role: .destructive) { confirmsDelete = true }
                    .frame(maxWidth: .infinity)
            } footer: {
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("予約の詳細")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { Task { await save() } }
                    .buttonStyle(.glassProminent)
                    .disabled(settings == reservation.recordSettings || busy)
            }
        }
        .confirmationDialog("この予約を削除しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("予約を削除", role: .destructive) { Task { await delete() } }
        }
    }

    private func save() async {
        guard let c = model.client else { return }
        busy = true
        defer { busy = false }
        do {
            reservation = try await c.updateReservation(reservation.id, settings: settings)
            settings = reservation.recordSettings
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func delete() async {
        guard let c = model.client else { return }
        do {
            try await c.deleteReservation(reservation.id)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// 録画設定の共通フォーム。
struct RecordSettingsSections: View {
    @Binding var settings: RecordSettings

    var body: some View {
        Section {
            Toggle("予約を有効にする", isOn: $settings.isEnabled)
            Stepper(value: $settings.priority, in: 1...5) {
                LabeledContent("優先度", value: "\(settings.priority)")
            }
        }
        Section("録画設定") {
            LabeledContent("録画フォルダ") {
                TextField("既定", text: folderBinding)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            LabeledContent("ファイル名") {
                TextField("既定", text: fileNameBinding)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Toggle("録画マージンを指定", isOn: Binding(
                get: { settings.recordingStartMargin != nil },
                set: {
                    settings.recordingStartMargin = $0 ? 5 : nil
                    settings.recordingEndMargin = $0 ? 10 : nil
                }))
            if settings.recordingStartMargin != nil {
                Stepper("開始マージン \(settings.recordingStartMargin ?? 0) 秒",
                        value: Binding(get: { settings.recordingStartMargin ?? 0 }, set: { settings.recordingStartMargin = $0 }),
                        in: -300...300, step: 5)
                Stepper("終了マージン \(settings.recordingEndMargin ?? 0) 秒",
                        value: Binding(get: { settings.recordingEndMargin ?? 0 }, set: { settings.recordingEndMargin = $0 }),
                        in: -300...300, step: 5)
            }
            Picker("字幕を録画", selection: $settings.captionRecordingMode) {
                ForEach(RecordSettings.OptionalMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("データ放送を録画", selection: $settings.dataBroadcastingRecordingMode) {
                ForEach(RecordSettings.OptionalMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("録画後の動作", selection: $settings.postRecordingMode) {
                ForEach(RecordSettings.PostRecordingMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
        }
        Section("詳細") {
            Toggle("イベントリレーを追従", isOn: $settings.isEventRelayFollowEnabled)
            Toggle("ぴったり録画", isOn: $settings.isExactRecordingEnabled)
            Toggle("ワンセグを別ファイルに出力", isOn: $settings.isOnesegSeparateOutputEnabled)
            Toggle("連続した予約を同じファイルに録画", isOn: $settings.isSequentialRecordingInSingleFileEnabled)
        }
    }

    private var folderBinding: Binding<String> {
        Binding(get: { settings.recordingFolders.first?.recordingFolderPath ?? "" }, set: { v in
            if v.isEmpty { settings.recordingFolders = [] }
            else if settings.recordingFolders.isEmpty {
                settings.recordingFolders = [.init(recordingFolderPath: v)]
            } else { settings.recordingFolders[0].recordingFolderPath = v }
        })
    }

    private var fileNameBinding: Binding<String> {
        Binding(get: { settings.recordingFolders.first?.recordingFileNameTemplate ?? "" }, set: { v in
            guard !settings.recordingFolders.isEmpty else { return }
            settings.recordingFolders[0].recordingFileNameTemplate = v.isEmpty ? nil : v
        })
    }
}

// MARK: - 自動予約

struct ConditionsScreen: View {
    var body: some View {
        ConditionsList().navigationTitle("自動予約")
    }
}

struct ConditionsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Loader {
            guard let c = model.client else { throw APIError.invalidServerURL }
            return try await c.reservationConditions().reservationConditions
        } content: { items in
            List(items) { c in
                NavigationLink(value: Route.condition(c)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(c.programSearchCondition.keyword.isEmpty ? "(キーワードなし)" : c.programSearchCondition.keyword)
                            .font(.headline)
                            .foregroundStyle(c.programSearchCondition.isEnabled ? .primary : .secondary)
                        Text("\(c.reservationCount) 件の予約\(c.programSearchCondition.isEnabled ? "" : "・無効")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .overlay {
                if items.isEmpty { ContentUnavailableView("自動予約の条件はありません", systemImage: "wand.and.stars") }
            }
        }
    }
}

struct ConditionEditor: View {
    let original: ReservationCondition?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var condition: ProgramSearchCondition
    @State private var settings: RecordSettings
    @State private var channels: [Channel] = []
    @State private var preview: [Program]?
    @State private var busy = false
    @State private var error: String?
    @State private var confirmsDelete = false

    init(condition: ReservationCondition?, initial: ProgramSearchCondition? = nil) {
        original = condition
        _condition = State(initialValue: condition?.programSearchCondition ?? initial ?? ProgramSearchCondition())
        _settings = State(initialValue: condition?.recordSettings ?? RecordSettings())
    }

    var body: some View {
        Form {
            SearchConditionSections(condition: $condition, channels: channels)
            Section {
                Button("この条件で番組を検索") { Task { await search() } }
                if let preview {
                    if preview.isEmpty { Text("一致する番組はありません").foregroundStyle(.secondary) }
                    ForEach(preview.prefix(20)) { p in
                        VStack(alignment: .leading) {
                            Text(p.title).font(.subheadline)
                            Text("\(p.startTime.monthDayWeekday) \(p.timeRange)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            RecordSettingsSections(settings: $settings)
            if original != nil {
                Section {
                    Button("条件を削除", role: .destructive) { confirmsDelete = true }.frame(maxWidth: .infinity)
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(original == nil ? "自動予約を追加" : "自動予約の編集")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if original == nil {
                ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { Task { await save() } }
                    .buttonStyle(.glassProminent)
                    .disabled(condition.keyword.isEmpty || busy)
            }
        }
        .confirmationDialog("この条件を削除しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("削除", role: .destructive) {
                Task {
                    if let id = original?.id { try? await model.client?.deleteReservationCondition(id) }
                    dismiss()
                }
            }
        } message: { Text("この条件で入った予約も削除されます。") }
        .task { channels = (try? await model.client?.channels().all.map(\.channel)) ?? [] }
    }

    private func search() async {
        do { preview = try await model.client?.searchPrograms(condition).programs } catch { self.error = error.localizedDescription }
    }

    private func save() async {
        guard let c = model.client else { return }
        busy = true
        defer { busy = false }
        do {
            if let id = original?.id { try await c.updateReservationCondition(id, condition, settings: settings) }
            else { try await c.addReservationCondition(condition, settings: settings) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// 番組検索の条件。自動予約と番組検索で使う。
struct SearchConditionSections: View {
    @Binding var condition: ProgramSearchCondition
    let channels: [Channel]

    var body: some View {
        Section("キーワード") {
            TextField("キーワード", text: $condition.keyword)
            TextField("除外するキーワード", text: $condition.excludeKeyword)
            Toggle("番組名のみ", isOn: $condition.isTitleOnly)
            Toggle("あいまい検索", isOn: $condition.isFuzzySearchEnabled)
            Toggle("正規表現", isOn: $condition.isRegexSearchEnabled)
            Toggle("大文字と小文字を区別", isOn: $condition.isCaseSensitive)
        }
        Section("絞り込み") {
            NavigationLink {
                ChannelRangePicker(channels: channels, selection: $condition.serviceRanges)
            } label: {
                LabeledContent("チャンネル", value: condition.serviceRanges.map { "\($0.count) 局" } ?? "すべて")
            }
            NavigationLink {
                GenreRangePicker(selection: $condition.genreRanges, excludes: $condition.isExcludeGenreRanges)
            } label: {
                LabeledContent("ジャンル", value: condition.genreRanges.map { "\($0.count) 件" } ?? "すべて")
            }
            Picker("放送の種類", selection: $condition.broadcastType) {
                ForEach(ProgramSearchCondition.BroadcastType.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("重複する番組名", selection: $condition.duplicateTitleCheckScope) {
                ForEach(ProgramSearchCondition.DuplicateScope.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if condition.duplicateTitleCheckScope != .none {
                Stepper("確認する期間 \(condition.duplicateTitleCheckPeriodDays) 日",
                        value: $condition.duplicateTitleCheckPeriodDays, in: 1...365)
            }
            Toggle("条件を有効にする", isOn: $condition.isEnabled)
        }
    }
}

struct ChannelRangePicker: View {
    let channels: [Channel]
    @Binding var selection: [ProgramSearchCondition.ServiceRange]?

    var body: some View {
        List {
            Button("すべてのチャンネル") { selection = nil }
            ForEach(ChannelType.allCases) { type in
                let list = channels.filter { $0.type == type }
                if !list.isEmpty {
                    Section(type.label) {
                        ForEach(list) { ch in
                            let r = ProgramSearchCondition.ServiceRange(channel: ch)
                            let on = selection?.contains(r) ?? false
                            Button {
                                var s = selection ?? []
                                if on { s.removeAll { $0 == r } } else { s.append(r) }
                                selection = s.isEmpty ? nil : s
                            } label: {
                                HStack {
                                    Text(ch.name).foregroundStyle(.primary)
                                    Spacer()
                                    if on { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("チャンネル")
    }
}

struct GenreRangePicker: View {
    @Binding var selection: [Genre]?
    @Binding var excludes: Bool

    var body: some View {
        List {
            Toggle("選んだジャンルを除外", isOn: $excludes)
            Button("すべてのジャンル") { selection = nil }
            ForEach(GenreMajor.allCases, id: \.self) { g in
                let genre = Genre(major: g.rawValue, middle: "すべて")
                let on = selection?.contains { $0.major == g.rawValue } ?? false
                Button {
                    var s = selection ?? []
                    if on { s.removeAll { $0.major == g.rawValue } } else { s.append(genre) }
                    selection = s.isEmpty ? nil : s
                } label: {
                    HStack {
                        Circle().fill(g.color).frame(width: 10, height: 10)
                        Text(g.rawValue).foregroundStyle(.primary)
                        Spacer()
                        if on { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                }
            }
        }
        .navigationTitle("ジャンル")
    }
}

// MARK: - 予約数ランキング

struct RankingScreen: View {
    var body: some View { RankingList().navigationTitle("予約数ランキング") }
}

struct RankingList: View {
    @Environment(AppModel.self) private var model
    @State private var type: ChannelType?
    @State private var shown: Program?

    var body: some View {
        Loader(id: type?.rawValue ?? "all") {
            guard let c = model.client else { throw APIError.invalidServerURL }
            async let programs = c.toruRanking(channelType: type)
            async let counts = c.toruCounts()
            return ((try await programs).programs, (try? await counts) ?? [:])
        } content: { result in
            let (programs, counts) = result
            List {
                Section {
                    ForEach(Array(programs.enumerated()), id: \.element.id) { i, p in
                        Button { shown = p } label: {
                            HStack(spacing: 12) {
                                Text("\(i + 1)")
                                    .font(.title3.bold().monospacedDigit())
                                    .foregroundStyle(i < 3 ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                    .frame(width: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.title).font(.headline).lineLimit(2)
                                    Text("\(p.startTime.monthDayWeekday) \(p.timeRange)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let n = counts[p.id]?.count {
                                    Label("\(n)", systemImage: "record.circle").font(.caption.weight(.semibold)).foregroundStyle(.red)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Picker("放送波", selection: $type) {
                        Text("すべて").tag(ChannelType?.none)
                        ForEach([ChannelType.gr, .bs, .cs]) { Text($0.label).tag(ChannelType?.some($0)) }
                    }
                    .pickerStyle(.menu)
                }
            }
            .overlay {
                if programs.isEmpty { ContentUnavailableView("ランキングはまだありません", systemImage: "chart.bar") }
            }
        }
        .sheet(item: $shown) { p in
            NavigationStack { ProgramDetailScreen(program: p) }.presentationDetents([.medium, .large])
        }
    }
}

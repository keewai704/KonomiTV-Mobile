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
        .safeAreaBar(edge: .top, spacing: 0) {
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
                    Button("自動予約を追加", systemImage: "plus") { addsCondition = true }.tint(.primary)
                }
            }
        }
        .accountToolbar()
        .sheet(isPresented: $addsCondition) {
            NavigationStack { ConditionEditor(condition: nil).withRoutes() }
        }
    }
}

struct ReservationList: View {
    @Environment(AppModel.self) private var model
    @AppStorage("reservations.sortsByCount") private var sortsByCount = false
    @State private var version = 0

    var body: some View {
        Loader(id: version) {
            guard let c = model.client else { throw APIError.invalidServerURL }
            async let counts = c.toruCounts()
            return (try await c.reservations().reservations, (try? await counts) ?? [:])
        } content: { items, counts in
            let groups = Dictionary(grouping: items, by: \.group)
            List {
                ForEach(Reservation.Group.allCases, id: \.self) { g in
                    if let rows = groups[g], !rows.isEmpty {
                        Section("\(g.label) (\(rows.count))") {
                            ForEach(sorted(rows, counts)) { r in
                                NavigationLink(value: Route.reservation(r)) { ReservationRow(reservation: r, count: counts[r.program.id]?.count) }
                                    .swipeActions(edge: .trailing) {
                                        if !r.isRecordingInProgress {
                                            Button("削除", systemImage: "trash", role: .destructive) { act { try await $0.deleteReservation(r.id) } }
                                        }
                                    }
                                    .swipeActions(edge: .leading) { if !r.isRecordingInProgress { toggle(r) } }
                                    .contextMenu {
                                        if !r.isRecordingInProgress { toggle(r) }
                                        NavigationLink(value: Route.program(r.program)) { Label("番組の詳細", systemImage: "info.circle") }
                                    }
                            }
                        }
                    }
                }
            }
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView("録画予約はありません", systemImage: "record.circle", description: Text("番組表や番組検索から予約できます。"))
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("並び順", selection: $sortsByCount) {
                        Text("放送時間順").tag(false)
                        Text("予約数順").tag(true)
                    }
                } label: { Label("並び順", systemImage: "arrow.up.arrow.down") }.tint(.primary)
            }
        }
        // 詳細で変更・削除して戻ったときに読み直す
        .onAppear { version += 1 }
    }

    private func sorted(_ rows: [Reservation], _ counts: [String: ToruCount]) -> [Reservation] {
        let byTime = rows.sorted { $0.program.startTime < $1.program.startTime }
        return sortsByCount ? byTime.sorted { counts[$0.program.id]?.count ?? 0 > counts[$1.program.id]?.count ?? 0 } : byTime
    }

    private func toggle(_ r: Reservation) -> some View {
        Button(r.recordSettings.isEnabled ? "無効にする" : "有効にする", systemImage: r.recordSettings.isEnabled ? "pause.circle" : "play.circle") {
            var s = r.recordSettings
            s.isEnabled.toggle()
            act { [s] in _ = try await $0.updateReservation(r.id, settings: s) }
        }
        .tint(.blue)
    }

    private func act(_ f: @escaping (APIClient) async throws -> Void) {
        guard let c = model.client else { return }
        Task {
            do { try await f(c) } catch { model.show(error.localizedDescription) }
            version += 1
        }
    }
}

struct ReservationRow: View {
    let reservation: Reservation
    var count: Int?

    var body: some View {
        let p = reservation.program
        HStack(alignment: .top, spacing: 12) {
            ChannelLogo(channel: reservation.channel, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(reservation.channel.name)・\(dayLabel(p.startTime)) \(p.timeRange)").font(.caption).foregroundStyle(.secondary)
                Text(p.title.withoutProgramMarks).font(.headline).lineLimit(2)
                HStack(spacing: 10) {
                    switch reservation.group {
                    case .recording:
                        Image(systemName: "record.circle.fill").foregroundStyle(.red)
                        ProgramProgress(program: p).tint(.red)
                    case .shortage:
                        Label(reservation.recordingAvailability == .partial ? "一部のみ録画" : "録画できません",
                              systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    case .disabled: Text("無効")
                    case .upcoming: Text("優先度 \(reservation.recordSettings.priority)")
                    }
                    if let count { Label("\(count)", systemImage: "person.2.fill").labelStyle(CountLabelStyle()).accessibilityLabel("予約数 \(count)") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func dayLabel(_ d: Date) -> String {
        let today = TimetableScreen.broadcastDay(of: .now), day = TimetableScreen.broadcastDay(of: d)
        return day == today ? "今日" : day == today.addingTimeInterval(86400) ? "明日" : d.monthDayWeekday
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
    @State private var presets: RecordSettingsPresets?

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
                    Text(reservation.program.title.withoutProgramMarks).font(.title3.bold())
                }
                .listRowBackground(Color.clear)
                // 行の角の丸みで文字の端が欠けないよう、左右を空ける
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            }
            Section {
                NavigationLink(value: Route.program(reservation.program)) { Label("番組の詳細", systemImage: "info.circle") }
            }
            if reservation.isRecordingInProgress {
                Section { Label("録画中は録画設定を変えられません。", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            RecordSettingsSections(settings: $settings, presets: presets).disabled(reservation.isRecordingInProgress)
            Section {
                LabeledContent("ファイル名", value: reservation.scheduledRecordingFileName)
                LabeledContent("推定サイズ", value: Format.bytes(reservation.estimatedRecordingFileSize))
                if !reservation.comment.isEmpty { LabeledContent("コメント", value: reservation.comment) }
            }
            Section {
                Button(reservation.isRecordingInProgress ? "録画を停止" : "予約を削除", role: .destructive) { confirmsDelete = true }
                    .confirmationDialog(reservation.isRecordingInProgress ? "録画を停止しますか？" : "この予約を削除しますか？",
                                        isPresented: $confirmsDelete, titleVisibility: .visible) {
                        Button(reservation.isRecordingInProgress ? "録画を停止" : "予約を削除", role: .destructive) { Task { await delete() } }
                    } message: {
                        if reservation.isRecordingInProgress { Text("ここまでの録画ファイルは残りますが、残りの期間の録画は中断されます。") }
                    }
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
        .task { presets = try? await model.client?.recordSettingsPresets() }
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
    var presets: RecordSettingsPresets?

    var body: some View {
        let defaults = presets?.globalDefaults
        if let list = presets?.presets, list.count > 1 {
            Section {
                Menu("プリセットから読み込む…") {
                    ForEach(list) { p in Button(p.name) { settings = p.recordSettings } }
                }
            } footer: { Text("EDCB の録画設定プリセットの値を入れます。プリセットの追加や変更は EpgTimer で行います。") }
        }
        Section {
            Toggle("予約を有効にする", isOn: $settings.isEnabled)
            Stepper(value: $settings.priority, in: 1...5) { LabeledContent("優先度", value: "\(settings.priority)") }
        } footer: {
            Text("放送時間が重なってチューナーが足りないときは、優先度の高い予約から録画します。")
        }
        Section {
            field("フォルダ", folderBinding)
            field("ファイル名", fileNameBinding)
        } header: { Text("保存先") } footer: {
            Text("空欄なら EDCB の既定の設定を使います。ファイル名には $Title$ などのマクロを使えます。")
        }
        Section("録画する時間") {
            Toggle(isOn: Binding(get: { settings.recordingStartMargin == nil }, set: {
                settings.recordingStartMargin = $0 ? nil : defaults?.recordingStartMargin ?? 5
                settings.recordingEndMargin = $0 ? nil : defaults?.recordingEndMargin ?? 2
            })) {
                Text("既定のマージンを使う")
                if let d = defaults { Text("開始 \(d.recordingStartMargin) 秒前 / 終了 \(d.recordingEndMargin) 秒後") }
            }
            if settings.recordingStartMargin != nil {
                Stepper("番組開始の \(settings.recordingStartMargin ?? 0) 秒前から",
                        value: Binding(get: { settings.recordingStartMargin ?? 0 }, set: { settings.recordingStartMargin = $0 }), in: -600...600)
                Stepper("番組終了の \(settings.recordingEndMargin ?? 0) 秒後まで",
                        value: Binding(get: { settings.recordingEndMargin ?? 0 }, set: { settings.recordingEndMargin = $0 }), in: -600...600)
            }
            Toggle("イベントリレーを追従", isOn: $settings.isEventRelayFollowEnabled)
            Toggle("ぴったり録画", isOn: $settings.isExactRecordingEnabled)
        }
        Section("録画する内容") {
            Picker("字幕", selection: $settings.captionRecordingMode) {
                ForEach(RecordSettings.OptionalMode.allCases, id: \.self) { Text(label($0, defaults?.captionRecordingMode)).tag($0) }
            }
            Picker("データ放送", selection: $settings.dataBroadcastingRecordingMode) {
                ForEach(RecordSettings.OptionalMode.allCases, id: \.self) { Text(label($0, defaults?.dataBroadcastingRecordingMode)).tag($0) }
            }
            Toggle("ワンセグを別ファイルに出力", isOn: $settings.isOnesegSeparateOutputEnabled)
            Toggle("連続した予約を同じファイルに録画", isOn: $settings.isSequentialRecordingInSingleFileEnabled)
        }
        Section("録画したあと") {
            Picker("動作", selection: $settings.postRecordingMode) {
                ForEach(RecordSettings.PostRecordingMode.allCases, id: \.self) { m in
                    Text(m == .default ? defaults.map { "既定 (\($0.postRecordingMode.label))" } ?? m.label : m.label).tag(m)
                }
            }
            field("実行するスクリプト", Binding(get: { settings.postRecordingBatFilePath ?? "" },
                                             set: { settings.postRecordingBatFilePath = $0.isEmpty ? nil : $0 }), prompt: "なし")
        }
    }

    private func label(_ m: RecordSettings.OptionalMode, _ d: RecordSettings.OptionalMode?) -> String {
        m == .default ? d.map { "既定 (\($0.label))" } ?? m.label : m.label
    }

    private func field(_ title: String, _ text: Binding<String>, prompt: String = "既定") -> some View {
        LabeledContent(title) {
            TextField(prompt, text: text).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
        }
    }

    private var folderBinding: Binding<String> {
        Binding(get: { settings.recordingFolders.first?.recordingFolderPath ?? "" }, set: { v in
            if v.isEmpty, settings.recordingFolders.first?.recordingFileNameTemplate == nil { settings.recordingFolders = [] }
            else if settings.recordingFolders.isEmpty {
                settings.recordingFolders = [.init(recordingFolderPath: v)]
            } else { settings.recordingFolders[0].recordingFolderPath = v }
        })
    }

    private var fileNameBinding: Binding<String> {
        Binding(get: { settings.recordingFolders.first?.recordingFileNameTemplate ?? "" }, set: { v in
            if settings.recordingFolders.isEmpty {
                if !v.isEmpty { settings.recordingFolders = [.init(recordingFolderPath: "", recordingFileNameTemplate: v)] }
            } else if v.isEmpty, settings.recordingFolders[0].recordingFolderPath.isEmpty {
                settings.recordingFolders = []
            } else {
                settings.recordingFolders[0].recordingFileNameTemplate = v.isEmpty ? nil : v
            }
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
    @State private var version = 0

    var body: some View {
        Loader(id: version) {
            guard let c = model.client else { throw APIError.invalidServerURL }
            return try await c.reservationConditions().reservationConditions
        } content: { items in
            List(items) { c in
                NavigationLink(value: Route.condition(c)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(c.programSearchCondition.keyword.isEmpty ? "(キーワードなし)" : c.programSearchCondition.keyword)
                            .font(.headline)
                            .foregroundStyle(c.programSearchCondition.isEnabled ? .primary : .secondary)
                        if !c.programSearchCondition.note.isEmpty { Text(c.programSearchCondition.note).font(.caption) }
                        Text("\(c.reservationCount) 件の予約\(c.programSearchCondition.isEnabled ? "" : "・無効")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .overlay {
                if items.isEmpty { ContentUnavailableView("自動予約の条件はありません", systemImage: "wand.and.stars") }
            }
        }
        .onAppear { version += 1 }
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
    @State private var presets: RecordSettingsPresets?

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
                            Text(p.title.withoutProgramMarks).font(.subheadline)
                            Text("\(p.startTime.monthDayWeekday) \(p.timeRange)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            RecordSettingsSections(settings: $settings, presets: presets)
            if original != nil {
                Section {
                    Button("条件を削除", role: .destructive) { confirmsDelete = true }.frame(maxWidth: .infinity)
                        .confirmationDialog("この条件を削除しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
                            Button("削除", role: .destructive) {
                                Task {
                                    do {
                                        if let id = original?.id { try await model.client?.deleteReservationCondition(id) }
                                        dismiss()
                                    } catch { self.error = error.localizedDescription }
                                }
                            }
                        } message: { Text("この条件で入った予約も削除されます。") }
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
        .task {
            channels = (try? await model.client?.channels().all.map(\.channel)) ?? []
            presets = try? await model.client?.recordSettingsPresets()
            // 新しい条件には EDCB の既定の録画設定を使う
            if original == nil, settings == RecordSettings(), let d = presets?.presets.first(where: { $0.id == 0 }) { settings = d.recordSettings }
        }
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
    /// 自動予約の条件なら true、番組検索なら false。
    var forReservation = true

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
                DateRangePicker(selection: $condition.dateRanges, excludes: $condition.isExcludeDateRanges)
            } label: {
                LabeledContent("曜日と時間帯", value: condition.dateRanges.map { "\($0.count) 件\(condition.isExcludeDateRanges ? "を除外" : "")" } ?? "すべて")
            }
            NavigationLink {
                GenreRangePicker(selection: $condition.genreRanges, excludes: $condition.isExcludeGenreRanges)
            } label: {
                LabeledContent("ジャンル", value: condition.genreRanges.map { "\($0.count) 件\(condition.isExcludeGenreRanges ? "を除外" : "")" } ?? "すべて")
            }
            minutes("最短", $condition.durationRangeMin)
            minutes("最長", $condition.durationRangeMax)
            Picker("放送の種類", selection: $condition.broadcastType) {
                ForEach(ProgramSearchCondition.BroadcastType.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if forReservation {
                Picker("録画済みの番組名を避ける", selection: $condition.duplicateTitleCheckScope) {
                    ForEach(ProgramSearchCondition.DuplicateScope.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            if forReservation, condition.duplicateTitleCheckScope != .none {
                Stepper("確認する期間 \(condition.duplicateTitleCheckPeriodDays) 日",
                        value: $condition.duplicateTitleCheckPeriodDays, in: 1...365)
            }
        }
        if forReservation {
            Section {
                Toggle("条件を有効にする", isOn: $condition.isEnabled)
                TextField("メモ", text: $condition.note)
            }
        }
    }

    /// 番組の長さの下限・上限 (サーバーでは秒)。
    private func minutes(_ title: String, _ value: Binding<Int?>) -> some View {
        LabeledContent("番組の長さ (\(title))") {
            TextField("指定なし", value: Binding(get: { value.wrappedValue.map { $0 / 60 } }, set: { value.wrappedValue = $0.map { max(0, $0) * 60 } }),
                      format: .number)
                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
            if value.wrappedValue != nil { Text("分") }
        }
    }
}

/// 曜日と時間帯の範囲。曜日は 0 が日曜。
struct DateRangePicker: View {
    @Binding var selection: [ProgramSearchCondition.DateRange]?
    @Binding var excludes: Bool
    private static let days = ["日", "月", "火", "水", "木", "金", "土"]

    var body: some View {
        Form {
            Toggle("この時間帯を除外", isOn: $excludes)
            ForEach((selection ?? []).indices, id: \.self) { i in
                Section {
                    row("開始", i, \.startDayOfWeek, \.startHour, \.startMinute)
                    row("終了", i, \.endDayOfWeek, \.endHour, \.endMinute)
                    Button("この時間帯を削除", role: .destructive) {
                        selection?.remove(at: i)
                        if selection?.isEmpty == true { selection = nil }
                    }
                }
            }
            Button("時間帯を追加", systemImage: "plus") {
                selection = (selection ?? []) + [.init(startDayOfWeek: 1, startHour: 19, startMinute: 0, endDayOfWeek: 1, endHour: 23, endMinute: 0)]
            }
            Menu("毎日の時間帯をまとめて追加", systemImage: "calendar.badge.plus") {
                ForEach([("朝 (5:00〜10:00)", 5, 10), ("昼 (10:00〜17:00)", 10, 17), ("夜 (19:00〜23:00)", 19, 23)], id: \.0) { name, from, to in
                    Button(name) {
                        selection = (selection ?? []) + (0..<7).map {
                            .init(startDayOfWeek: $0, startHour: from, startMinute: 0, endDayOfWeek: $0, endHour: to, endMinute: 0)
                        }
                    }
                }
            }
        }
        .navigationTitle("曜日と時間帯")
    }

    private typealias Path = WritableKeyPath<ProgramSearchCondition.DateRange, Int>

    private func row(_ title: String, _ i: Int, _ day: Path, _ hour: Path, _ minute: Path) -> some View {
        LabeledContent(title) {
            picker("\(title)の曜日", i, day, Array(0..<7)) { "\(Self.days[$0])曜" }
            picker("\(title)の時", i, hour, Array(0..<24)) { "\($0) 時" }
            picker("\(title)の分", i, minute, Array(stride(from: 0, to: 60, by: 5)) + [59]) { "\($0) 分" }
        }
    }

    private func picker(_ label: String, _ i: Int, _ path: Path, _ values: [Int], _ text: @escaping (Int) -> String) -> some View {
        let binding = Binding(get: { selection.flatMap { $0.indices.contains(i) ? $0[i][keyPath: path] : nil } ?? 0 },
                              set: { selection?[i][keyPath: path] = $0 })
        return Picker(label, selection: binding) {
            ForEach(Array(Set(values + [binding.wrappedValue])).sorted(), id: \.self) { Text(text($0)).tag($0) }
        }
        .labelsHidden()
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
            ForEach(GenreTable.all, id: \.major) { g in
                let whole = Genre(major: g.major, middle: "すべて")
                DisclosureGroup {
                    ForEach(g.middles, id: \.self) { m in
                        row(m, on: contains(whole) || contains(Genre(major: g.major, middle: m))) { toggle(m, in: g) }
                    }
                } label: {
                    row(g.major, on: contains(whole), partial: selection?.contains { $0.major == g.major } == true) {
                        let had = contains(whole)
                        set((selection ?? []).filter { $0.major != g.major } + (had ? [] : [whole]))
                    }
                }
            }
        }
        .navigationTitle("ジャンル")
    }

    private func contains(_ g: Genre) -> Bool { selection?.contains(g) ?? false }
    private func set(_ s: [Genre]) { selection = s.isEmpty ? nil : s }

    private func toggle(_ middle: String, in g: (major: String, middles: [String])) {
        let genre = Genre(major: g.major, middle: middle), whole = Genre(major: g.major, middle: "すべて")
        var s = selection ?? []
        if s.contains(whole) {
            // 大分類を選んでいたら、残りの中分類に開いてから外す
            s.removeAll { $0 == whole }
            s += g.middles.filter { $0 != middle }.map { Genre(major: g.major, middle: $0) }
        } else if s.contains(genre) { s.removeAll { $0 == genre } } else { s.append(genre) }
        set(s)
    }

    private func row(_ title: String, on: Bool, partial: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                if on || partial { Image(systemName: on ? "checkmark" : "minus").foregroundStyle(.tint) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - 予約数ランキング

struct RankingScreen: View {
    var body: some View { RankingList().navigationTitle("予約数ランキング") }
}

struct RankingList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    /// 放送波かジャンルのどちらか一方で絞り込む。
    @State private var filter = "All"
    @State private var programs: [Program] = []
    @State private var total = 0
    @State private var page = 0
    @State private var counts: [String: ToruCount] = [:]
    @State private var channels: [String: Channel] = [:]
    @State private var reserved: Set<String> = []
    @State private var loading = true
    @State private var error: String?
    @State private var shown: Program?

    var body: some View {
        List {
            ForEach(Array(programs.enumerated()), id: \.offset) { i, p in
                Button { shown = p } label: { row(i, p) }
                    .buttonStyle(.plain)
                    .onAppear { if i == programs.count - 1, programs.count < total { Task { await load(page + 1) } } }
            }
        }
        .listStyle(.plain)
        .overlay {
            if programs.isEmpty {
                if loading { ProgressView().controlSize(.large) }
                else if let error { ContentUnavailableView("読み込めませんでした", systemImage: "exclamationmark.triangle", description: Text(error)) }
                else { ContentUnavailableView("ランキングはまだありません", systemImage: "trophy") }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("絞り込み", selection: $filter) {
                        Text("総合").tag("All")
                        Section("放送波") { ForEach([ChannelType.gr, .bs, .cs]) { Text($0.label).tag($0.rawValue) } }
                        Section("ジャンル") { ForEach(Self.genres, id: \.value) { Text($0.title).tag($0.value) } }
                    }
                } label: { Label("絞り込み", systemImage: "line.3.horizontal.decrease") }.tint(filter == "All" ? Color.primary : .accentColor)
            }
        }
        .refreshable { await load(1) }
        .task(id: filter) { programs = []; await load(1) }
        .task {
            channels = Dictionary(((try? await model.client?.channels().all) ?? []).map { ($0.id, $0.channel) }, uniquingKeysWith: { a, _ in a })
        }
        .sheet(item: $shown, onDismiss: { Task { await loadReserved() } }) { p in
            NavigationStack { ProgramDetailScreen(program: p, channel: channels[p.channelID]).withRoutes() }.presentationDetents([.medium, .large])
        }
    }

    private func row(_ i: Int, _ p: Program) -> some View {
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text("\(i + 1)")
                .font(.title3.bold().monospacedDigit())
                .foregroundStyle(i < 3 ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(minWidth: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.title.withoutProgramMarks).font(.headline).lineLimit(large ? 4 : 2)
                Text([channels[p.channelID]?.name, "\(p.startTime.monthDayWeekday) \(p.timeRange)"].compactMap { $0 }.joined(separator: "・"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !large { Spacer(minLength: 0) }
            VStack(alignment: large ? .leading : .trailing, spacing: 4) {
                if let n = counts[p.id]?.count { Text("\(Format.count(n)) 予約").font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(.red) }
                if reserved.contains(p.id) { Label("予約済み", systemImage: "record.circle.fill").font(.caption2).foregroundStyle(.red) }
            }
        }
        .contentShape(.rect)
    }

    private func load(_ n: Int) async {
        guard let c = model.client, !loading || n == 1 else { return }
        loading = true
        defer { loading = false }
        let type = ChannelType(rawValue: filter)
        do {
            let r = try await c.toruRanking(channelType: type, genre: type == nil && filter != "All" ? filter : nil, page: n)
            programs = n == 1 ? r.programs : programs + r.programs.filter { p in !programs.contains { $0.id == p.id } }
            total = r.total
            page = n
            error = nil
            if n == 1 {
                counts = (try? await c.toruCounts()) ?? counts
                await loadReserved()
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func loadReserved() async {
        guard model.isEDCB, let r = try? await model.client?.reservations().reservations else { return }
        reserved = Set(r.map(\.program.id))
    }

    private static let genres: [(title: String, value: String)] = [
        ("アニメ", "アニメ・特撮"), ("バラエティ", "バラエティ"), ("ドラマ", "ドラマ"), ("ドキュメンタリー", "ドキュメンタリー・教養"),
        ("スポーツ", "スポーツ"), ("音楽", "音楽"), ("映画", "映画"),
    ]
}

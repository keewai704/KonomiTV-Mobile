import KonomiCore
import SwiftUI

// MARK: - サーバー設定

/// サーバー設定。JSON のまま持ち、このアプリが知らない項目は触らずに送り返す。
struct ServerSettingsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var root: JSONValue?
    @State private var original: JSONValue?
    @State private var error: String?
    @State private var asksRestart = false
    @State private var busy = false

    private static let encoders = ["FFmpeg", "QSVEncC", "NVEncC", "VCEEncC", "rkmppenc"]
    private static let regions = ["札幌", "函館", "旭川", "帯広", "釧路", "北見", "室蘭"].map { "北海道（\($0)）" } + [
        "青森県", "岩手県", "宮城県", "秋田県", "山形県", "福島県", "茨城県", "栃木県", "群馬県", "埼玉県", "千葉県", "東京都", "神奈川県",
        "新潟県", "富山県", "石川県", "福井県", "山梨県", "長野県", "岐阜県", "静岡県", "愛知県", "三重県", "滋賀県", "京都府", "大阪府",
        "兵庫県", "奈良県", "和歌山県", "鳥取県", "島根県", "岡山県", "広島県", "山口県", "徳島県", "香川県", "愛媛県", "高知県", "福岡県",
        "佐賀県", "長崎県", "熊本県", "大分県", "宮崎県", "鹿児島県", "沖縄県",
    ]

    var body: some View {
        Group {
            if root != nil { form } else if let error {
                ContentUnavailableView("読み込めませんでした", systemImage: "exclamationmark.triangle", description: Text(error))
            } else { ProgressView().controlSize(.large) }
        }
        .navigationTitle("サーバー設定")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { Task { await save() } }
                    .buttonStyle(.glassProminent)
                    .disabled(root == original || busy)
            }
        }
        .confirmationDialog("設定を保存しました。サーバーを再起動しますか？", isPresented: $asksRestart, titleVisibility: .visible) {
            Button("いま再起動する", role: .destructive) {
                Task { do { try await model.client?.restartServer() } catch { self.error = error.localizedDescription } }
            }
            Button("あとで", role: .cancel) {}
        } message: { Text("設定は、再起動すると反映されます。再起動すると、視聴中のすべての映像が止まります。") }
        .task {
            guard root == nil else { return }
            do {
                root = try await model.client?.serverSettings()
                original = root
            } catch { self.error = error.localizedDescription }
        }
    }

    private var form: some View {
        let mirakurun = string("general", "backend").wrappedValue == "Mirakurun"
        return Form {
            if let error { Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) } }
            Section {
                Picker("バックエンド", selection: string("general", "backend")) { ForEach(["EDCB", "Mirakurun"], id: \.self) { Text($0) } }
                text("EDCB (EpgTimerNW) の URL", "general", "edcb_url", prompt: "tcp://127.0.0.1:4510/")
                text("Mirakurun / mirakc の URL", "general", "mirakurun_url", prompt: "http://127.0.0.1:40772/")
                Picker("エンコーダー", selection: string("general", "encoder")) { ForEach(Self.encoders, id: \.self) { Text($0) } }
                minutes("番組情報の更新間隔", "general", "program_update_interval")
                Toggle("デバッグモード", isOn: bool("general", "debug"))
                Toggle("エンコーダーのログを保存", isOn: bool("general", "debug_encoder"))
            } header: { Text("全般") } footer: { if mirakurun { Text("Mirakurun のときは、録画予約を使えません。") } }
            Section {
                number("ポート", "server", "port", 1...65535)
                text("HTTPS 証明書のパス", "server", "custom_https_certificate", optional: true, prompt: "未設定")
                text("HTTPS 秘密鍵のパス", "server", "custom_https_private_key", optional: true, prompt: "未設定")
            } header: { Text("サーバー") } footer: { Text("証明書を設定すると、local.konomi.tv の URL では接続できなくなります。通常は空欄のままにしてください。") }
            Section {
                Toggle(isOn: bool("general", "always_receive_tv_from_mirakurun")) {
                    Text("常に Mirakurun / mirakc から受信")
                    Text("EDCB より選局が速くなります。両方に接続できる必要があります。")
                }
                .disabled(mirakurun)
                Picker("優先するエリア (地デジ)", selection: optionalString("tv", "preferred_terrestrial_region")) {
                    Text("未設定").tag(String?.none)
                    ForEach(Self.regions, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                .pickerStyle(.navigationLink)
                Stepper(value: double("tv", "max_alive_time"), in: 0...60) {
                    LabeledContent("視聴後にエンコードを続ける時間", value: "\(Int(double("tv", "max_alive_time").wrappedValue)) 秒")
                }
            } header: { Text("テレビ") } footer: { Text("続ける時間を短くしすぎると、通信が一瞬切れただけで選局からやり直しになります。") }
            paths("録画の保存先フォルダー", "video", "recorded_folders", "サーバーから見た絶対パスです。中の録画ファイルを自動で見つけます。")
            paths("スキャンから除外するフォルダー", "video", "exclude_scan_paths", "一時フォルダーなどを、録画の一覧に出さないようにします。")
            Section {
                minutes("録画フォルダーの確認間隔", "video", "recorded_folders_polling_interval")
            } footer: { Text("NFS や SMB など、ネットワーク上の録画フォルダーだけを、この間隔で確認します。") }
            paths("キャプチャの保存先フォルダー", "capture", "upload_folders", "上から順に使い、いっぱいになったら次のフォルダーに保存します。")
        }
    }

    // MARK: 項目

    private func value(_ section: String, _ field: String) -> JSONValue { root?[section]?[field] ?? .null }

    private func set(_ section: String, _ field: String, _ v: JSONValue) {
        guard var s = root?[section] else { return }
        s[field] = v
        root?[section] = s
    }

    private func optionalString(_ s: String, _ f: String) -> Binding<String?> {
        Binding(get: { if case .string(let v) = value(s, f) { v } else { nil } }, set: { set(s, f, $0.map { .string($0) } ?? .null) })
    }

    private func string(_ s: String, _ f: String) -> Binding<String> {
        let b = optionalString(s, f)
        return Binding(get: { b.wrappedValue ?? "" }, set: { b.wrappedValue = $0 })
    }

    private func bool(_ s: String, _ f: String) -> Binding<Bool> {
        Binding(get: { value(s, f) == .bool(true) }, set: { set(s, f, .bool($0)) })
    }

    private func double(_ s: String, _ f: String) -> Binding<Double> {
        Binding(get: { value(s, f).number ?? 0 }, set: { set(s, f, .number($0)) })
    }

    private func text(_ title: String, _ s: String, _ f: String, optional: Bool = false, prompt: String) -> some View {
        let b = optionalString(s, f)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline)
            TextField(prompt, text: Binding(get: { b.wrappedValue ?? "" }, set: { b.wrappedValue = optional && $0.isEmpty ? nil : $0 }))
                .font(.callout.monospaced()).foregroundStyle(.secondary)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityLabel(title)
        }
    }

    private func number(_ title: String, _ s: String, _ f: String, _ range: ClosedRange<Double>) -> some View {
        let b = double(s, f)
        return LabeledContent(title) {
            TextField(title, value: Binding(get: { b.wrappedValue }, set: { b.wrappedValue = min(max($0.rounded(), range.lowerBound), range.upperBound) }),
                      format: .number.grouping(.never))
                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
        }
    }

    private func minutes(_ title: String, _ s: String, _ f: String) -> some View {
        Stepper(value: double(s, f), in: 0.5...60, step: 0.5) {
            LabeledContent(title, value: "\(double(s, f).wrappedValue.formatted()) 分")
        }
    }

    private func paths(_ title: String, _ s: String, _ f: String, _ note: String) -> some View {
        let list: [String] = if case .array(let a) = value(s, f) { a.map { if case .string(let v) = $0 { v } else { "" } } } else { [] }
        func write(_ l: [String]) { set(s, f, .array(l.map { .string($0) })) }
        return Section {
            ForEach(list.indices, id: \.self) { i in
                HStack {
                    TextField("/mnt/record", text: Binding(get: { list.indices.contains(i) ? list[i] : "" }, set: { v in
                        var l = list
                        guard l.indices.contains(i) else { return }
                        l[i] = v
                        write(l)
                    }))
                    .font(.callout.monospaced()).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("削除", systemImage: "minus.circle.fill", role: .destructive) { var l = list; l.remove(at: i); write(l) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.red)
                }
            }
            Button("フォルダーを追加", systemImage: "plus") { write(list + [""]) }
        } header: { Text(title) } footer: { Text(note) }
    }

    private func save() async {
        guard var v = root, let c = model.client else { return }
        // 空のまま残した行は送らない
        for (s, f) in [("video", "recorded_folders"), ("video", "exclude_scan_paths"), ("capture", "upload_folders")] {
            guard var section = v[s], case .array(let a) = section[f] else { continue }
            section[f] = .array(a.filter { $0 != .string("") })
            v[s] = section
        }
        busy = true
        defer { busy = false }
        do {
            try await c.putServerSettings(v)
            root = v
            original = v
            error = nil
            asksRestart = true
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - ユーザー

struct UsersScreen: View {
    @Environment(AppModel.self) private var model
    @State private var reload = 0
    @State private var error: String?
    @State private var deleted: User?

    var body: some View {
        Loader(id: reload) {
            guard let c = model.client else { throw APIError.invalidServerURL }
            return try await c.users()
        } content: { users in
            List(users) { u in
                HStack {
                    VStack(alignment: .leading) {
                        Text(u.name).font(.headline)
                        Text(u.isAdmin ? "管理者" : "一般ユーザー").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if u.id != model.user?.id {
                        Menu {
                            Button(u.isAdmin ? "一般ユーザーにする" : "管理者にする") {
                                act { try await $0.setAdmin(u.name, !u.isAdmin) }
                            }
                            Button("削除…", role: .destructive) { deleted = u }
                        } label: { Label("操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                    }
                }
            }
        }
        .navigationTitle("ユーザー管理")
        .confirmationDialog("「\(deleted?.name ?? "")」を削除しますか？", isPresented: Binding(get: { deleted != nil }, set: { if !$0 { deleted = nil } }),
                            titleVisibility: .visible, presenting: deleted) { u in
            Button("アカウントを削除", role: .destructive) { act { try await $0.deleteUser(u.name) } }
        } message: { _ in Text("このユーザーの設定や連携もサーバーから削除されます。元に戻せません。") }
        .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {}
    }

    private func act(_ f: @escaping @Sendable (APIClient) async throws -> Void) {
        guard let c = model.client else { return }
        Task {
            do { try await f(c); reload += 1 } catch { self.error = error.localizedDescription }
        }
    }
}

struct ServerLogScreen: View {
    @Environment(AppModel.self) private var model
    @State private var type = "server"
    @State private var lines: [String] = []
    @State private var error: String?

    var body: some View {
        ScrollViewReader { proxy in
            List(lines.indices, id: \.self) { i in
                Text(lines[i]).font(.caption2.monospaced()).textSelection(.enabled).id(i)
                    .foregroundStyle(lines[i].contains("ERROR") ? .red : lines[i].contains("WARNING") ? .orange : .primary)
            }
            .listStyle(.plain)
            .onChange(of: lines.count) { _, n in if n > 0 { proxy.scrollTo(n - 1, anchor: .bottom) } }
        }
        .overlay { if let error, lines.isEmpty { ContentUnavailableView("読み込めませんでした", systemImage: "doc.text", description: Text(error)) } }
        .navigationTitle("サーバーログ")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("種類", selection: $type) {
                    Text("サーバー").tag("server")
                    Text("アクセス").tag("access")
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
            }
        }
        .task(id: type) {
            lines = []
            guard let c = model.client else { return }
            do {
                for try await e in URLSession.shared.serverSentEvents(for: c.request("GET", "/maintenance/logs/\(type)")) {
                    let data = Data(e.data.utf8)
                    if e.event == "initial_log_update", let all = try? JSONDecoder().decode([String].self, from: data) {
                        lines = Array(all.suffix(2000))
                    } else if let line = try? JSONDecoder().decode(String.self, from: data) {
                        lines.append(line)
                        if lines.count > 4000 { lines.removeFirst(1000) }
                    }
                }
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct MaintenanceScreen: View {
    @Environment(AppModel.self) private var model
    @State private var status: [MaintenanceTask: MaintenanceTaskStatus] = [:]
    @State private var confirm: Confirm?

    private enum Confirm: Identifiable {
        case task(MaintenanceTask), restart, shutdown
        var id: String { title }
        var title: String {
            switch self {
            case .task(let t): "\(t.label)しますか？"
            case .restart: "サーバーを再起動しますか？"
            case .shutdown: "サーバーを停止しますか？"
            }
        }
        var message: String {
            switch self {
            case .task(.databaseVacuum): "終わるまで KonomiTV に接続できなくなります。録画やキャプチャが多いと、数分以上かかります。"
            case .task: "ファイルが多いと、終わるまで数時間から数日かかることがあります。"
            case .restart: "視聴中のすべての映像が止まります。"
            case .shutdown: "もう一度サーバーを起動するまで、KonomiTV に接続できなくなります。Linux では PM2 や Docker が自動で起動し直すことがあります。"
            }
        }
    }

    var body: some View {
        Form {
            Section {
                ForEach(MaintenanceTask.allCases) { t in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.label)
                                Text(t.note).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("実行") { confirm = .task(t) }
                                .buttonStyle(.bordered)
                                .disabled(status[t]?.isRunning == true)
                        }
                        if let s = status[t], s.isRunning {
                            if s.totalCount > 0 {
                                ProgressView(value: s.fraction) {
                                    Text("\(s.processedCount) / \(s.totalCount)").font(.caption).foregroundStyle(.secondary)
                                }
                            } else { ProgressView().frame(maxWidth: .infinity) }
                        }
                    }
                }
            }
            Section {
                Button("チャンネル・番組情報を更新") { run { try await $0.updateDatabase() } }
            } footer: { Text("チャンネルや番組情報、連携したアカウントの情報を、いますぐ取り直します。") }
            Section {
                Button("サーバーを再起動…") { confirm = .restart }
                Button("サーバーを停止…", role: .destructive) { confirm = .shutdown }
            }
        }
        .navigationTitle("メンテナンス")
        .confirmationDialog(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible, presenting: confirm) { c in
            switch c {
            case .task(let t): Button("実行") { run { try await $0.runMaintenance(t) } }
            case .restart: Button("再起動", role: .destructive) { run { try await $0.restartServer() } }
            case .shutdown: Button("停止", role: .destructive) { run { try await $0.shutdownServer() } }
            }
        } message: { Text($0.message) }
        .task {
            while !Task.isCancelled {
                for t in MaintenanceTask.allCases {
                    if let s = try? await model.client?.maintenanceStatus(t) { status[t] = s }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func run(_ f: @escaping (APIClient) async throws -> Void) {
        guard let c = model.client else { return }
        Task {
            do { try await f(c); model.show("実行しました。") } catch { model.show(error.localizedDescription) }
        }
    }
}

private extension MaintenanceTask {
    var note: String {
        switch self {
        case .batchScan: "録画が一覧に出てこないときに実行します。"
        case .backgroundAnalysis: "途中で止まった解析やサムネイルの作成を再開します。"
        case .captureScan: "キャプチャが一覧に出てこないときに実行します。"
        case .databaseVacuum: "検索や一覧の表示が遅いときに実行します。"
        }
    }
}

import AuthenticationServices
import KonomiCore
import PhotosUI
import SwiftUI

/// 右上のアバターから開くアカウントと設定。
struct AccountSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var logsIn = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let user = model.user {
                        NavigationLink { AccountInfoScreen() } label: {
                            HStack(spacing: 12) {
                                UserAvatar(size: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(user.name).font(.headline)
                                    Text(user.isAdmin ? "管理者" : "一般ユーザー").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        Button { logsIn = true } label: {
                            HStack(spacing: 12) {
                                UserAvatar(size: 44)
                                Text("ログイン").font(.headline)
                            }
                        }
                    }
                    NavigationLink { ServerInfoScreen() } label: {
                        LabeledContent("サーバー", value: model.serverURL?.host() ?? "")
                    }
                }
                Section {
                    row("全般", "gearshape.fill", .gray) { GeneralSettingsScreen() }
                    row("画質", "sparkles.tv.fill", .orange) { QualitySettingsScreen() }
                    row("字幕", "captions.bubble.fill", .green) { CaptionSettingsScreen() }
                    row("データ放送", "antenna.radiowaves.left.and.right", .blue) { DataBroadcastingSettingsScreen() }
                    row("キャプチャ", "camera.fill", .indigo) { CaptureSettingsScreen() }
                }
                Section("連携") {
                    row("ニコニコ実況", "bubble.left.and.bubble.right.fill", .pink) { JikkyoSettingsScreen() }
                    row("Twitter / Bluesky", "at", .black) { SocialSettingsScreen() }
                }
                if model.isAdmin {
                    Section("サーバー管理") {
                        row("サーバー設定", "server.rack", .gray) { ServerSettingsScreen() }
                        row("ユーザー管理", "person.2.fill", .teal) { UsersScreen() }
                        row("サーバーログ", "doc.text.fill", .gray) { ServerLogScreen() }
                        row("メンテナンス", "wrench.and.screwdriver.fill", .brown) { MaintenanceScreen() }
                    }
                }
                Section {
                    row("このアプリについて", "info.circle.fill", .blue) { AboutScreen() }
                }
            }
            .navigationTitle("アカウント")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完了", systemImage: "checkmark") { dismiss() } }
            }
            .sheet(isPresented: $logsIn) { LoginScreen() }
        }
    }

    private func row<D: View>(_ title: String, _ icon: String, _ color: Color, @ViewBuilder _ dest: @escaping () -> D) -> some View {
        NavigationLink(destination: dest) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(color.gradient, in: .rect(cornerRadius: 7))
            }
        }
    }
}

// MARK: - アカウント

struct AccountInfoScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var password = ""
    @State private var photo: PhotosPickerItem?
    @State private var confirmsDelete = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                HStack {
                    Spacer()
                    PhotosPicker(selection: $photo, matching: .images) {
                        UserAvatar(size: 88)
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "camera.fill").font(.caption)
                                    .padding(6).glassEffect(.regular, in: .circle)
                            }
                    }
                    .accessibilityLabel("アイコンを変更")
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }
            Section {
                LabeledContent("ユーザー名") {
                    TextField("ユーザー名", text: $name).multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                LabeledContent("新しいパスワード") {
                    SecureField("変更しない", text: $password).multilineTextAlignment(.trailing).textContentType(.newPassword)
                }
                Button("保存") { Task { await save() } }
                    .disabled((name.isEmpty || name == model.user?.name) && password.isEmpty)
            } footer: {
                if let message { Text(message) }
            }
            Section {
                Button("ログアウト") { model.logout(); dismiss() }
                Button("アカウントを削除", role: .destructive) { confirmsDelete = true }
            }
        }
        .navigationTitle("アカウント情報")
        .onAppear { name = model.user?.name ?? "" }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data),
                      let jpeg = img.preparingThumbnail(of: CGSize(width: 400, height: 400))?.jpegData(compressionQuality: 0.85)
                else { return }
                do {
                    try await model.client?.uploadIcon(jpeg)
                    if let u = model.client?.iconURL() { await ImageLoader.shared.remove(u) }
                    await model.reloadUser()
                } catch { message = error.localizedDescription }
            }
        }
        .confirmationDialog("アカウントを削除しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("削除", role: .destructive) {
                Task {
                    try? await model.client?.deleteMe()
                    model.logout()
                    dismiss()
                }
            }
        } message: { Text("設定やマイリストもサーバーから削除されます。") }
    }

    private func save() async {
        do {
            try await model.client?.updateMe(username: name == model.user?.name ? nil : name,
                                             password: password.isEmpty ? nil : password)
            password = ""
            await model.reloadUser()
            message = "保存しました。"
        } catch { message = error.localizedDescription }
    }
}

struct ServerInfoScreen: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsForget = false

    var body: some View {
        Form {
            Section {
                LabeledContent("URL") { Text(model.serverURL?.absoluteString ?? "").textSelection(.enabled) }
                if let v = model.version {
                    LabeledContent("バージョン", value: v.version)
                    if let l = v.latestVersion, l != v.version { LabeledContent("最新バージョン", value: l) }
                    LabeledContent("バックエンド", value: v.backend)
                    LabeledContent("エンコーダー", value: v.encoder)
                    LabeledContent("動作環境", value: v.environment)
                }
                if let e = model.connectionError { Text(e).foregroundStyle(.red) }
            }
            Section {
                Button("別のサーバーに接続", role: .destructive) { confirmsForget = true }
            }
        }
        .navigationTitle("サーバー")
        .confirmationDialog("このサーバーから切断しますか？", isPresented: $confirmsForget, titleVisibility: .visible) {
            Button("切断", role: .destructive) { model.forgetServer() }
        }
    }
}

// MARK: - 端末の設定

struct GeneralSettingsScreen: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                Toggle("設定をサーバーと同期", isOn: $s.syncsSettings)
            } footer: {
                Text("ピン留めしたチャンネル、マイリスト、視聴履歴、コメントのミュート設定を、ログイン中のアカウントで同期します。")
            }
            Section("再生") {
                Toggle("続きから再生", isOn: $s.resumesPlayback)
                Toggle("次の回を自動で再生", isOn: $s.autoplayNext)
            }
            Section("番組表") {
                Toggle("ジャンルで色分け", isOn: $s.showsTimetableGenreColors)
            }
        }
        .navigationTitle("全般")
    }
}

struct QualitySettingsScreen: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var s = settings
        Form {
            Section("テレビ") {
                Picker("Wi-Fi", selection: $s.liveQualityWiFi) { ForEach(LiveQuality.allCases) { Text($0.label).tag($0) } }
                Picker("モバイル回線", selection: $s.liveQualityCellular) { ForEach(LiveQuality.allCases) { Text($0.label).tag($0) } }
            }
            Section("ビデオ") {
                Picker("Wi-Fi", selection: $s.videoQualityWiFi) { ForEach(VideoQuality.allCases) { Text($0.label).tag($0) } }
                Picker("モバイル回線", selection: $s.videoQualityCellular) { ForEach(VideoQuality.allCases) { Text($0.label).tag($0) } }
            }
            Section {
                Toggle("HEVC で受信", isOn: $s.preferHEVC)
            } footer: {
                Text("同じ画質でも通信量が少なくなります。サーバーのエンコーダーが HEVC に対応している必要があります。")
            }
        }
        .navigationTitle("画質")
    }
}

struct CaptionSettingsScreen: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var s = settings
        Form {
            Toggle("字幕を表示", isOn: $s.showsCaptions)
            Toggle("丸ゴシックで表示", isOn: $s.captionFontRounded)
            Toggle("字幕に背景を付ける", isOn: $s.captionBackground)
        }
        .navigationTitle("字幕")
    }
}

struct DataBroadcastingSettingsScreen: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                Toggle("データ放送を使う", isOn: $s.dataBroadcastingEnabled)
            } footer: {
                Text("テレビの視聴中に、リモコンの d ボタンでデータ放送を表示できます。")
            }
        }
        .navigationTitle("データ放送")
    }
}

struct CaptureSettingsScreen: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var s = settings
        Form {
            Section("保存先") {
                Toggle("写真ライブラリ", isOn: $s.captureSavesToPhotos)
                Toggle("サーバー", isOn: $s.captureUploadsToServer)
            }
            Section("合成") {
                Toggle("字幕を入れる", isOn: $s.captureWithCaptions)
                Toggle("コメントを入れる", isOn: $s.captureWithComments)
            }
        }
        .navigationTitle("キャプチャ")
    }
}

// MARK: - 連携

struct JikkyoSettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var newKeyword = ""
    @State private var error: String?

    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                if let name = model.user?.niconicoUserName {
                    LabeledContent("ニコニコアカウント", value: name)
                    Button("連携を解除", role: .destructive) {
                        Task { try? await model.client?.niconicoLogout(); await model.reloadUser() }
                    }
                } else {
                    Button("ニコニコアカウントと連携") { Task { await linkNiconico() } }
                        .disabled(model.user == nil)
                }
            } footer: {
                Text(model.user == nil ? "連携するにはログインが必要です。" : "連携すると、視聴中にコメントを投稿できます。")
            }
            Section("コメントの表示") {
                Toggle("コメントを流す", isOn: $s.showsComments)
                LabeledContent("速さ") { Slider(value: $s.commentSpeed, in: 0.5...2) }
                LabeledContent("大きさ") { Slider(value: $s.commentSize, in: 0.5...1.5) }
                LabeledContent("不透明度") { Slider(value: $s.commentOpacity, in: 0.2...1) }
            }
            Section("ミュートするキーワード") {
                ForEach(settings.mutedKeywords, id: \.self) { Text($0) }
                    .onDelete { settings.mutedKeywords.remove(atOffsets: $0) }
                HStack {
                    TextField("キーワードを追加", text: $newKeyword).onSubmit(addKeyword)
                    Button("追加", action: addKeyword).disabled(newKeyword.isEmpty)
                }
            }
            if !settings.mutedUserIDs.isEmpty {
                Section("ミュートしたユーザー") {
                    ForEach(settings.mutedUserIDs, id: \.self) { Text($0).monospaced() }
                        .onDelete { settings.mutedUserIDs.remove(atOffsets: $0) }
                }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("ニコニコ実況")
    }

    private func addKeyword() {
        let k = newKeyword.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty, !settings.mutedKeywords.contains(k) else { return }
        settings.mutedKeywords.append(k)
        newKeyword = ""
    }

    private func linkNiconico() async {
        guard let c = model.client else { return }
        do {
            let url = try await c.niconicoAuthURL(origin: "konomitv://app")
            _ = try await webAuth.authenticate(using: url, callback: .customScheme("konomitv"),
                                               preferredBrowserSession: .shared, additionalHeaderFields: [:])
            await model.reloadUser()
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct SocialSettingsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var cookies = ""
    @State private var handle = ""
    @State private var appPassword = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        Form {
            if model.user == nil {
                Section { Text("連携するにはログインが必要です。").foregroundStyle(.secondary) }
            }
            Section("Twitter") {
                ForEach(model.user?.twitterAccounts ?? []) { a in
                    LabeledContent(a.name, value: "@\(a.screenName)")
                        .swipeActions {
                            Button("解除", role: .destructive) { run { try await $0.twitterLogout(a.screenName) } }
                        }
                }
                TextField("cookies.txt の内容", text: $cookies, axis: .vertical)
                    .lineLimit(3...6).font(.caption.monospaced())
                Button("Twitter アカウントを追加") { run { [cookies] c in try await c.twitterCookieLogin(cookiesTXT: cookies) } }
                    .disabled(cookies.isEmpty || busy)
            }
            Section("Bluesky") {
                ForEach(model.user?.blueskyAccounts ?? []) { a in
                    LabeledContent(a.name, value: "@\(a.handle)")
                        .swipeActions {
                            Button("解除", role: .destructive) { run { try await $0.blueskyLogout(a.handle) } }
                        }
                }
                TextField("ハンドル (例: name.bsky.social)", text: $handle)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("アプリパスワード", text: $appPassword)
                Button("Bluesky アカウントを追加") {
                    run { [handle, appPassword] c in try await c.blueskyLogin(handle: handle, appPassword: appPassword) }
                }
                .disabled(handle.isEmpty || appPassword.isEmpty || busy)
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .disabled(model.user == nil)
        .navigationTitle("Twitter / Bluesky")
    }

    private func run(_ f: @escaping @Sendable (APIClient) async throws -> Void) {
        guard let c = model.client else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await f(c)
                cookies = ""; appPassword = ""; error = nil
                await model.reloadUser()
            } catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: - サーバー管理

/// サーバー設定。JSON の構造をそのままフォームにする (項目が増えても追従できる)。
struct ServerSettingsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var root: JSONValue?
    @State private var original: JSONValue?
    @State private var error: String?
    @State private var saved = false

    var body: some View {
        Group {
            if let root, case .object(let sections) = root {
                Form {
                    ForEach(sections.keys.sorted(), id: \.self) { key in
                        if case .object(let fields) = sections[key] {
                            Section(key) {
                                ForEach(fields.keys.sorted(), id: \.self) { f in
                                    JSONField(name: f, value: binding(key, f))
                                }
                            }
                        }
                    }
                    if let error { Section { Text(error).foregroundStyle(.red) } }
                }
            } else if let error {
                ContentUnavailableView("読み込めませんでした", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView()
            }
        }
        .navigationTitle("サーバー設定")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { Task { await save() } }
                    .buttonStyle(.glassProminent)
                    .disabled(root == original)
            }
        }
        .alert("保存しました", isPresented: $saved) {} message: { Text("反映にはサーバーの再起動が必要な項目があります。") }
        .task {
            do {
                guard let data = try await model.client?.serverSettings() else { return }
                root = try JSONDecoder().decode(JSONValue.self, from: data)
                original = root
            } catch { self.error = error.localizedDescription }
        }
    }

    private func binding(_ section: String, _ field: String) -> Binding<JSONValue> {
        Binding(get: {
            if case .object(let s) = root, case .object(let f) = s[section] { return f[field] ?? .null }
            return .null
        }, set: { v in
            guard case .object(var s) = root, case .object(var f) = s[section] else { return }
            f[field] = v
            s[section] = .object(f)
            root = .object(s)
        })
    }

    private func save() async {
        guard let root, let c = model.client else { return }
        do {
            try await c.putServerSettings(try JSONEncoder().encode(root))
            original = root
            saved = true
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

nonisolated enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n == n.rounded(), abs(n) < 1e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

private struct JSONField: View {
    let name: String
    @Binding var value: JSONValue

    var body: some View {
        switch value {
        case .bool(let b):
            Toggle(name, isOn: Binding(get: { b }, set: { value = .bool($0) }))
        case .number(let n):
            LabeledContent(name) {
                TextField(name, value: Binding(get: { n }, set: { value = .number($0) }), format: .number)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            }
        case .string(let s):
            LabeledContent(name) {
                TextField(name, text: Binding(get: { s }, set: { value = .string($0) }))
                    .multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
        case .null:
            LabeledContent(name) {
                TextField("未設定", text: Binding(get: { "" }, set: { value = $0.isEmpty ? .null : .string($0) }))
                    .multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
        case .array(let a):
            LabeledContent(name, value: a.isEmpty ? "なし" : "\(a.count) 件")
        case .object(let o):
            LabeledContent(name, value: "\(o.count) 項目")
        }
    }
}

struct UsersScreen: View {
    @Environment(AppModel.self) private var model
    @State private var reload = 0
    @State private var error: String?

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
                            Button("削除", role: .destructive) { act { try await $0.deleteUser(u.name) } }
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                }
            }
        }
        .navigationTitle("ユーザー管理")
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
    @State private var confirm: String?
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                ForEach(MaintenanceTask.allCases) { t in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(t.label)
                            Spacer()
                            Button("実行") { run { try await $0.runMaintenance(t) } }
                                .buttonStyle(.glass)
                                .disabled(status[t]?.isRunning == true)
                        }
                        if let s = status[t], s.isRunning {
                            ProgressView(value: s.fraction) {
                                Text("\(s.processedCount) / \(s.totalCount)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Button("番組情報を更新") { run { try await $0.updateDatabase() } }
            }
            Section {
                Button("サーバーを再起動") { confirm = "restart" }
                Button("サーバーを停止", role: .destructive) { confirm = "shutdown" }
            }
            if let message { Section { Text(message).foregroundStyle(.secondary) } }
        }
        .navigationTitle("メンテナンス")
        .confirmationDialog(confirm == "shutdown" ? "サーバーを停止しますか？" : "サーバーを再起動しますか？",
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible) {
            Button(confirm == "shutdown" ? "停止" : "再起動", role: .destructive) {
                let shutdown = confirm == "shutdown"
                run { c in if shutdown { try await c.shutdownServer() } else { try await c.restartServer() } }
            }
        }
        .task {
            while !Task.isCancelled {
                for t in MaintenanceTask.allCases {
                    if let s = try? await model.client?.maintenanceStatus(t) { status[t] = s }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func run(_ f: @escaping @Sendable (APIClient) async throws -> Void) {
        guard let c = model.client else { return }
        Task {
            do { try await f(c); message = "実行しました。" } catch { message = error.localizedDescription }
        }
    }
}

struct AboutScreen: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("バージョン", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                Link("KonomiTV (サーバー)", destination: URL(string: "https://github.com/tsukumijima/KonomiTV")!)
                Link("このアプリのソースコード", destination: URL(string: "https://github.com/keewai704/KonomiTV-Mobile")!)
            }
            Section("ライセンス") {
                Text("ライブ再生に VLCKit (LGPL 2.1) を使っています。").font(.footnote)
            }
        }
        .navigationTitle("このアプリについて")
    }
}

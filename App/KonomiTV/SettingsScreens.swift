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
                    if let v = model.serverUpdate, let u = URL(string: "https://github.com/tsukumijima/KonomiTV/releases") {
                        Link(destination: u) { Label("KonomiTV サーバー \(v) を利用できます", systemImage: "arrow.down.circle.fill") }
                    }
                }
                if model.isLoggedIn { SyncSection() }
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
                ToolbarItem(placement: .confirmationAction) { Button(role: .confirm) { dismiss() } }
            }
            .sheet(isPresented: $logsIn) { LoginScreen() }
        }
        // このシートの後ろに出る知らせは見えないので、ここにも出す
        .overlay(alignment: .bottom) { ToastView() }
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
                    .confirmationDialog("アカウントを削除しますか？", isPresented: $confirmsDelete, titleVisibility: .visible) {
                        Button("削除", role: .destructive) {
                            Task {
                                do {
                                    try await model.client?.deleteMe()
                                    model.logout()
                                    dismiss()
                                } catch { message = error.localizedDescription }
                            }
                        }
                    } message: { Text("設定やマイリストもサーバーから削除されます。") }
            }
        }
        .navigationTitle("アカウント情報")
        .onAppear { name = model.user?.name ?? "" }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data),
                      let jpeg = img.squareIcon(400)
                else { return }
                do {
                    try await model.client?.uploadIcon(jpeg)
                    if let u = model.client?.iconURL() { await ImageLoader.shared.remove(u) }
                    await model.reloadUser()
                } catch { message = error.localizedDescription }
            }
        }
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
                    .confirmationDialog("このサーバーから切断しますか？", isPresented: $confirmsForget, titleVisibility: .visible) {
                        Button("切断", role: .destructive) { model.forgetServer() }
                    }
            }
        }
        .navigationTitle("サーバー")
    }
}

// MARK: - 同期

/// 設定のデバイス間同期。始めるときに、サーバーと端末のどちらの内容にそろえるかを選ぶ。
struct SyncSection: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppModel.self) private var model
    @State private var asks = false
    @State private var busy = false

    var body: some View {
        Section {
            Toggle("設定をデバイス間で同期", isOn: Binding(get: { settings.local.syncs }, set: { on in
                if on { Task { await begin() } } else { settings.local.syncs = false }
            }))
            .disabled(busy)
            .confirmationDialog("サーバーの設定と、この端末の設定が違います。どちらにそろえますか？", isPresented: $asks, titleVisibility: .visible) {
                Button("サーバーの設定を使う") { Task { await start(.server) } }
                Button("この端末の設定で上書きする", role: .destructive) { Task { await start(.device) } }
            } message: { Text("選ばなかったほうの設定・マイリスト・視聴履歴は失われます。") }
        } footer: {
            Text("ピン留め・マイリスト・視聴履歴や表示の設定を、WebUI やほかの端末と共有します。画質やデータ放送の設定は、この端末だけに保存します。")
        }
    }

    private func begin() async {
        busy = true
        let differs = await settings.differsFromServer()
        busy = false
        if differs { asks = true } else { await start(.server) }
    }

    private func start(_ source: AppSettings.SyncSource) async {
        busy = true
        defer { busy = false }
        do { try await settings.startSync(from: source) } catch { model.show(error.localizedDescription) }
    }
}

// MARK: - 端末の設定

struct GeneralSettingsScreen: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppModel.self) private var model
    @State private var exported: URL?
    @State private var imports = false
    @State private var imported: Data?
    @State private var confirmsReset = false

    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                NavigationLink("ピン留めしたチャンネルの並べ替え") { PinnedChannelsScreen() }
                Toggle("実況の勢いが強い順に並べる", isOn: $s.synced.sortsChannelsByJikkyoForce)
                NavigationLink("番組表の表示") { TimetableSettingsScreen() }
            } header: { Text("チャンネルと番組表") } footer: {
                if settings.synced.sortsChannelsByJikkyoForce { Text("この設定がオンの間は、ピン留めの並び順は使いません。") }
            }
            Section("時刻") {
                Toggle(isOn: $s.synced.uses28HourClock) {
                    Text("28 時間表記")
                    Text("午前 0〜3 時台を、前の日の 24〜27 時台として表示します。")
                }
                Toggle(isOn: $s.synced.showsOriginalBroadcastTime) {
                    Text("録画番組の再生中に放送時刻を表示")
                    Text("現在時刻の代わりに、再生位置に合わせた放送当時の時刻を表示します。")
                }
            }
            Section("再生") {
                Toggle("続きから再生", isOn: $s.local.resumesPlayback)
                Toggle("シリーズの次の回を自動で再生", isOn: $s.local.autoplayNext)
                LabeledContent("視聴履歴の件数") {
                    TextField("50", value: Binding(get: { settings.synced.historyMaxCount }, set: { n in
                        settings.synced.historyMaxCount = max(1, n)
                        settings.synced.history = AppSettings.trimmed(settings.synced.history, to: max(1, n))
                    }), format: .number)
                    .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                }
            }
            Section("視聴画面") {
                OptionPicker("パネル", $s.synced.panelDisplayState)
                OptionPicker("テレビで最初に開くタブ", $s.synced.tvPanelTab)
                OptionPicker("ビデオで最初に開くタブ", $s.synced.videoPanelTab)
                Toggle("読み込み中に背景を表示", isOn: $s.synced.showsPlayerBackgroundImage)
                Toggle(isOn: $s.synced.usesPureBlackPlayerBackground) {
                    Text("映像の周りを完全な黒にする")
                    Text("有機 EL の画面で、黒い帯が灰色に光って見えるときに使います。")
                }
            }
            Section("リモコンとキーボード") {
                Toggle(isOn: $s.synced.reversesChannelUpDown) {
                    Text("チャンネルの上下をテレビのリモコンに合わせる")
                    Text("上でチャンネル番号を上げ、下で下げます。")
                }
                Toggle(isOn: $s.synced.channelSelectionRequiresAlt) {
                    Text("Option + 数字キーで選局")
                    Text("文字の入力中に、誤って選局するのを防ぎます。")
                }
            }
            Section {
                if let exported { ShareLink("設定を書き出す", item: exported) }
                Button("設定を読み込む…", systemImage: "square.and.arrow.down") { imports = true }
                Button("設定を初期状態に戻す…", systemImage: "arrow.counterclockwise", role: .destructive) { confirmsReset = true }
                    .confirmationDialog("設定を初期状態に戻しますか？", isPresented: $confirmsReset, titleVisibility: .visible) {
                        Button("初期状態に戻す", role: .destructive) { settings.reset(); model.show("設定を初期状態に戻しました。") }
                    } message: { Text("マイリストと視聴履歴も消えます。同期がオンのときは、ほかの端末にも反映されます。元に戻せません。") }
            } footer: { Text("WebUI で書き出した設定ファイル (KonomiTV-Settings.json) も読み込めます。") }
        }
        .navigationTitle("全般")
        .task(id: settings.synced) { exported = writeExport() }
        .fileImporter(isPresented: $imports, allowedContentTypes: [.json]) { r in
            guard let u = try? r.get() else { return }
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            imported = try? Data(contentsOf: u)
            if imported == nil { model.show("ファイルを読み込めませんでした。") }
        }
        .confirmationDialog("設定を読み込みますか？", isPresented: Binding(get: { imported != nil }, set: { if !$0 { imported = nil } }),
                            titleVisibility: .visible, presenting: imported) { data in
            Button("マイリストと視聴履歴も読み込む", role: .destructive) { load(data, keepsLibrary: false) }
            Button("設定だけを読み込む", role: .destructive) { load(data, keepsLibrary: true) }
        } message: { _ in Text("いまの設定は上書きされます。同期がオンのときは、ほかの端末にも反映されます。") }
    }

    private func writeExport() -> URL? {
        let u = URL.temporaryDirectory.appending(path: "KonomiTV-Settings.json")
        guard let d = try? settings.export(), (try? d.write(to: u, options: .atomic)) != nil else { return nil }
        return u
    }

    private func load(_ data: Data, keepsLibrary: Bool) {
        let (mylist, history) = (settings.synced.mylist, settings.synced.history)
        do {
            try settings.importSettings(data)
            if keepsLibrary { settings.synced.mylist = mylist; settings.synced.history = history }
            model.show("設定を読み込みました。")
        } catch { model.show("設定のファイルとして読み込めませんでした。") }
    }
}

/// 名前の付いた選択肢 (Picker に並べるもの)。
protocol SettingOption: CaseIterable, Identifiable, Hashable { var label: String { get } }
extension PanelDisplayState: SettingOption {}
extension TVPanelTab: SettingOption {}
extension VideoPanelTab: SettingOption {}
extension CaptureSaveMode: SettingOption {}
extension CaptureCaptionMode: SettingOption {}
extension ReplyThreadMode: SettingOption {}
extension TwitterTab: SettingOption {}
extension HashtagPosition: SettingOption {}
extension WatermarkPosition: SettingOption {}

struct OptionPicker<T: SettingOption>: View {
    let title: String
    @Binding var selection: T

    init(_ title: String, _ selection: Binding<T>) {
        self.title = title
        _selection = selection
    }

    var body: some View {
        Picker(title, selection: $selection) { ForEach(Array(T.allCases)) { Text($0.label).tag($0) } }
    }
}

struct PinnedChannelsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var channels: [String: Channel] = [:]

    var body: some View {
        List {
            ForEach(settings.synced.pinnedChannelIDs, id: \.self) { id in
                HStack(spacing: 12) {
                    if let c = channels[id] {
                        ChannelLogo(channel: c, height: 28)
                        Text(c.name)
                    } else { Text(id).foregroundStyle(.secondary) }
                }
            }
            .onMove { settings.synced.pinnedChannelIDs.move(fromOffsets: $0, toOffset: $1) }
            .onDelete { settings.synced.pinnedChannelIDs.remove(atOffsets: $0) }
        }
        .environment(\.editMode, .constant(.active))
        .overlay {
            if settings.synced.pinnedChannelIDs.isEmpty {
                ContentUnavailableView("ピン留めしたチャンネルはありません", systemImage: "pin",
                                       description: Text("「テレビ」でチャンネルを長押しすると、ピン留めできます。"))
            }
        }
        .navigationTitle("ピン留めの並べ替え")
        .task {
            channels = Dictionary(((try? await model.client?.channels().all) ?? []).map { ($0.id, $0.channel) }, uniquingKeysWith: { a, _ in a })
        }
    }
}

struct QualitySettingsScreen: View {
    @Environment(AppSettings.self) private var settings
    @State private var cellular = false

    var body: some View {
        @Bindable var s = settings
        let p = cellular ? $s.local.cellular : $s.local.wifi
        Form {
            Picker("回線", selection: $cellular) {
                Text("Wi-Fi").tag(false)
                Text("モバイル回線").tag(true)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            Section {
                quality(p.live)
                hevc(p.liveHEVC).disabled(p.wrappedValue.live == .original)
                Toggle(isOn: p.lowLatency) {
                    Text("低遅延")
                    Text("放送からの遅れを短くします。回線が不安定なときは、映像が途切れやすくなります。")
                }
                film(p.liveFilm).disabled(p.wrappedValue.live == .original || p.wrappedValue.live == .q1080p60)
            } header: { Text("テレビ") } footer: { original(p.wrappedValue.live) }
            Section {
                quality(p.video)
                hevc(p.videoHEVC).disabled(p.wrappedValue.video == .original)
                film(p.videoFilm).disabled(p.wrappedValue.video == .original || p.wrappedValue.video == .q1080p60)
            } header: { Text("ビデオ") } footer: { original(p.wrappedValue.video) }
        }
        .navigationTitle("画質")
        .onAppear { cellular = NetworkMonitor.shared.isExpensive }
    }

    private func quality(_ v: Binding<VideoQuality>) -> some View {
        Picker("画質", selection: v) { ForEach(VideoQuality.allCases) { Text($0.label).tag($0) } }
    }

    private func hevc(_ v: Binding<Bool>) -> some View {
        Toggle(isOn: v) {
            Text("通信節約 (HEVC)")
            Text("画質をほぼ保ったまま、通信量を半分以下にします。")
        }
    }

    private func film(_ v: Binding<Bool>) -> some View {
        Toggle(isOn: v) {
            Text("24fps")
            Text("映画やアニメを、制作時の動きに近づけます。1080p (60fps) とは併用できません。")
        }
    }

    @ViewBuilder private func original(_ q: VideoQuality) -> some View {
        if q == .original { Text("放送波をそのまま受信します。待ち時間が短くなりますが、1 時間に約 8 GB 通信します。") }
    }
}

struct CaptionSettingsScreen: View {
    @Environment(AppSettings.self) private var settings

    /// WebUI と同じ名前で保存する。端末に入っていないフォントは、近い書体で代わりに表示する。
    static let fonts: [(name: String, value: String)] = [
        ("Windows TV ゴシック", "Windows TV Gothic"), ("Windows TV 丸ゴシック", "Windows TV MaruGothic"),
        ("Windows TV 太丸ゴシック", "Windows TV FutoMaruGothic"), ("ヒラギノTV丸ゴ", "Hiragino TV Sans Rd S"),
        ("新丸ゴ ARIB", "TT-ShinMGo-regular"), ("Rounded M+ 1m for ARIB", "Rounded M+ 1m for ARIB"),
        ("BIZ UDゴシック", "BIZ UDGothic"), ("Noto Sans JP", "Noto Sans JP"), ("游ゴシック", "Yu Gothic"),
        ("デフォルトのフォント", "sans-serif"),
    ]

    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                Toggle("字幕を表示", isOn: $s.local.showsCaptions)
                Picker("フォント", selection: $s.synced.captionFont) {
                    ForEach(Self.fonts, id: \.value) { Text($0.name).tag($0.value) }
                }
                Toggle("文字を常に縁取りする", isOn: $s.synced.alwaysBordersCaption)
                Toggle("文字の背景を表示", isOn: $s.local.showsCaptionBackground)
            } footer: { Text("端末に入っていないフォントを選ぶと、近い書体で表示します。") }
            Section {
                Toggle("テレビで表示", isOn: $s.synced.tvShowsSuperimpose)
                Toggle("ビデオで表示", isOn: $s.synced.videoShowsSuperimpose)
            } header: { Text("文字スーパー") } footer: { Text("緊急地震速報やニュース速報などのテロップです。") }
        }
        .navigationTitle("字幕")
    }
}

struct DataBroadcastingSettingsScreen: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppModel.self) private var model
    @State private var confirmsReset = false

    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                Toggle("データ放送を使う", isOn: $s.local.dataBroadcasting)
            } footer: { Text("テレビの視聴中に、リモコンの d ボタンで表示できます。") }
            Section {
                Toggle("インターネットへの接続を許可", isOn: $s.local.dataBroadcastingInternet)
            } footer: {
                Text("視聴者投票などの双方向番組に参加できます。オンの間は、視聴データがテレビ局に送られることがあります。使うときだけオンにすることをおすすめします。")
            }
            Section {
                LabeledContent("郵便番号") {
                    TextField("1000001", text: Binding(get: { settings.local.zipCode }, set: { settings.local.zipCode = String($0.filter(\.isNumber).prefix(7)) }))
                        .keyboardType(.numberPad).textContentType(.postalCode).multilineTextAlignment(.trailing)
                }
                Picker("都道府県", selection: $s.local.prefecture) {
                    ForEach(DataBroadcastingArea.all, id: \.value) { Text($0.name).tag($0.value) }
                }
                .pickerStyle(.navigationLink)
            } header: { Text("お住まいの地域") } footer: { Text("地域のニュースや天気予報の表示に使います。") }
            Section {
                Button("保存データをリセット…", role: .destructive) { confirmsReset = true }
                    .confirmationDialog("データ放送の保存データをリセットしますか？", isPresented: $confirmsReset, titleVisibility: .visible) {
                        Button("リセット", role: .destructive) { DataBroadcasting.clearStorage(); model.show("保存データをリセットしました。") }
                    } message: { Text("元に戻せません。") }
            } footer: { Text("ミニゲームの得点やスタンプの数、データ放送の中の設定などを消します。") }
        }
        .navigationTitle("データ放送")
    }
}

struct CaptureSettingsScreen: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                OptionPicker("保存先", $s.synced.captureSaveMode)
                OptionPicker("字幕の表示中", $s.synced.captureCaptionMode)
                Toggle("クリップボードにもコピー", isOn: $s.local.copiesCaptures)
            } footer: { Text("サーバーに保存したキャプチャは、「ビデオ」の「キャプチャ」に番組ごとにまとまります。") }
            Section {
                TextField("Capture_%date%-%time%", text: $s.synced.captureFilenamePattern)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                LabeledContent("例", value: CaptureFilename.sample.string(pattern: settings.synced.captureFilenamePattern) + ".jpg")
                Menu("マクロを追加") {
                    ForEach(CaptureFilename.macros, id: \.name) { m in
                        Button { settings.synced.captureFilenamePattern += m.name } label: { Text(m.label); Text(m.name) }
                    }
                }
                Button("元に戻す") { settings.synced.captureFilenamePattern = ClientSettings().captureFilenamePattern }
                    .disabled(settings.synced.captureFilenamePattern == ClientSettings().captureFilenamePattern)
            } header: { Text("ファイル名") } footer: { Text("字幕を合成したキャプチャには、末尾に _caption が付きます。") }
        }
        .navigationTitle("キャプチャ")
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
                Text("映像の再生に VLCKit (LGPL 2.1)、データ放送に web-bml (MIT) を使っています。").font(.footnote)
            }
        }
        .navigationTitle("このアプリについて")
    }
}

private extension UIImage {
    /// 中央を正方形に切り抜いたアイコン。
    func squareIcon(_ side: CGFloat) -> Data? {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let k = side / max(min(size.width, size.height), 1)
        let s = CGSize(width: size.width * k, height: size.height * k)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: f).jpegData(withCompressionQuality: 0.85) { _ in
            draw(in: CGRect(x: (side - s.width) / 2, y: (side - s.height) / 2, width: s.width, height: s.height))
        }
    }
}

import AuthenticationServices
import KonomiCore
import SwiftUI

// MARK: - ニコニコ実況

struct JikkyoSettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var error: String?

    var body: some View {
        @Bindable var s = settings
        Form {
            Section {
                if let name = model.user?.niconicoUserName {
                    LabeledContent("ニコニコアカウント") {
                        Text(name)
                        if model.user?.niconicoUserPremium == true { Text("プレミアム") }
                    }
                    Button("連携を解除", role: .destructive) {
                        Task {
                            do { try await model.client?.niconicoLogout(); await model.reloadUser() } catch { self.error = error.localizedDescription }
                        }
                    }
                } else {
                    Button("ニコニコアカウントと連携") { Task { await link() } }.disabled(!model.isLoggedIn)
                }
            } header: { Text("アカウント") } footer: {
                if let error { Text(error).foregroundStyle(.red) } else if !model.isLoggedIn { Text("連携するにはログインが必要です。") }
                else { Text("連携すると、ニコニコ実況にコメントを投稿できます。連携しなくても NX-Jikkyo には投稿できます。") }
            }
            Section {
                Toggle(isOn: $s.synced.prefersPostingToNicolive) {
                    Text("ニコニコ実況に優先して投稿")
                    Text("オフのときや、ニコニコ実況を使えないチャンネルでは、NX-Jikkyo に投稿します。")
                }
                Toggle("投稿したら入力欄を閉じる", isOn: $s.synced.closesCommentFormAfterSending)
            } header: { Text("コメントの投稿") }
            CommentDisplaySections()
            CommentMuteSections()
        }
        .navigationTitle("ニコニコ実況")
    }

    private func link() async {
        guard let c = model.client else { return }
        do {
            let url = try await c.niconicoAuthURL(origin: "konomitv://app")
            _ = try await webAuth.authenticate(using: url, callback: .customScheme("konomitv"),
                                               preferredBrowserSession: .shared, additionalHeaderFields: [:])
            await model.reloadUser()
            error = model.user?.niconicoUserName == nil ? "連携できませんでした。もう一度お試しください。" : nil
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
        } catch { self.error = error.localizedDescription }
    }
}

/// 映像に流すコメントの見た目。設定と、視聴中のコメントのパネルの両方で使う。
struct CommentDisplaySections: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var s = settings
        Section("コメントの表示") {
            Toggle("映像にコメントを流す", isOn: $s.local.showsComments)
            Toggle(isOn: $s.local.showsAllComments) {
                Text("すべてのコメントを流す")
                Text("重なりを許して、間引かずに表示します。")
            }
            slider("速さ", $s.synced.commentSpeedRate, 0.5...3, 0.1, "\(settings.synced.commentSpeedRate.formatted(.number.precision(.fractionLength(1)))) 倍")
            slider("文字の大きさ", Binding(get: { Double(settings.synced.commentFontSize) }, set: { settings.synced.commentFontSize = Int($0) }),
                   10...60, 1, "\(settings.synced.commentFontSize) px")
            slider("不透明度", $s.local.commentOpacity, 0...1, 0.05, settings.local.commentOpacity.formatted(.percent.precision(.fractionLength(0))))
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title, value: label)
            Slider(value: value, in: range, step: step) { Text(title) }
        }
    }
}

struct CommentMuteSections: View {
    @Environment(AppSettings.self) private var settings
    @State private var keyword = ""
    @State private var user = ""

    var body: some View {
        @Bindable var s = settings
        Section("ミュート") {
            Toggle("露骨な表現", isOn: $s.synced.mutesVulgar)
            Toggle("ネガティブ・差別的・政治的に偏った表現", isOn: $s.synced.mutesAbusive)
            Toggle("文字が大きいコメント", isOn: $s.synced.mutesBigSize)
            Toggle("上下に固定されるコメント", isOn: $s.synced.mutesFixed)
            Toggle("色付きのコメント", isOn: $s.synced.mutesColored)
            Toggle("8 文字以上同じ文字が続くコメント", isOn: $s.synced.mutesConsecutive)
        }
        Section {
            Toggle(isOn: $s.synced.normalizesMutedKeywords) {
                Text("英数字の表記の違いを無視")
                Text("大文字と小文字、全角と半角を区別しません。")
            }
            // 並びの途中を消しても入力欄がずれないよう、添字の範囲を確かめながら読み書きする
            ForEach(settings.synced.mutedKeywords.indices, id: \.self) { i in
                HStack {
                    TextField("キーワード", text: field(i, \.pattern, ""))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Picker("一致のしかた", selection: field(i, \.match, .partial)) {
                        ForEach(MutedKeyword.Match.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                }
            }
            .onDelete { settings.synced.mutedKeywords.remove(atOffsets: $0) }
            HStack {
                TextField("キーワードを追加", text: $keyword).onSubmit(addKeyword).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("追加", action: addKeyword).disabled(keyword.isEmpty)
            }
        } header: { Text("ミュートするキーワード") } footer: { Text("左にスワイプすると削除できます。") }
        Section {
            ForEach(settings.synced.mutedUserIDs, id: \.self) { Text($0).font(.callout.monospaced()) }
                .onDelete { settings.synced.mutedUserIDs.remove(atOffsets: $0) }
            HStack {
                TextField("ユーザー ID を追加", text: $user).onSubmit(addUser).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("追加", action: addUser).disabled(user.isEmpty)
            }
        } header: { Text("ミュートするユーザー") } footer: { Text("コメントの一覧でコメントを長押しして、投稿したユーザーをミュートすることもできます。") }
    }

    private func field<T>(_ i: Int, _ path: WritableKeyPath<MutedKeyword, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { settings.synced.mutedKeywords.indices.contains(i) ? settings.synced.mutedKeywords[i][keyPath: path] : fallback },
                set: { if settings.synced.mutedKeywords.indices.contains(i) { settings.synced.mutedKeywords[i][keyPath: path] = $0 } })
    }

    private func addKeyword() {
        let k = keyword.trimmingCharacters(in: .whitespaces)
        keyword = ""
        guard !k.isEmpty, !settings.synced.mutedKeywords.contains(where: { $0.pattern == k }) else { return }
        settings.synced.mutedKeywords.append(MutedKeyword(pattern: k))
    }

    private func addUser() {
        let u = user.trimmingCharacters(in: .whitespaces)
        user = ""
        guard !u.isEmpty, !settings.synced.mutedUserIDs.contains(u) else { return }
        settings.synced.mutedUserIDs.append(u)
    }
}

// MARK: - Twitter / Bluesky

struct SocialSettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var error: String?
    @State private var busy = false
    @State private var adds: Service?
    @State private var links = false

    enum Service: String, Identifiable {
        case twitter = "Twitter", bluesky = "Bluesky"
        var id: Self { self }
    }

    var body: some View {
        @Bindable var s = settings
        let user = model.user
        Form {
            if let error { Section { Text(error).foregroundStyle(.red) } }
            Section {
                ForEach(user?.twitterAccounts ?? []) { a in
                    account(a.name, a.screenName, a.iconURL) { run { try await $0.twitterLogout(a.screenName) } }
                }
                ForEach(user?.blueskyAccounts ?? []) { a in
                    account(a.name, a.handle, a.iconURL) { run { try await $0.blueskyLogout(a.handle) } }
                }
                Button("Twitter アカウントを追加…", systemImage: "plus") { adds = .twitter }
                Button("Bluesky アカウントを追加…", systemImage: "plus") { adds = .bluesky }
            } header: { Text("アカウント") } footer: { if user == nil { Text("連携するにはログインが必要です。") } }
            .disabled(user == nil || busy)
            if let user, !user.accountLinks.isEmpty || (!user.twitterAccounts.isEmpty && !user.blueskyAccounts.isEmpty) {
                Section {
                    ForEach(user.accountLinks) { l in
                        LabeledContent {
                            Button("解除", role: .destructive) { run { try await $0.unlinkAccounts(l.id) } }.buttonStyle(.borderless)
                        } label: { Text("@\(l.twitterAccount.screenName)"); Text("@\(l.blueskyAccount.handle)") }
                    }
                    Button("アカウントを組にする…", systemImage: "link") { links = true }
                } header: { Text("同時に投稿するアカウントの組") } footer: { Text("組にすると、視聴中の投稿を Twitter と Bluesky の両方に送れます。") }
                .disabled(busy)
            }
            Section("ハッシュタグ") {
                Toggle("視聴中のチャンネルの局タグを付ける", isOn: $s.synced.addsChannelHashtag)
                Toggle("番組が変わったらハッシュタグを消す", isOn: $s.synced.resetsHashtagOnProgramChange)
                OptionPicker("付ける位置", $s.synced.hashtagPosition)
            }
            Section {
                OptionPicker("Twitter", $s.synced.twitterReplyThreadMode)
                OptionPicker("Bluesky", $s.synced.blueskyReplyThreadMode)
            } header: { Text("リプライツリー実況") } footer: {
                Text("投稿を、直前の自分の投稿への返信としてつなげます。Twitter の 1 日の投稿数の上限にかかりにくくなり、番組ごとに投稿がまとまります。1 日の区切りは朝 4 時です。")
            }
            Section("視聴画面") {
                OptionPicker("最初に開くタブ", $s.synced.twitterTab)
                Toggle("投稿したらパネルを閉じる", isOn: $s.synced.foldsPanelAfterTweet)
                OptionPicker("画像に番組名を入れる", $s.synced.watermarkPosition)
            }
        }
        .navigationTitle("Twitter / Bluesky")
        .sheet(item: $adds) { SocialLoginSheet(service: $0) }
        .sheet(isPresented: $links) { AccountLinkSheet() }
    }

    private func account(_ name: String, _ id: String, _ icon: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            RemoteImage(url: URL(string: icon)).frame(width: 36, height: 36).clipShape(.circle)
            VStack(alignment: .leading) {
                Text(name)
                Text("@\(id)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("解除", role: .destructive, action: remove).buttonStyle(.borderless)
        }
    }

    private func run(_ f: @escaping (APIClient) async throws -> Void) {
        guard let c = model.client else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await f(c)
                error = nil
                await model.reloadUser()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct SocialLoginSheet: View {
    let service: SocialSettingsScreen.Service
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var cookies = ""
    @State private var handle = ""
    @State private var password = ""
    @State private var importing = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if service == .twitter {
                    Section {
                        Button("cookies.txt を選ぶ…", systemImage: "doc") { importing = true }
                        TextField("または、内容を貼り付け", text: $cookies, axis: .vertical).lineLimit(4...8).font(.caption.monospaced())
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    } footer: {
                        Text("パソコンのブラウザーで Twitter にログインし、拡張機能「Get cookies.txt LOCALLY」などで x.com の Cookie を書き出してください。Cookie はログイン情報と同じです。ほかの人に渡さないでください。")
                    }
                } else {
                    Section {
                        TextField("ハンドル (例: name.bsky.social)", text: $handle)
                            .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("アプリパスワード", text: $password).textContentType(.password)
                    } footer: { Text("アプリパスワードは、Bluesky の「設定」→「プライバシーとセキュリティ」で作れます。") }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("\(service.rawValue) アカウントを追加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("追加") { Task { await submit() } }
                        .buttonStyle(.glassProminent)
                        .disabled(busy || (service == .twitter ? cookies.isEmpty : handle.isEmpty || password.isEmpty))
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText]) { r in
                guard let u = try? r.get() else { return }
                let scoped = u.startAccessingSecurityScopedResource()
                defer { if scoped { u.stopAccessingSecurityScopedResource() } }
                cookies = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
            }
        }
    }

    private func submit() async {
        guard let c = model.client else { return }
        busy = true
        defer { busy = false }
        do {
            if service == .twitter { try await c.twitterCookieLogin(cookiesTXT: cookies) }
            else { try await c.blueskyLogin(handle: handle.trimmingCharacters(in: .whitespaces.union(["@"])), appPassword: password) }
            await model.reloadUser()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct AccountLinkSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var twitter: Int?
    @State private var bluesky: Int?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("Twitter", selection: $twitter) {
                    Text("選択").tag(Int?.none)
                    ForEach(model.user?.twitterAccounts ?? []) { Text("@\($0.screenName)").tag(Int?.some($0.id)) }
                }
                Picker("Bluesky", selection: $bluesky) {
                    Text("選択").tag(Int?.none)
                    ForEach(model.user?.blueskyAccounts ?? []) { Text("@\($0.handle)").tag(Int?.some($0.id)) }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("アカウントを組にする")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("組にする") {
                        guard let twitter, let bluesky else { return }
                        Task {
                            do {
                                try await model.client?.linkAccounts(twitterID: twitter, blueskyID: bluesky)
                                await model.reloadUser()
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(twitter == nil || bluesky == nil)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

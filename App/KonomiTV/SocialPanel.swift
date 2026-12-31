import AVKit
import KonomiCore
import SwiftUI

/// 見ながら使う Twitter / Bluesky: 検索・タイムライン・キャプチャの添付・投稿。
struct SocialPanel: View {
    let session: PlayerSession
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var selected: [UUID] = []

    var body: some View {
        let accounts = SocialAccount.all(model.user)
        if accounts.isEmpty {
            ContentUnavailableView {
                Label("アカウントが連携されていません", systemImage: "at")
            } description: {
                Text(model.user == nil ? "KonomiTV にログインして Twitter か Bluesky のアカウントを連携すると、ここで検索や投稿ができます。"
                                       : "設定の「Twitter / Bluesky」で連携すると、ここで検索や投稿ができます。")
            }
        } else {
            let account = accounts.first { $0.id == settings.local.socialAccount } ?? accounts[0]
            @Bindable var settings = settings
            VStack(spacing: 0) {
                Picker("表示", selection: $settings.synced.twitterTab) {
                    ForEach(TwitterTab.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12).padding(.vertical, 8)
                // 切り替えても読み込んだ投稿とスクロールの位置を保つ
                ZStack {
                    PostList(session: session, account: account, searches: true).shown(settings.synced.twitterTab == .search)
                    PostList(session: session, account: account, searches: false).shown(settings.synced.twitterTab == .timeline)
                    CapturePicker(session: session, selected: $selected).shown(settings.synced.twitterTab == .capture)
                }
                PostComposer(session: session, accounts: accounts, account: account, selected: $selected)
            }
            .task(id: account.twitter) {
                guard let name = account.twitter else { return }
                while !Task.isCancelled {
                    try? await model.client?.twitterKeepAlive(name)
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        }
    }
}

private extension View {
    func shown(_ on: Bool) -> some View {
        opacity(on ? 1 : 0).allowsHitTesting(on).accessibilityHidden(!on)
    }
}

/// パネルで選べるアカウント。組にした Twitter と Bluesky は 1 つとして扱う。
struct SocialAccount: Identifiable, Hashable {
    var twitter: String?
    var bluesky: String?
    var name: String
    var iconURL: String

    var id: String { [twitter.map { "t:\($0)" }, bluesky.map { "b:\($0)" }].compactMap { $0 }.joined(separator: "+") }
    var handle: String { twitter ?? bluesky ?? "" }
    var isLinked: Bool { twitter != nil && bluesky != nil }
    var label: String { isLinked ? "@\(handle) + Bluesky" : twitter == nil ? "@\(handle) (Bluesky)" : "@\(handle)" }

    static func all(_ user: User?) -> [SocialAccount] {
        guard let user else { return [] }
        let linkedTwitter = Set(user.accountLinks.map(\.twitterAccount.id)), linkedBluesky = Set(user.accountLinks.map(\.blueskyAccount.id))
        var out = user.accountLinks.map {
            SocialAccount(twitter: $0.twitterAccount.screenName, bluesky: $0.blueskyAccount.handle, name: $0.twitterAccount.name,
                          iconURL: $0.twitterAccount.iconURL)
        }
        for a in user.twitterAccounts where !linkedTwitter.contains(a.id) {
            out.append(SocialAccount(twitter: a.screenName, name: a.name, iconURL: a.iconURL))
        }
        for a in user.blueskyAccounts where !linkedBluesky.contains(a.id) {
            out.append(SocialAccount(bluesky: a.handle, name: a.name, iconURL: a.iconURL))
        }
        return out
    }
}

// MARK: - 検索とタイムライン

private struct PostList: View {
    let session: PlayerSession
    let account: SocialAccount
    /// 検索なら true、タイムラインなら false。
    let searches: Bool
    @Environment(AppModel.self) private var model
    @State private var posts: [Tweet] = []
    @State private var query = ""
    @State private var hidesReposts = false
    /// 続きのカーソル (サービスごと)。
    @State private var older: [Service: TimelineCursor] = [:]
    @State private var newer: [Service: TimelineCursor] = [:]
    @State private var loading = false
    @State private var error: String?

    private enum Service: Hashable { case twitter, bluesky }

    private var visible: [Tweet] {
        posts.filter { t in
            let shown = t.retweetedTweet ?? t
            return (!hidesReposts || t.retweetedTweet == nil)
                && (searches || query.isEmpty || shown.text.localizedCaseInsensitiveContains(query)
                    || shown.user.name.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            List {
                ForEach(visible, id: \.identityKey) { t in
                    PostRow(tweet: t, account: account) { updated in
                        if let i = posts.firstIndex(where: { $0.identityKey == t.identityKey }) { posts[i] = updated }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                }
                if !older.isEmpty, !posts.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowSeparator(.hidden)
                        // 読み込むたびに新しい行として出し直し、まだ見えていれば続きを読む
                        .id(posts.count)
                        .onAppear { Task { await load(.older) } }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable { await load(posts.isEmpty ? .reset : .newer) }
            .overlay {
                if posts.isEmpty {
                    if let error { ContentUnavailableView("読み込めませんでした", systemImage: "exclamationmark.triangle", description: Text(error)) }
                    else if loading { ProgressView() }
                    else { Text(searches && query.isEmpty ? "検索する言葉を入力してください" : "投稿はありません").font(.callout).foregroundStyle(.secondary) }
                }
            }
        }
        .task(id: account.id) {
            if searches, query.isEmpty { query = hashtag }
            await load(.reset)
        }
        .onChange(of: hashtag) { old, new in
            // チャンネルを変えたら、手で変えていない検索語をそのチャンネルのものにする
            if searches, query == old { query = new; Task { await load(.reset) } }
        }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: searches ? "magnifyingglass" : "line.3.horizontal.decrease").foregroundStyle(.secondary)
                TextField(searches ? "投稿を検索" : "タイムラインを絞り込む", text: $query)
                    .submitLabel(.search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { if searches { Task { await load(.reset) } } }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.fill.tertiary, in: .capsule)
            Toggle("リツイートを隠す", systemImage: "arrow.2.squarepath", isOn: $hidesReposts)
                .toggleStyle(.button)
            Button("更新", systemImage: "arrow.clockwise") { Task { await load(posts.isEmpty ? .reset : .newer) } }
                .disabled(loading)
                .frame(minWidth: 36, minHeight: 36)
        }
        .labelStyle(.iconOnly)
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private var hashtag: String { session.channelHashtag ?? "" }

    private enum Direction { case reset, newer, older }

    private func load(_ direction: Direction) async {
        guard let c = model.client, !searches || !query.isEmpty, !loading || direction == .reset else { return }
        loading = true
        defer { loading = false }
        if direction == .reset { posts = []; older = [:]; newer = [:]; error = nil }
        let query = query
        var received: [Tweet] = []
        var failures: [String] = []
        for (service, name) in [(Service.twitter, account.twitter), (.bluesky, account.bluesky)] {
            guard let name else { continue }
            let cursor = direction == .older ? older[service] : direction == .newer ? newer[service] : nil
            if direction == .older, cursor == nil { continue }
            do {
                let r: TimelineTweetsResult
                switch (service, searches) {
                case (.twitter, true): r = try await c.searchTweets(screenName: name, query: query, cursor: cursor)
                case (.twitter, false): r = try await c.timeline(screenName: name, cursor: cursor)
                case (.bluesky, true): r = try await c.blueskySearch(handle: name, query: query, cursor: cursor)
                case (.bluesky, false): r = try await c.blueskyTimeline(handle: name, cursor: cursor)
                }
                if Task.isCancelled { return }
                guard r.isSuccess else { failures.append(r.detail); older[service] = nil; continue }
                received += r.tweets ?? []
                if direction != .newer {
                    let next = r.olderCursor.map { TimelineCursor($0) }
                    older[service] = next == cursor || r.tweets?.isEmpty != false ? nil : next
                }
                if direction != .older, let n = r.newerCursorID { newer[service] = TimelineCursor(id: n, type: "Top") }
            } catch {
                if Task.isCancelled { return }
                failures.append(error.localizedDescription)
                older[service] = nil
            }
        }
        // 待っている間に検索語を変えていたら、その検索の結果を優先する
        guard query == self.query || !searches else { return }
        var seen = Set<String>()
        posts = (received + posts).filter { seen.insert($0.identityKey).inserted }.sorted { $0.createdAt > $1.createdAt }
        error = failures.isEmpty ? nil : failures.joined(separator: "\n")
        if let error, !posts.isEmpty { session.show(error) }
    }
}

private struct PostRow: View {
    let tweet: Tweet
    let account: SocialAccount
    let onChange: (Tweet) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var media: Media?
    @State private var error: String?

    private struct Media: Identifiable {
        let url: URL
        let isVideo: Bool
        var id: URL { url }
    }

    /// 表示する投稿 (リツイートなら元の投稿)。
    private var shown: Tweet { tweet.retweetedTweet ?? tweet }

    var body: some View {
        let t = shown
        VStack(alignment: .leading, spacing: 6) {
            if tweet.retweetedTweet != nil {
                Label("\(tweet.user.name) さんがリツイート", systemImage: "arrow.2.squarepath").font(.caption2).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 10) {
                RemoteImage(url: URL(string: t.user.iconURL)).frame(width: 36, height: 36).clipShape(.circle)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Text(t.user.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text("@\(t.user.screenName)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(t.createdAt.hourMinuteSecond).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Text(Self.linked(t.text)).font(.callout)
                    mediaView(t)
                    if let q = t.quotedTweet { quote(q) }
                    HStack(spacing: 28) {
                        action("arrow.2.squarepath", "リツイート", t.retweetCount, t.retweeted, .green) { await toggle(repost: true) }
                        action(t.favorited ? "heart.fill" : "heart", "いいね", t.favoriteCount, t.favorited, .pink) { await toggle(repost: false) }
                        if let u = t.webURL {
                            Button { openURL(u) } label: { Image(systemName: "arrow.up.right.square") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("ブラウザで開く")
                        }
                    }
                    .font(.caption)
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                }
            }
        }
        .contextMenu {
            Button("本文をコピー", systemImage: "doc.on.doc") { UIPasteboard.general.string = t.text }
            if let u = t.webURL { ShareLink(item: u) }
        }
        .fullScreenCover(item: $media) { MediaCover(url: $0.url, isVideo: $0.isVideo) }
    }

    /// 本文の URL を押せるようにする。
    private static func linked(_ text: String) -> AttributedString {
        var a = AttributedString(text)
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return a }
        for m in d.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let url = m.url, let r = Range(m.range, in: text), let ar = Range(r, in: a) { a[ar].link = url }
        }
        return a
    }

    @ViewBuilder private func mediaView(_ t: Tweet) -> some View {
        if let urls = t.imageURLs?.compactMap({ URL(string: $0) }), !urls.isEmpty {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: urls.count == 1 ? 1 : 2), spacing: 4) {
                ForEach(urls.prefix(4), id: \.self) { u in
                    Button { media = Media(url: u, isVideo: false) } label: {
                        Color.clear.aspectRatio(16 / 9, contentMode: .fit)
                            .overlay { RemoteImage(url: u) }
                            .clipShape(.rect(cornerRadius: 8))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("画像")
                }
            }
        }
        if let movie = t.movieURL, let url = model.client?.twitterVideoURL(movie) {
            Button("動画を再生", systemImage: "play.rectangle.fill") { media = Media(url: url, isVideo: true) }
                .buttonStyle(.bordered).font(.caption)
        }
    }

    private func quote(_ q: Tweet) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(q.user.name) @\(q.user.screenName)").font(.caption.weight(.semibold)).lineLimit(1)
            Text(q.text).font(.caption).lineLimit(6)
            mediaView(q)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.quaternary, in: .rect(cornerRadius: 10))
    }

    private func action(_ symbol: String, _ label: String, _ count: Int, _ on: Bool, _ color: Color,
                        _ act: @escaping () async -> Void) -> some View {
        Button { Task { await act() } } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                Text(count > 0 ? Format.count(count) : " ").monospacedDigit()
            }
            .frame(minHeight: 28)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(on ? color : .secondary)
        .accessibilityLabel("\(label) \(count)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func toggle(repost: Bool) async {
        guard let c = model.client else { return }
        let before = shown
        var after = before
        let on = repost ? !before.retweeted : !before.favorited
        if repost { after.retweeted = on; after.retweetCount += on ? 1 : -1 } else { after.favorited = on; after.favoriteCount += on ? 1 : -1 }
        let name = before.source == "Bluesky" ? account.bluesky : account.twitter
        guard let name else { return }
        replace(after)
        do {
            let r = before.source == "Bluesky"
                ? try await c.setBlueskyAction(repost ? "repost" : "like", on: before.id, handle: name, on)
                : try await c.setTwitterAction(repost ? "retweet" : "favorite", on: before.id, screenName: name, on)
            error = r.isSuccess ? nil : r.detail
        } catch { self.error = error.localizedDescription }
        if error != nil { replace(before) }
    }

    private func replace(_ t: Tweet) {
        var whole = tweet
        if whole.retweetedTweet != nil { whole.retweetedTweet = t } else { whole = t }
        onChange(whole)
    }
}

/// 投稿の画像や動画を画面いっぱいに出す。
private struct MediaCover: View {
    let url: URL
    let isVideo: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if isVideo { VideoPlayer(player: player) } else { ZoomableImage(url: url) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            Button("閉じる", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.large).padding()
        }
        .onAppear {
            guard isVideo else { return }
            player = AVPlayer(url: url)
            player?.play()
        }
        .onDisappear { player?.pause() }
    }
}

/// つまんで拡大できる画像。
struct ZoomableImage: View {
    let url: URL?
    /// 拡大し始めたときと元に戻したとき。
    var onZoom: (Bool) -> Void = { _ in }
    @State private var scale = 1.0
    @State private var offset = CGSize.zero
    @GestureState private var pinch = 1.0
    @GestureState private var drag = CGSize.zero

    var body: some View {
        RemoteImage(url: url, contentMode: .fit) { ProgressView() }
            .scaleEffect(scale * pinch)
            .offset(x: offset.width + drag.width, y: offset.height + drag.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(MagnifyGesture().updating($pinch) { v, s, _ in s = v.magnification }
                .onEnded { v in
                    withAnimation(.snappy) {
                        scale = min(6, max(1, scale * v.magnification))
                        if scale == 1 { offset = .zero }
                    }
                })
            // 拡大していないときは、前後の画像へのスワイプに譲る
            .simultaneousGesture(DragGesture().updating($drag) { v, s, _ in s = v.translation }
                .onEnded { v in offset.width += v.translation.width; offset.height += v.translation.height },
                isEnabled: scale > 1)
            .onTapGesture(count: 2) {
                withAnimation(.snappy) { scale = scale > 1 ? 1 : 2.5; offset = .zero }
            }
            .onChange(of: scale > 1) { _, z in onZoom(z) }
            .clipped()
            .accessibilityLabel("画像")
    }
}

// MARK: - キャプチャの選択

private struct CapturePicker: View {
    let session: PlayerSession
    @Binding var selected: [UUID]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 6)], spacing: 6) {
                ForEach(session.captures.reversed()) { c in
                    let n = selected.firstIndex(of: c.id)
                    Button {
                        if let n { selected.remove(at: n) } else if selected.count < 4 { selected.append(c.id) }
                        else { session.show("添付できるキャプチャは 4 枚までです") }
                    } label: {
                        Color.clear.aspectRatio(16 / 9, contentMode: .fit)
                            .overlay { Image(uiImage: c.thumbnail).resizable().scaledToFill() }
                            .clipShape(.rect(cornerRadius: 8))
                            .overlay {
                                if let n {
                                    RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 3)
                                    Text("\(n + 1)").font(.headline).foregroundStyle(.white).frame(width: 28, height: 28)
                                        .background(.tint, in: .circle)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(c.date.hourMinuteSecond) のキャプチャ")
                    .accessibilityAddTraits(n != nil ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
        }
        .overlay {
            if session.captures.isEmpty {
                ContentUnavailableView("キャプチャがありません", systemImage: "camera",
                                       description: Text("映像の上のカメラのボタンで撮ると、ここから投稿に添付できます。"))
            }
        }
    }
}

// MARK: - 投稿

private struct PostComposer: View {
    let session: PlayerSession
    let accounts: [SocialAccount]
    let account: SocialAccount
    @Binding var selected: [UUID]
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var hashtags = ""
    @State private var text = ""
    @State private var posting = false
    @State private var editsHashtags = false
    @FocusState private var focused: Bool

    private var channelHashtag: String? { settings.synced.addsChannelHashtag ? session.channelHashtag : nil }
    private var postsToTwitter: Bool { account.twitter != nil && (!account.isLinked || settings.local.postsToTwitter) }
    private var postsToBluesky: Bool { account.bluesky != nil && (!account.isLinked || settings.local.postsToBluesky) }
    private var remaining: Int { TweetText.remaining(text, hashtags: TweetText.normalizeHashtags(hashtags)) }
    private var programKey: String {
        session.video.map { "v\($0.id)" } ?? "\(session.channel?.id ?? "")/\(session.channel?.programPresent?.id ?? "")"
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                TextField("#ハッシュタグ", text: $hashtags)
                    .font(.callout)
                    .foregroundStyle(.tint)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { hashtags = TweetText.normalizeHashtags(hashtags).joined(separator: " ") }
                hashtagMenu
            }
            TextField("いまの気持ちを投稿", text: $text, axis: .vertical).lineLimit(1...5).focused($focused)
            HStack(spacing: 10) {
                accountMenu
                Spacer(minLength: 0)
                Label("\(selected.count)/4", systemImage: "photo").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityLabel("添付したキャプチャ \(selected.count) 枚")
                Text("\(remaining)").font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(remaining <= 0 ? .red : remaining <= 20 ? .orange : .secondary)
                    .accessibilityLabel("残り \(remaining) 文字")
                Button { Task { await post() } } label: {
                    if posting { ProgressView() } else { Label("投稿", systemImage: "paperplane.fill") }
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(posting || remaining < 0 || (text.isEmpty && selected.isEmpty) || !(postsToTwitter || postsToBluesky))
            }
        }
        .padding(12)
        .background(.fill.quaternary, in: .rect(cornerRadius: 18))
        .padding(8)
        .onChange(of: programKey, initial: true) { old, new in
            // 番組やチャンネルが変わったら、設定に応じてハッシュタグを選び直す
            if hashtags.isEmpty || (old != new && settings.synced.resetsHashtagOnProgramChange) { hashtags = channelHashtag ?? "" }
        }
        .sheet(isPresented: $editsHashtags) { SavedHashtagsSheet() }
    }

    private var hashtagMenu: some View {
        Menu {
            ForEach(settings.synced.savedHashtags, id: \.self) { h in
                Button(h) { hashtags = TweetText.normalizeHashtags(h, channelHashtag: channelHashtag).joined(separator: " ") }
            }
            Divider()
            if !hashtags.isEmpty, !settings.synced.savedHashtags.contains(hashtags) {
                Button("いまのハッシュタグを保存", systemImage: "plus") { settings.synced.savedHashtags.append(hashtags) }
            }
            Button("一覧を編集…", systemImage: "pencil") { editsHashtags = true }
        } label: { Image(systemName: "number.square").frame(width: 36, height: 32) }
            .accessibilityLabel("保存したハッシュタグ")
    }

    private var accountMenu: some View {
        Menu {
            Picker("アカウント", selection: Binding(get: { account.id }, set: { settings.local.socialAccount = $0 })) {
                ForEach(accounts) { Text($0.label).tag($0.id) }
            }
            if account.isLinked {
                Picker("投稿先", selection: Binding(get: { postsToTwitter && postsToBluesky ? 0 : postsToTwitter ? 1 : 2 }, set: {
                    settings.local.postsToTwitter = $0 != 2
                    settings.local.postsToBluesky = $0 != 1
                })) {
                    Text("Twitter と Bluesky").tag(0)
                    Text("Twitter のみ").tag(1)
                    Text("Bluesky のみ").tag(2)
                }
            }
        } label: {
            HStack(spacing: 6) {
                RemoteImage(url: URL(string: account.iconURL)).frame(width: 24, height: 24).clipShape(.circle)
                VStack(alignment: .leading, spacing: 0) {
                    Text("@\(account.handle)").font(.caption.weight(.semibold)).lineLimit(1)
                    Text([postsToTwitter ? "Twitter" : nil, postsToBluesky ? "Bluesky" : nil].compactMap { $0 }.joined(separator: " + "))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("投稿するアカウント @\(account.handle)")
    }

    private func post() async {
        guard let c = model.client, !posting else { return }
        posting = true
        defer { posting = false }
        let tags = TweetText.normalizeHashtags(hashtags)
        hashtags = tags.joined(separator: " ")
        let body = TweetText.compose(text, hashtags: tags, position: settings.synced.hashtagPosition)
        let key = ReplyThread.hashtagKey(tags)
        let images = selected.compactMap { id in session.captures.first { $0.id == id } }.map {
            CaptureService.watermark($0.jpeg, text: session.title, position: settings.synced.watermarkPosition)
        }
        var failures: [String] = []
        if postsToTwitter, let name = account.twitter,
           let e = await send("t:\(name)", settings.synced.twitterReplyThreadMode, key, {
               try await c.postTweet(screenName: name, text: body, images: images, replyTo: $0?.lastID)
           }) { failures.append("Twitter: \(e)") }
        if postsToBluesky, let name = account.bluesky,
           let e = await send("b:\(name)", settings.synced.blueskyReplyThreadMode, key, {
               try await c.postBluesky(handle: name, text: body, images: images, replyTo: $0)
           }) { failures.append("Bluesky: \(e)") }
        guard failures.isEmpty else { session.show(failures.joined(separator: "\n")); return }
        text = ""
        selected = []
        focused = false
        session.show("投稿しました")
        if settings.synced.foldsPanelAfterTweet { session.foldRequests += 1 }
    }

    /// 返信としてつなげるかを決めて投稿し、次につなげる先を覚える。失敗したら理由を返す。
    private func send(_ id: String, _ mode: ReplyThreadMode, _ key: String,
                      _ post: (ReplyThread.State?) async throws -> PostTweetResult) async -> String? {
        let state = settings.local.replyThreads[id]
        let decision = ReplyThread.decide(mode: mode, state: state, hashtagKey: key)
        do {
            let r = try await post(decision == .reply ? state : nil)
            guard r.isSuccess else { return r.detail }
            switch decision {
            case .standalone: break
            case .standaloneAndClear: settings.local.replyThreads[id] = nil
            case .startThread, .reply:
                var next = (decision == .reply ? state : nil) ?? ReplyThread.State(startedAt: .now, hashtagKey: key)
                next.lastID = r.tweetID
                next.parentURI = r.postURI
                next.parentCID = r.postCID
                if decision == .startThread { next.rootURI = r.postURI; next.rootCID = r.postCID }
                settings.local.replyThreads[id] = next
            }
            return nil
        } catch { return error.localizedDescription }
    }
}

private struct SavedHashtagsSheet: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var new = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(settings.synced.savedHashtags.indices, id: \.self) { i in
                    TextField("#ハッシュタグ", text: Binding(
                        get: { settings.synced.savedHashtags.indices.contains(i) ? settings.synced.savedHashtags[i] : "" },
                        set: { if settings.synced.savedHashtags.indices.contains(i) { settings.synced.savedHashtags[i] = $0 } }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                .onDelete { settings.synced.savedHashtags.remove(atOffsets: $0) }
                .onMove { settings.synced.savedHashtags.move(fromOffsets: $0, toOffset: $1) }
                HStack {
                    TextField("追加するハッシュタグ", text: $new).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(add)
                    Button("追加", action: add).disabled(new.isEmpty)
                }
            }
            .navigationTitle("ハッシュタグ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("完了", systemImage: "checkmark") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add() {
        let h = TweetText.normalizeHashtags(new).joined(separator: " ")
        if !h.isEmpty, !settings.synced.savedHashtags.contains(h) { settings.synced.savedHashtags.append(h) }
        new = ""
    }
}

import KonomiCore
import PhotosUI
import SwiftUI

/// 視聴中の Twitter / Bluesky: ハッシュタグの検索・タイムライン・投稿 (キャプチャを添付できる)。
struct SocialPanel: View {
    let hashtag: String
    @Environment(AppModel.self) private var model
    @State private var account = ""
    @State private var mode = 0
    @State private var posts: [Tweet] = []
    @State private var error: String?
    @State private var text = ""
    @State private var images: [UIImage] = []
    @State private var picks: [PhotosPickerItem] = []
    @State private var posting = false
    @State private var message: String?

    private enum Account: Hashable { case twitter(String), bluesky(String) }

    private var accounts: [(id: String, label: String)] {
        (model.user?.twitterAccounts ?? []).map { (id: "t:\($0.screenName)", label: "@\($0.screenName)") }
            + (model.user?.blueskyAccounts ?? []).map { (id: "b:\($0.handle)", label: "@\($0.handle) (Bluesky)") }
    }

    var body: some View {
        if accounts.isEmpty {
            ContentUnavailableView("アカウントが連携されていません", systemImage: "at",
                                   description: Text("設定の「Twitter / Bluesky」で連携すると、ここで検索や投稿ができます。"))
        } else {
            VStack(spacing: 0) {
                HStack {
                    Picker("アカウント", selection: $account) {
                        ForEach(accounts, id: \.id) { Text($0.label).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                    Spacer()
                    Picker("表示", selection: $mode) {
                        Text("検索").tag(0)
                        Text("タイムライン").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                .padding(.horizontal)
                List(posts) { t in PostRow(tweet: t).listRowBackground(Color.clear) }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .overlay {
                        if let error { ContentUnavailableView("読み込めませんでした", systemImage: "exclamationmark.triangle", description: Text(error)) }
                        else if posts.isEmpty { ProgressView() }
                    }
                    .refreshable { await load() }
                composer
            }
            .onAppear { if account.isEmpty { account = accounts.first?.id ?? "" } }
            .task(id: "\(account)-\(mode)") { await load() }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !images.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(images.indices, id: \.self) { i in
                            Image(uiImage: images[i]).resizable().scaledToFill().frame(width: 80, height: 45).clipShape(.rect(cornerRadius: 6))
                                .overlay(alignment: .topTrailing) {
                                    Button { images.remove(at: i) } label: { Image(systemName: "xmark.circle.fill") }
                                        .accessibilityLabel("添付を外す")
                                }
                        }
                    }
                }
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: 8) {
                PhotosPicker(selection: $picks, maxSelectionCount: 4, matching: .images) {
                    Image(systemName: "photo").frame(width: 32, height: 32)
                }
                .accessibilityLabel("画像を添付")
                TextField(hashtag.isEmpty ? "投稿する" : "\(hashtag) を付けて投稿", text: $text, axis: .vertical).lineLimit(1...4)
                Button("投稿", systemImage: "paperplane.fill") { Task { await post() } }
                    .labelStyle(.iconOnly)
                    .disabled(text.isEmpty || posting)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
        }
        .padding(8)
        .onChange(of: picks) { _, items in
            Task {
                var out: [UIImage] = []
                for i in items {
                    if let d = try? await i.loadTransferable(type: Data.self), let img = UIImage(data: d) { out.append(img) }
                }
                images = Array((images + out).prefix(4))
                picks = []
            }
        }
    }

    private func load() async {
        guard let c = model.client, !account.isEmpty else { return }
        let name = String(account.dropFirst(2))
        do {
            let r: TimelineTweetsResult
            if account.hasPrefix("t:") {
                r = mode == 0 && !hashtag.isEmpty ? try await c.searchTweets(screenName: name, query: hashtag) : try await c.timeline(screenName: name)
            } else {
                r = mode == 0 && !hashtag.isEmpty ? try await c.blueskySearch(handle: name, query: hashtag) : try await c.blueskyTimeline(handle: name)
            }
            if r.isSuccess { posts = r.tweets ?? []; error = nil } else { error = r.detail }
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    private func post() async {
        guard let c = model.client else { return }
        posting = true
        defer { posting = false }
        let body = text.contains(hashtag) || hashtag.isEmpty ? text : "\(text) \(hashtag)"
        let jpegs = images.compactMap { $0.jpegData(compressionQuality: 0.9) }
        let name = String(account.dropFirst(2))
        do {
            let r = account.hasPrefix("t:") ? try await c.postTweet(screenName: name, text: body, images: jpegs)
                                            : try await c.postBluesky(handle: name, text: body, images: jpegs)
            message = r.isSuccess ? "投稿しました。" : r.detail
            if r.isSuccess { text = ""; images = [] }
        } catch { message = error.localizedDescription }
    }
}

private struct PostRow: View {
    let tweet: Tweet

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RemoteImage(url: URL(string: tweet.user.iconURL)).frame(width: 36, height: 36).clipShape(.circle)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(tweet.user.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text("@\(tweet.user.screenName)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Text(tweet.createdAt.hourMinute).font(.caption2).foregroundStyle(.secondary)
                }
                Text(tweet.text).font(.callout)
                if let urls = tweet.imageURLs, !urls.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(urls.prefix(4), id: \.self) { u in
                            RemoteImage(url: URL(string: u)).aspectRatio(16 / 9, contentMode: .fill)
                                .frame(maxWidth: .infinity).clipShape(.rect(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }
}

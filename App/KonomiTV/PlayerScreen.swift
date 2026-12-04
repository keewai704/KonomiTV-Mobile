import KonomiCore
import SwiftUI

/// 全画面のプレーヤー。ライブも録画番組も libVLC で再生し、映像の下 (横長の画面では横) に情報を出す。
struct PlayerScreen: View {
    let item: PlaybackItem
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var player = VLCPlayer()
    @State private var liveComments = LiveCommentSession()
    @State private var videoComments = VideoCommentFeed()
    @State private var bml = DataBroadcasting()
    @State private var nowPlaying = NowPlayingCenter()
    @State private var captureMessage: String?
    @State private var capturing = false

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let landscape = geo.size.width > geo.size.height
                let fullscreen = landscape && sizeClass == .compact
                // 向きが変わっても映像のビューを作り直さない (AnyLayout は子の同一性を保つ)。
                // 作り直すと libVLC の描画先が付け替えられ、再生が止まる。
                let layout = landscape ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    surface
                        .frame(maxWidth: .infinity, maxHeight: landscape ? .infinity : nil)
                        .frame(height: landscape ? nil : geo.size.width * 9 / 16)
                        .ignoresSafeArea(edges: fullscreen ? .horizontal : [])
                    if !fullscreen {
                        panel.frame(width: landscape ? min(400, geo.size.width * 0.36) : nil)
                    }
                }
            }
            .background(.black)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる", systemImage: "chevron.down") { model.playing = nil }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("キャプチャ", systemImage: "camera") { Task { await capture() } }
                        .disabled(capturing)
                }
            }
            .overlay(alignment: .top) {
                if let captureMessage {
                    Text(captureMessage)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .withRoutes()
        }
        .preferredColorScheme(model.playerMinimized ? nil : .dark)
        .task { await run() }
        // PiP が始まったらプレーヤーを隠す。「アプリに戻る」を使わずに PiP を閉じたら再生も終える。
        .onChange(of: player.isPictureInPictureActive) { _, active in
            if active { model.playerMinimized = true } else if model.playerMinimized { model.playing = nil }
        }
        .onAppear {
            player.onRestoreFromPictureInPicture = { done in
                model.playerMinimized = false
                // プレーヤーが出てから PiP の窓を戻す
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    done()
                }
            }
        }
        .onDisappear {
            player.stop()
            liveComments.stop()
            bml.stop()
            nowPlaying.deactivate()
        }
    }

    @ViewBuilder private var surface: some View {
        switch item {
        case .live(let c):
            PlayerSurface(player: player, comments: liveComments, channel: c.channel, bml: bml,
                          startBML: { startBML(c) }, retry: { start() })
        case .video:
            PlayerSurface(player: player, comments: videoComments, retry: { start() })
        }
    }

    @ViewBuilder private var panel: some View {
        switch item {
        case .video(let p): ScrollView { VideoInfoView(program: p).padding() }
        case .live(let c): LiveInfoView(channel: c, comments: liveComments)
        }
    }

    // MARK: 再生

    private var title: (String, String?) {
        switch item {
        case .live(let c): (c.programPresent?.title ?? c.channel.name, c.channel.name)
        case .video(let p): (p.title, p.channel?.name)
        }
    }

    /// 再生を始め、閉じるまで (録画番組ならサーバーのセッションの維持と再生位置の記録を) 続ける。
    private func run() async {
        guard let c = model.client else { return }
        start()
        nowPlaying.activate(title: title.0, subtitle: title.1, player: player)
        switch item {
        case .live(let ch):
            liveComments.start(channelID: ch.channel.id, client: c, settings: settings)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                nowPlaying.update(title: title.0, subtitle: title.1, player: player)
            }
        case .video(let p):
            let feed = videoComments
            player.onTime = { feed.advance(to: $0) }
            Task { await videoComments.load(videoID: p.id, client: c, settings: settings) }
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if let session = videoSession, OfflineVideoStore.shared.fileURL(for: p.id) == nil {
                    try? await c.keepVideoStreamAlive(p.id, quality: session.quality, sessionID: session.id)
                }
                nowPlaying.update(title: title.0, subtitle: title.1, player: player)
                tick += 1
                if tick % 3 == 0 { savePosition(p) }
            }
            savePosition(p)
        }
    }

    @State private var videoSession: (id: String, quality: String)?

    private func start() {
        guard let c = model.client else { return }
        player.showsCaptions = settings.showsCaptions
        let style = VLCPlayer.CaptionStyle(rounded: settings.captionFontRounded, background: settings.captionBackground)
        switch item {
        case .live(let ch):
            player.open(c.liveStreamURL(displayChannelID: ch.channel.displayChannelID, quality: liveQuality),
                        live: true, captions: style)
        case .video(let p):
            let resume = settings.resumesPlayback ? settings.position(for: p.id).flatMap {
                $0 < p.recordedVideo.duration - 30 ? $0 : nil
            } : nil
            if let file = OfflineVideoStore.shared.fileURL(for: p.id) {
                player.open(file, live: false, captions: style, startAt: resume)
            } else {
                let quality = (NetworkMonitor.shared.isExpensive ? settings.videoQualityCellular : settings.videoQualityWiFi)
                    .path(hevc: settings.preferHEVC)
                let id = UUID().uuidString
                videoSession = (id, quality)
                player.open(c.videoPlaylistURL(p.id, quality: quality, sessionID: id), live: false, captions: style,
                            startAt: resume)
            }
        }
    }

    private func savePosition(_ p: RecordedProgram) {
        if player.time > 5 { settings.recordPlayback(p.id, position: player.time) }
    }

    private var liveQuality: String {
        let q = NetworkMonitor.shared.isExpensive ? settings.liveQualityCellular : settings.liveQualityWiFi
        return q == .original || !settings.preferHEVC ? q.rawValue : q.rawValue + "-hevc"
    }

    private func startBML(_ channel: LiveChannel) {
        guard let c = model.client else { return }
        bml.start(channel: channel.channel, quality: liveQuality, client: c)
    }

    // MARK: キャプチャ

    private func capture() async {
        capturing = true
        defer { capturing = false }
        guard let image = await player.snapshot() else { show("キャプチャできませんでした。"); return }
        switch await CaptureService.save(image, settings: settings, client: model.client) {
        case .saved: show("キャプチャを保存しました")
        case .failed(let m): show(m)
        }
    }

    private func show(_ message: String) {
        withAnimation { captureMessage = message }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation { captureMessage = nil }
        }
    }
}

// MARK: - ライブ

struct LiveInfoView: View {
    let channel: LiveChannel
    let comments: LiveCommentSession
    @Environment(AppModel.self) private var model
    @State private var tab = 1
    @State private var current: LiveChannel?

    var body: some View {
        let ch = current ?? channel
        VStack(spacing: 0) {
            Picker("表示", selection: $tab) {
                Text("番組").tag(0)
                Text("コメント").tag(1)
                Text("ツイート").tag(2)
            }
            .pickerStyle(.segmented)
            .padding([.horizontal, .top])
            switch tab {
            case 0: ScrollView { ProgramInfo(channel: ch).padding() }
            case 2: SocialPanel(hashtag: ChannelHashtag.hashtag(for: ch.channel.name) ?? "")
            default: CommentPanel(session: comments)
            }
        }
        .task(id: channel.id) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                if let c = try? await model.client?.channel(channel.id) { current = c }
            }
        }
    }
}

private struct ProgramInfo: View {
    let channel: LiveChannel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ChannelLogo(channel: channel.channel, height: 28)
                Text("\(channel.channel.numberLabel)  \(channel.channel.name)")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                ViewerCount(count: channel.viewerCount)
            }
            if let p = channel.programPresent {
                Text(p.title).font(.title3.bold())
                Text(p.timeRange).font(.subheadline).foregroundStyle(.secondary)
                ProgramProgress(program: p)
                ProgramDescription(description: p.description, detail: p.detail, genres: p.genres)
            }
            if let n = channel.programFollowing {
                Divider()
                Text("次の番組").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Text("\(n.timeRange)  \(n.title)").font(.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

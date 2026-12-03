import AVKit
import KonomiCore
import SwiftUI

/// 全画面のプレーヤー。録画番組は映像の下 (横長の画面では横) に番組情報を出す。
struct PlayerScreen: View {
    let item: PlaybackItem
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var comments = LiveCommentSession()
    @State private var livePlayer = LivePlayer()
    @State private var bml = DataBroadcasting()
    @State private var video = VideoSession()
    @State private var captureMessage: String?
    @State private var capturing = false
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let landscape = geo.size.width > geo.size.height
                if landscape && sizeClass == .compact {
                    player.ignoresSafeArea(edges: .horizontal)
                } else if landscape {
                    HStack(spacing: 0) {
                        player.frame(maxHeight: .infinity)
                        panel
                            .frame(width: min(400, geo.size.width * 0.36))
                    }
                } else {
                    VStack(spacing: 0) {
                        player.aspectRatio(16 / 9, contentMode: .fit)
                        panel
                    }
                }
            }
            .background(.black)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる", systemImage: "chevron.down") { dismiss() }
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
        .preferredColorScheme(.dark)
        .task {
            switch item {
            case .live(let c): startLive(c)
            case .video(let p):
                if let c = model.client { await video.run(program: p, client: c, settings: settings) }
            }
        }
        .onDisappear {
            livePlayer.stop()
            comments.stop()
            bml.stop()
        }
    }

    private func capture() async {
        capturing = true
        defer { capturing = false }
        let image: UIImage?
        switch item {
        case .live: image = await livePlayer.snapshot()
        case .video: image = video.grabber.grab(at: video.player.currentTime())
        }
        guard let image else { show("キャプチャできませんでした。"); return }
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

    private func startBML(_ channel: LiveChannel) {
        guard let c = model.client else { return }
        bml.start(channel: channel.channel, quality: liveQuality, client: c)
    }

    private var liveQuality: String {
        let q = NetworkMonitor.shared.isExpensive ? settings.liveQualityCellular : settings.liveQualityWiFi
        return q == .original || !settings.preferHEVC ? q.rawValue : q.rawValue + "-hevc"
    }

    private func startLive(_ channel: LiveChannel) {
        guard let c = model.client else { return }
        let quality = liveQuality
        livePlayer.showsCaptions = settings.showsCaptions
        livePlayer.play(c.liveStreamURL(displayChannelID: channel.channel.displayChannelID, quality: quality),
                        captionFontRounded: settings.captionFontRounded, captionBackground: settings.captionBackground)
        comments.start(channelID: channel.channel.id, client: c, settings: settings)
        NowPlaying.update(title: channel.programPresent?.title ?? channel.channel.name, subtitle: channel.channel.name, duration: nil)
    }

    @ViewBuilder private var player: some View {
        switch item {
        case .video: VideoPlayerView(session: video)
        case .live(let c):
            LivePlayerView(channel: c, player: livePlayer, comments: comments, bml: bml, startBML: { startBML(c) }) {
                startLive(c)
            }
        }
    }

    @ViewBuilder private var panel: some View {
        switch item {
        case .video(let p): ScrollView { VideoInfoView(program: p).padding() }
        case .live(let c): LiveInfoView(channel: c, comments: comments)
        }
    }
}

// MARK: - 録画番組

/// 録画番組の再生を受け持つ。画面の回転で映像のビューが作り直されても続くよう、プレーヤー画面が持つ。
@Observable
final class VideoSession {
    let player = AVPlayer()
    let grabber = VideoFrameGrabber()
    let comments = VideoCommentFeed()
    private(set) var error: String?

    func run(program: RecordedProgram, client: APIClient, settings: AppSettings) async {
        let quality = (NetworkMonitor.shared.isExpensive ? settings.videoQualityCellular : settings.videoQualityWiFi)
            .path(hevc: settings.preferHEVC)
        let session = UUID().uuidString
        let offline = OfflineVideoStore.shared.playlistURL(for: program.id)
        let asset: AVURLAsset
        if let offline {
            asset = AVURLAsset(url: offline)
        } else {
            var headers: [String: String] = [:]
            if let t = client.token { headers["Authorization"] = "Bearer \(t)" }
            asset = AVURLAsset(url: client.videoPlaylistURL(program.id, quality: quality, sessionID: session),
                               options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        }
        let item = AVPlayerItem(asset: asset)
        grabber.attach(to: item)
        player.replaceCurrentItem(with: item)
        if settings.resumesPlayback, let pos = settings.position(for: program.id), pos < program.recordedVideo.duration - 30 {
            await player.seek(to: CMTime(seconds: pos, preferredTimescale: 600))
        }
        player.play()
        Task { await comments.load(videoID: program.id, client: client, settings: settings) }
        let feed = comments
        let observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { t in
            MainActor.assumeIsolated { feed.advance(to: t.seconds) }
        }
        defer {
            player.removeTimeObserver(observer)
            savePosition(program.id, settings: settings)
            player.pause()
        }
        NowPlaying.update(title: program.title, subtitle: program.channel?.name, duration: program.recordedVideo.duration)

        // サーバーのセッションを維持しつつ、再生位置を記録する
        var tick = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            if item.status == .failed { error = item.error?.localizedDescription }
            if offline == nil {
                try? await client.keepVideoStreamAlive(program.id, quality: quality, sessionID: session)
            }
            tick += 1
            if tick % 3 == 0 { savePosition(program.id, settings: settings) }
        }
    }

    private func savePosition(_ id: Int, settings: AppSettings) {
        let t = player.currentTime().seconds
        if t.isFinite, t > 5 { settings.recordPlayback(id, position: t) }
    }
}

struct VideoPlayerView: View {
    let session: VideoSession

    var body: some View {
        SystemPlayer(player: session.player)
            .overlay { CommentOverlay(session: session.comments).padding(.vertical, 40) }
            .overlay {
                if let error = session.error {
                    ContentUnavailableView("再生できません", systemImage: "exclamationmark.triangle", description: Text(error))
                }
            }
    }
}

/// AVPlayerViewController をそのまま使う (PiP・AirPlay・字幕の操作も標準のもの)。
struct SystemPlayer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.updatesNowPlayingInfoCenter = true
        vc.view.backgroundColor = .black
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
    }
}

enum NowPlaying {
    static func update(title: String, subtitle: String?, duration: Double?) {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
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

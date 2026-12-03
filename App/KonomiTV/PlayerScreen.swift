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
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .withRoutes()
        }
        .preferredColorScheme(.dark)
        .task {
            if case .live(let c) = item { startLive(c) }
        }
        .onDisappear {
            livePlayer.stop()
            comments.stop()
        }
    }

    private func startLive(_ channel: LiveChannel) {
        guard let c = model.client else { return }
        let q = NetworkMonitor.shared.isExpensive ? settings.liveQualityCellular : settings.liveQualityWiFi
        let quality = q == .original || !settings.preferHEVC ? q.rawValue : q.rawValue + "-hevc"
        livePlayer.play(c.liveStreamURL(displayChannelID: channel.channel.displayChannelID, quality: quality))
        comments.start(channelID: channel.channel.id, client: c, settings: settings)
        NowPlaying.update(title: channel.programPresent?.title ?? channel.channel.name, subtitle: channel.channel.name, duration: nil)
    }

    @ViewBuilder private var player: some View {
        switch item {
        case .video(let p): VideoPlayerView(program: p)
        case .live(let c): LivePlayerView(channel: c, player: livePlayer, comments: comments) { startLive(c) }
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

struct VideoPlayerView: View {
    let program: RecordedProgram
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var player = AVPlayer()
    @State private var error: String?

    var body: some View {
        SystemPlayer(player: player)
            .overlay {
                if let error {
                    ContentUnavailableView("再生できません", systemImage: "exclamationmark.triangle", description: Text(error))
                }
            }
            .task(id: program.id) { await play() }
            .onDisappear { savePosition(); player.pause() }
    }

    private func play() async {
        guard let c = model.client else { return }
        let quality = (NetworkMonitor.shared.isExpensive ? settings.videoQualityCellular : settings.videoQualityWiFi)
            .path(hevc: settings.preferHEVC)
        let session = UUID().uuidString
        let asset: AVURLAsset
        if let local = OfflineVideoStore.shared.playlistURL(for: program.id) {
            asset = AVURLAsset(url: local)
        } else {
            var headers: [String: String] = [:]
            if let t = c.token { headers["Authorization"] = "Bearer \(t)" }
            asset = AVURLAsset(url: c.videoPlaylistURL(program.id, quality: quality, sessionID: session),
                               options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        }
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        if settings.resumesPlayback, let pos = settings.position(for: program.id), pos < program.recordedVideo.duration - 30 {
            await player.seek(to: CMTime(seconds: pos, preferredTimescale: 600))
        }
        player.play()
        NowPlaying.update(title: program.title, subtitle: program.channel?.name, duration: program.recordedVideo.duration)

        // セッションを維持しつつ、再生位置を記録する
        var tick = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            if item.status == .failed { error = item.error?.localizedDescription }
            if OfflineVideoStore.shared.playlistURL(for: program.id) == nil {
                try? await c.keepVideoStreamAlive(program.id, quality: quality, sessionID: session)
            }
            tick += 1
            if tick % 3 == 0 { savePosition() }
        }
    }

    private func savePosition() {
        let t = player.currentTime().seconds
        if t.isFinite, t > 5 { settings.recordPlayback(program.id, position: t) }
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
            }
            .pickerStyle(.segmented)
            .padding([.horizontal, .top])
            if tab == 0 {
                ScrollView { ProgramInfo(channel: ch).padding() }
            } else {
                CommentPanel(session: comments)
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

import KonomiCore
import MediaPlayer
import Observation
import SwiftUI
import UIKit
import VLCKit

/// ライブも録画番組も libVLC で再生する。字幕 (libaribcaption)・音声の切り替え・PiP もここで扱う。
@Observable
final class VLCPlayer {
    enum State: Equatable { case idle, loading, playing, paused, ended, failed(String) }

    private(set) var state: State = .idle
    /// 秒。
    private(set) var time: Double = 0
    private(set) var length: Double = 0
    private(set) var isSeekable = false
    private(set) var isLive = false
    private(set) var audioTracks: [String] = []
    private(set) var selectedAudio = 0
    private(set) var hasCaptions = false
    private(set) var isPictureInPictureActive = false
    var showsCaptions = false { didSet { applyCaptions() } }
    var isMuted = false { didSet { player.audio?.isMuted = isMuted } }
    var rate: Float = 1 { didSet { player.rate = rate } }

    /// 再生位置が進むたびに呼ぶ (コメントの過去ログ用)。
    @ObservationIgnored var onTime: ((Double) -> Void)?
    /// PiP の「アプリに戻る」で呼ぶ。プレーヤーを出してから引数の関数を呼ぶ。
    @ObservationIgnored var onRestoreFromPictureInPicture: ((@escaping @Sendable () -> Void) -> Void)?

    @ObservationIgnored let view = PlayerDrawableView()
    @ObservationIgnored private let player: VLCMediaPlayer
    @ObservationIgnored private let proxy = VLCPlayerDelegate()
    @ObservationIgnored private var pendingSeek: Double?

    private static let library: VLCLibrary = {
        let l = VLCLibrary(options: ["--no-video-title-show", "--no-snapshot-preview"])
        l.setHumanReadableName("KonomiTV", withHTTPUserAgent: "KonomiTV")
        return l
    }()

    init() {
        player = VLCMediaPlayer(library: Self.library)
        player.drawable = view
        player.minimalTimePeriod = 250_000
        player.timeChangeUpdateInterval = 0.25
        proxy.onState = { [weak self] s in self?.update(s) }
        proxy.onTime = { [weak self] ms in self?.timeChanged(ms) }
        proxy.onLength = { [weak self] ms in self?.length = Double(ms) / 1000 }
        player.delegate = proxy

        let pip = view.pipMedia
        pip.setAllowsAutomaticPictureInPicture(true)
        pip.onPlay = { [weak self] in Task { @MainActor in self?.play() } }
        pip.onPause = { [weak self] in Task { @MainActor in self?.pause() } }
        pip.onSeek = { [weak self] ms in Task { @MainActor in self?.jump(by: Double(ms) / 1000) } }
        pip.onStateChange = { [weak self] on in Task { @MainActor in self?.isPictureInPictureActive = on } }
        pip.onRestore = { [weak self] done in
            Task { @MainActor in
                if let restore = self?.onRestoreFromPictureInPicture { restore { done(true) } } else { done(true) }
            }
        }
    }

    struct CaptionStyle {
        var rounded = true
        var background = false
    }

    /// `startAt` は録画番組の再生を始める位置 (秒)。
    func open(_ url: URL, live: Bool, captions: CaptionStyle, startAt: Double? = nil) {
        state = .loading
        isLive = live
        time = 0
        length = 0
        pendingSeek = startAt.flatMap { $0 > 1 ? $0 : nil }
        guard let media = VLCMedia(url: url) else { state = .failed("URL を開けません。"); return }
        media.addOption(":avcodec-hw=any")
        media.addOption(":network-caching=\(live ? 1500 : 1000)")
        if live { media.addOption(":live-caching=1500") }
        // 字幕は libaribcaption で描く
        media.addOption(":aribcaption-font=\(captions.rounded ? "Hiragino Maru Gothic ProN" : "Hiragino Sans")")
        if !captions.background { media.addOption(":aribcaption-ignore-background") }
        player.media = media
        player.play()
    }

    func play() { player.play() }
    func pause() { if player.canPause { player.pause() } }
    func togglePause() { player.isPlaying ? pause() : play() }
    func stop() {
        player.stop()
        state = .idle
    }

    func seek(to seconds: Double) {
        guard isSeekable else { return }
        let t = min(max(seconds, 0), max(length - 1, 0))
        player.time = VLCTime(int: Int32(clamping: Int((t * 1000).rounded())))
        time = t
        view.pipMedia.invalidatePlaybackState()
    }

    func jump(by seconds: Double) { seek(to: time + seconds) }

    func selectAudio(_ index: Int) {
        let tracks = player.audioTracks
        guard tracks.indices.contains(index) else { return }
        tracks[index].isSelectedExclusively = true
        selectedAudio = index
    }

    func startPictureInPicture() { view.pipMedia.startPictureInPicture() }
    func stopPictureInPicture() { view.pipMedia.stopPictureInPicture() }
    var canPictureInPicture: Bool { view.pipMedia.hasWindowController }

    /// libVLC に静止画を書かせて読み込む (書き終わりを待つ)。
    func snapshot() async -> UIImage? {
        let path = FileManager.default.temporaryDirectory.appending(path: "snapshot-\(UUID().uuidString).png").path
        player.saveVideoSnapshot(at: path, withWidth: 0, andHeight: 0)
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            if let img = UIImage(contentsOfFile: path) {
                try? FileManager.default.removeItem(atPath: path)
                return img
            }
        }
        return nil
    }

    private func applyCaptions() {
        if showsCaptions, let t = player.textTracks.first { t.isSelectedExclusively = true }
        else { player.deselectAllTextTracks() }
    }

    private func timeChanged(_ ms: Double) {
        time = ms / 1000
        if !isSeekable && player.isSeekable { isSeekable = true }
        if let s = pendingSeek, isSeekable, length > 0 {
            pendingSeek = nil
            seek(to: s)
        }
        onTime?(time)
        syncPictureInPicture()
    }

    private func update(_ s: VLCMediaPlayerState) {
        switch s {
        case .playing:
            state = .playing
            isSeekable = player.isSeekable
            audioTracks = player.audioTracks.enumerated().map { i, t in
                t.trackName.isEmpty ? (i == 0 ? "主音声" : "副音声") : t.trackName
            }
            hasCaptions = !player.textTracks.isEmpty
            applyCaptions()
        case .paused: state = .paused
        case .error: state = .failed("再生できませんでした。")
        case .stopped:
            if state == .loading { state = .failed(isLive ? "放送を受信できませんでした。" : "再生できませんでした。") }
            else if state == .playing { state = .ended }
        default: break
        }
        syncPictureInPicture()
        view.pipMedia.invalidatePlaybackState()
    }

    private func syncPictureInPicture() {
        let changed = view.pipMedia.update(time: time, length: isLive ? 0 : length,
                                           isPlaying: state == .playing, isSeekable: isSeekable && !isLive)
        if changed { view.pipMedia.invalidatePlaybackState() }
    }
}

nonisolated final class VLCPlayerDelegate: NSObject, VLCMediaPlayerDelegate, @unchecked Sendable {
    var onState: (@MainActor (VLCMediaPlayerState) -> Void)?
    var onTime: (@MainActor (Double) -> Void)?
    var onLength: (@MainActor (Int64) -> Void)?

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        let f = onState
        Task { @MainActor in f?(newState) }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        let ms = (aNotification.object as? VLCMediaPlayer)?.time.value?.doubleValue ?? 0
        let f = onTime
        Task { @MainActor in f?(ms) }
    }

    func mediaPlayerLengthChanged(_ length: Int64) {
        let f = onLength
        Task { @MainActor in f?(length) }
    }
}

/// libVLC の描画先を SwiftUI に置く。回転などでビューが作り直されても同じ描画先を付け替える。
struct VLCSurface: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .black
        // libVLC の映像ビューはタップを自前の認識器で取る。SwiftUI 側のタップ (操作の表示) に渡すため触れさせない。
        host.isUserInteractionEnabled = false
        view.frame = host.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(view)
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {
        if view.superview !== host {
            view.frame = host.bounds
            host.addSubview(view)
        }
    }
}

// MARK: - 映像と操作

/// 映像・コメント・データ放送・操作を重ねる。ライブと録画番組で共通。
struct PlayerSurface: View {
    let player: VLCPlayer
    let comments: any CommentSource
    var channel: Channel?
    var bml: DataBroadcasting?
    var startBML: () -> Void = {}
    var retry: () -> Void
    @Environment(AppSettings.self) private var settings
    @State private var showsControls = true
    @State private var showsRemote = false
    @State private var hideTask: Task<Void, Never>?
    @State private var scrub: Double?

    var body: some View {
        ZStack {
            GeometryReader { geo in
                // データ放送が映像の位置を決めているときは、その矩形に映像を収める
                let r = bml?.state == .visible ? bml?.videoRect : nil
                VLCSurface(view: player.view)
                    .frame(width: geo.size.width * (r?.width ?? 1), height: geo.size.height * (r?.height ?? 1))
                    .offset(x: geo.size.width * (r?.minX ?? 0), y: geo.size.height * (r?.minY ?? 0))
                    .onChange(of: geo.size, initial: true) { _, size in bml?.resize(size) }
            }
            if let bml {
                DataBroadcastingLayer(controller: bml)
                    .opacity(bml.state == .visible ? 1 : 0)
                    .allowsHitTesting(false)
            }
            CommentOverlay(session: comments)
            status
            if showsControls { controls.transition(.opacity) }
        }
        .contentShape(.rect)
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.2)) { showsControls.toggle() }
            scheduleHide()
        }
        .onAppear { scheduleHide() }
        .sheet(isPresented: $showsRemote) { if let bml { RemoteControlSheet(controller: bml) } }
    }

    @ViewBuilder private var status: some View {
        switch player.state {
        case .loading, .idle:
            VStack(spacing: 12) {
                if let channel { ChannelLogo(channel: channel, height: 40) }
                ProgressView().tint(.white)
            }
        case .failed(let m):
            ContentUnavailableView {
                Label("再生できません", systemImage: "exclamationmark.triangle")
            } description: { Text(m) } actions: {
                Button("再試行", action: retry).buttonStyle(.glass)
            }
        default:
            EmptyView()
        }
    }

    private var controls: some View {
        ZStack {
            Color.black.opacity(0.25).allowsHitTesting(false)
            HStack(spacing: 36) {
                if !player.isLive {
                    Button { player.jump(by: -10); scheduleHide() } label: {
                        Image(systemName: "gobackward.10").font(.title2).frame(width: 52, height: 52)
                    }
                    .accessibilityLabel("10 秒戻す")
                }
                Button { player.togglePause(); scheduleHide() } label: {
                    Image(systemName: player.state == .paused ? "play.fill" : "pause.fill")
                        .font(.largeTitle).frame(width: 72, height: 72)
                }
                .accessibilityLabel(player.state == .paused ? "再生" : "一時停止")
                if !player.isLive {
                    Button { player.jump(by: 30); scheduleHide() } label: {
                        Image(systemName: "goforward.30").font(.title2).frame(width: 52, height: 52)
                    }
                    .accessibilityLabel("30 秒送る")
                }
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            VStack {
                Spacer()
                bottomBar
            }
        }
        .foregroundStyle(.white)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if !player.isLive && player.length > 0 {
                HStack(spacing: 8) {
                    Text(Format.clock(scrub ?? player.time)).monospacedDigit()
                    Slider(value: Binding(get: { scrub ?? player.time }, set: { scrub = $0 }),
                           in: 0...max(player.length, 1)) { editing in
                        if !editing, let s = scrub { player.seek(to: s); scrub = nil }
                        scheduleHide(paused: editing)
                    }
                    .accessibilityLabel("再生位置")
                    Text(Format.clock(player.length)).monospacedDigit()
                }
                .font(.caption)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)
            } else {
                Spacer()
            }
            GlassEffectContainer {
                HStack(spacing: 2) {
                    iconButton(player.showsCaptions ? "captions.bubble.fill" : "captions.bubble",
                               player.showsCaptions ? "字幕を隠す" : "字幕を表示") { player.showsCaptions.toggle() }
                    iconButton(settings.showsComments ? "text.bubble.fill" : "text.bubble",
                               settings.showsComments ? "コメントを隠す" : "コメントを表示") { settings.showsComments.toggle() }
                    if player.audioTracks.count > 1 {
                        Menu {
                            ForEach(player.audioTracks.indices, id: \.self) { i in
                                Button { player.selectAudio(i) } label: {
                                    if i == player.selectedAudio { Label(player.audioTracks[i], systemImage: "checkmark") }
                                    else { Text(player.audioTracks[i]) }
                                }
                            }
                        } label: { Image(systemName: "waveform").frame(width: 36, height: 36) }
                        .accessibilityLabel("音声")
                    }
                    if !player.isLive {
                        Menu {
                            Picker("再生速度", selection: Binding(get: { player.rate }, set: { player.rate = $0 })) {
                                ForEach([0.75, 1, 1.25, 1.5, 2] as [Float], id: \.self) { r in
                                    Text(r == 1 ? "標準" : "\(r.formatted())×").tag(r)
                                }
                            }
                        } label: { Image(systemName: "gauge.with.dots.needle.67percent").frame(width: 36, height: 36) }
                        .accessibilityLabel("再生速度")
                    }
                    if let bml, settings.dataBroadcastingEnabled, player.isLive {
                        Button {
                            if bml.state == .off { startBML() } else { bml.press("d") }
                            scheduleHide()
                        } label: {
                            Group {
                                if bml.state == .loading { ProgressView() } else { Text("d").font(.headline) }
                            }
                            .frame(width: 36, height: 36)
                        }
                        .accessibilityLabel("データ放送")
                        if bml.state == .visible {
                            iconButton("av.remote", "リモコン") { showsRemote = true }
                        }
                    }
                    iconButton("pip.enter", "ピクチャ・イン・ピクチャ") { player.startPictureInPicture() }
                }
                .padding(.horizontal, 6)
                .glassEffect(.regular, in: .capsule)
            }
        }
        .padding(12)
    }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleHide()
        } label: {
            Image(systemName: symbol).frame(width: 36, height: 36)
        }
        .accessibilityLabel(label)
    }

    private func scheduleHide(paused: Bool = false) {
        hideTask?.cancel()
        guard !paused else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, player.state == .playing { withAnimation { showsControls = false } }
        }
    }
}

// MARK: - コントロールセンターとロック画面

/// 再生中の番組をロック画面に出し、リモコン操作を受ける。
final class NowPlayingCenter {
    private var targets: [Any] = []

    func activate(title: String, subtitle: String?, player: VLCPlayer) {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let c = MPRemoteCommandCenter.shared()
        deactivate()
        targets = [
            c.playCommand.addTarget { _ in MainActor.assumeIsolated { player.play() }; return .success },
            c.pauseCommand.addTarget { _ in MainActor.assumeIsolated { player.pause() }; return .success },
            c.togglePlayPauseCommand.addTarget { _ in MainActor.assumeIsolated { player.togglePause() }; return .success },
            c.skipBackwardCommand.addTarget { _ in MainActor.assumeIsolated { player.jump(by: -10) }; return .success },
            c.skipForwardCommand.addTarget { _ in MainActor.assumeIsolated { player.jump(by: 30) }; return .success },
            c.changePlaybackPositionCommand.addTarget { e in
                guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
                let t = e.positionTime
                MainActor.assumeIsolated { player.seek(to: t) }
                return .success
            },
        ]
        c.skipBackwardCommand.preferredIntervals = [10]
        c.skipForwardCommand.preferredIntervals = [30]
        update(title: title, subtitle: subtitle, player: player)
    }

    func update(title: String, subtitle: String?, player: VLCPlayer) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyIsLiveStream: player.isLive,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.time,
            MPNowPlayingInfoPropertyPlaybackRate: player.state == .playing ? Double(player.rate) : 0,
        ]
        if let subtitle { info[MPMediaItemPropertyArtist] = subtitle }
        if !player.isLive, player.length > 0 { info[MPMediaItemPropertyPlaybackDuration] = player.length }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        let c = MPRemoteCommandCenter.shared()
        for cmd in [c.skipBackwardCommand, c.skipForwardCommand, c.changePlaybackPositionCommand] as [MPRemoteCommand] {
            cmd.isEnabled = !player.isLive
        }
    }

    func deactivate() {
        let c = MPRemoteCommandCenter.shared()
        for t in targets {
            for cmd in [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.skipBackwardCommand,
                        c.skipForwardCommand, c.changePlaybackPositionCommand] as [MPRemoteCommand] {
                cmd.removeTarget(t)
            }
        }
        targets = []
    }
}

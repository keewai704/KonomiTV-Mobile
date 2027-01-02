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
    /// 開いてから映像を 1 枚でも描いたか。libVLC は映像が出る前から「再生中」になる。
    private(set) var hasPicture = false
    /// 位置を動かしてから、その場面の映像が出るまで。
    private(set) var isSeeking = false
    private(set) var isLive = false
    private(set) var audioTracks: [String] = []
    private(set) var selectedAudio = 0
    private(set) var hasCaptions = false
    private(set) var hasSuperimpose = false
    private(set) var isPictureInPictureActive = false
    var showsCaptions = false { didSet { applyCaptions() } }
    var showsSuperimpose = false { didSet { applyCaptions() } }
    var isMuted = false { didSet { player.audio?.isMuted = isMuted } }
    /// 0〜200 %
    var volume: Int32 = 100 { didSet { player.audio?.volume = volume } }
    var rate: Float = 1 { didSet { player.rate = rate } }

    /// 再生位置が進むたびに呼ぶ (コメントの過去ログ用)。
    @ObservationIgnored var onTime: ((Double) -> Void)?
    /// PiP の「アプリに戻る」で呼ぶ。プレーヤーを出してから引数の関数を呼ぶ。
    @ObservationIgnored var onRestoreFromPictureInPicture: ((@escaping @Sendable () -> Void) -> Void)?

    @ObservationIgnored let view = PlayerDrawableView()
    @ObservationIgnored private let player: VLCMediaPlayer
    @ObservationIgnored private let proxy = VLCPlayerDelegate()
    @ObservationIgnored private var pendingSeek: Double?
    @ObservationIgnored private var textTrackIDs: [String] = []
    @ObservationIgnored private var audioTrackIDs: [String] = []
    /// 動かした先と、動かしたときに描き終えていた枚数。
    @ObservationIgnored private var seekTarget = 0.0
    @ObservationIgnored private var seekPictures = 0
    @ObservationIgnored private var seekedAt = ContinuousClock.now
    /// libVLC に頼んで、まだ移り終えていない位置。
    @ObservationIgnored private var requestedSeek: Double?
    @ObservationIgnored private var seekRetries = 0
    @ObservationIgnored private var seekTask: Task<Void, Never>?
    @ObservationIgnored private var openedAt = ContinuousClock.now
    /// 最後に見た枚数と、それが増えた時刻。
    @ObservationIgnored private var lastPictures = 0
    @ObservationIgnored private var progressedAt = ContinuousClock.now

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
        proxy.onTracks = { [weak self] in self?.updateTracks() }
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
        /// WebUI のフォント名。iOS にはないので、近い書体で描く。
        var font = "Windows TV MaruGothic"
        var bordered = true
        var background = false

        var isRounded: Bool { ["Maru", "Rounded", "Rd S"].contains { font.contains($0) } }
    }

    /// 次の映像を開く準備の間、読み込み中にする。
    func prepare() {
        state = .loading
        openedAt = .now
        hasPicture = false
        isSeeking = false
    }

    /// `startAt` は録画番組の再生を始める位置 (秒)。`buffer` は先読みの長さ (ミリ秒)。
    func open(_ url: URL, live: Bool, captions: CaptionStyle, buffer: Int, startAt: Double? = nil) {
        state = .loading
        openedAt = .now
        isLive = live
        time = 0
        length = 0
        isSeekable = false
        hasPicture = false
        isSeeking = false
        hasCaptions = false
        hasSuperimpose = false
        audioTracks = []
        selectedAudio = 0
        audioTrackIDs = []
        textTrackIDs = []
        seekTask?.cancel()
        requestedSeek = nil
        seekRetries = 0
        pendingSeek = startAt.flatMap { $0 > 1 ? $0 : nil }
        guard let media = VLCMedia(url: url) else { state = .failed("URL を開けません。"); return }
        media.addOption(":avcodec-hw=any")
        media.addOption(":network-caching=\(buffer)")
        if live { media.addOption(":live-caching=\(buffer)") }
        // 字幕の ID を日本の放送の決まりで読む
        if !live { media.addOption(":ts-standard=arib") }
        // 古い版で保存した番組には PCR がなく、libVLC は音声の時刻で代用する。音声は映像より先に並ぶので、その分だけ基準を遅らせる
        if url.isFileURL { media.addOption(":ts-generated-pcr-offset=6000") }
        // 字幕は libaribcaption で描く
        media.addOption(":aribcaption-font=\(captions.isRounded ? "Hiragino Maru Gothic ProN" : "Hiragino Sans")")
        if !captions.background { media.addOption(":aribcaption-ignore-background") }
        if captions.bordered { media.addOption(":aribcaption-force-stroke-text") }
        rate = 1
        player.media = media
        player.play()
    }

    func play() { player.play() }
    func pause() { if player.canPause { player.pause() } }
    /// 読み込みの間は libVLC の isPlaying が false になるので、画面に出している状態で決める。
    func togglePause() { state == .playing ? pause() : play() }
    func stop() {
        player.stop()
        state = .idle
    }

    func seek(to seconds: Double, immediately: Bool = false) {
        guard isSeekable else { return }
        let t = min(max(seconds, 0), max(length - 1, 0))
        time = t
        seekTarget = t
        // 止めている間は時刻の通知が来ないので、待っている表示を出さない
        if state == .playing { isSeeking = true }
        // 続けて動かしたときは、最後の位置だけを頼む
        seekTask?.cancel()
        seekTask = Task {
            if !immediately { try? await Task.sleep(for: .milliseconds(300)) }
            if !Task.isCancelled { requestSeek() }
        }
        view.pipMedia.invalidatePlaybackState()
    }

    /// libVLC は、前に頼んだ位置へ移り終えるまでに頼んだ分を捨てる。移り終えてから最後の位置を頼む。
    private func requestSeek() {
        guard requestedSeek == nil || state != .playing else { return }
        requestedSeek = seekTarget
        seekPictures = pictures
        seekedAt = .now
        // VLCKit は 0 を「時刻なし」と見なして動かさない
        player.time = VLCTime(int: max(1, Int32(clamping: Int((seekTarget * 1000).rounded()))))
    }

    /// 再生中なのに映像が進まなくなったか。数秒ごとに呼ぶ。
    func isStuck() -> Bool {
        let n = pictures
        // アプリが裏にある間は描かれない。最後の数秒は映像が先に終わることがある
        let drawing = state == .playing && hasPicture && n > 0 && UIApplication.shared.applicationState == .active
            && (isLive || time < length - 10)
        if drawing, !isSeeking { view.flushIfFrozen() }
        if !drawing || n != lastPictures {
            lastPictures = n
            progressedAt = .now
            return false
        }
        // 位置を動かした直後は、サーバーが変換を始めるまで待つ
        let since = isSeeking ? max(progressedAt, seekedAt) : progressedAt
        return since.duration(to: .now) > .seconds(isSeeking ? 25 : 14)
    }

    private var pictures: Int { Int(player.media?.statistics.displayedPictures ?? 0) }

    /// 動かした直後は、前の場面の時刻や途中の値が届く。動かした先の映像が出るまで、時刻は動かした先のままにする。
    private func finishSeek(at t: Double) -> Bool {
        guard let requested = requestedSeek else { return false }
        let waited = seekedAt.duration(to: .now), shown = pictures - seekPictures
        let arrived = abs(t - requested) < 20 && shown > 2 && waited > .milliseconds(400)
        // 別の位置で再生が続いているなら、頼んだ分が捨てられている
        let missed = !arrived && abs(t - requested) >= 20 && shown > 60 && waited > .seconds(3)
        guard arrived || missed || waited > .seconds(45) else { return false }
        requestedSeek = nil
        if abs(seekTarget - requested) > 0.5 || missed, seekRetries < 3 {
            if missed { seekRetries += 1 }
            requestSeek()
            return false
        }
        seekRetries = 0
        isSeeking = false
        view.flushPictures()
        return true
    }

    func jump(by seconds: Double) { seek(to: time + seconds) }

    func selectAudio(_ index: Int) {
        let tracks = player.audioTracks
        guard tracks.indices.contains(index) else { return }
        tracks[index].isSelectedExclusively = true
        selectedAudio = index
        audioTrackIDs = tracks.map(\.trackId)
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

    /// 字幕を消してから撮る。消した字幕は、次の字幕が届くまで戻らない。
    func snapshotWithoutCaptions() async -> UIImage? {
        player.deselectAllTextTracks()
        // 止めている間は次のフレームが描かれず、字幕の消えた映像にならない
        if state == .paused { player.gotoNextFrame() }
        try? await Task.sleep(for: .milliseconds(200))
        defer { applyCaptions() }
        return await snapshot()
    }

    /// 字幕と文字スーパーは別のトラック。放送では字幕が先に並ぶ。
    private func applyCaptions() {
        let tracks = player.textTracks
        let on = Array((showsCaptions ? tracks.prefix(1) : []) + (showsSuperimpose ? tracks.dropFirst() : []))
        if on.isEmpty { player.deselectAllTextTracks() } else { player.selectTextTracks(on) }
    }

    private func updateTracks() {
        let audio = player.audioTracks
        audioTracks = audio.enumerated().map { i, t in Self.audioLabel(t.trackName, index: i) }
        // 位置を動かすとトラックが作り直される。選んでいた音声に戻す
        let audioIDs = audio.map(\.trackId)
        if audioIDs != audioTrackIDs, selectedAudio > 0, audio.indices.contains(selectedAudio) {
            if !audio[selectedAudio].isSelected { audio[selectedAudio].isSelectedExclusively = true }
        } else {
            selectedAudio = audio.firstIndex { $0.isSelected } ?? 0
        }
        audioTrackIDs = audioIDs
        let text = player.textTracks
        // 作り直しの途中で一瞬なくなっても、字幕のボタンは消さない
        if !text.isEmpty || !isSeeking {
            hasCaptions = !text.isEmpty
            hasSuperimpose = text.count > 1
        }
        let textIDs = text.map(\.trackId)
        guard textIDs != textTrackIDs else { return }
        textTrackIDs = textIDs
        applyCaptions()
    }

    /// libVLC の「Track 0」や「audio 主音声 - [Japanese]」を、テレビの呼び方に直す。
    private static func audioLabel(_ name: String, index: Int) -> String {
        for known in ["主音声", "副音声"] where name.contains(known) { return known }
        guard name.isEmpty || name.hasPrefix("Track") || name.hasPrefix("audio") else { return name }
        return switch index { case 0: "主音声"; case 1: "副音声"; default: "音声 \(index + 1)" }
    }

    private func timeChanged(_ ms: Double) {
        // 再生中に別の映像を開くと、libVLC の状態は「再生中」のまま変わらず、通知も来ない。
        // 時刻が進み始めたら再生に入ったとみなす (直後に届くのは前の映像の時刻なので無視する)
        if state == .loading {
            guard ms > 0, player.isPlaying, openedAt.duration(to: .now) > .milliseconds(700) else { return }
            update(.playing)
        }
        if isSeeking, !finishSeek(at: ms / 1000) { return }
        time = ms / 1000
        // 映像のない番組で待ち続けないように、20 秒で打ち切る
        if !hasPicture, pictures > 0 || openedAt.duration(to: .now) > .seconds(20) { hasPicture = true }
        if !isSeekable && player.isSeekable { isSeekable = true }
        if let s = pendingSeek, isSeekable, length > 0 {
            pendingSeek = nil
            seek(to: s, immediately: true)
        }
        onTime?(time)
        syncPictureInPicture()
    }

    private func update(_ s: VLCMediaPlayerState) {
        switch s {
        case .playing:
            if state == .paused { view.flushPictures() }
            state = .playing
            // 止めている間に動かしていたら、動かした先の映像を待つ
            if requestedSeek != nil, !isSeeking {
                isSeeking = true
                seekPictures = pictures
                seekedAt = .now
            }
            isSeekable = player.isSeekable
            updateTracks()
            applyCaptions()
        case .paused:
            state = .paused
            isSeeking = false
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
    var onTracks: (@MainActor () -> Void)?

    func mediaPlayerTrackAdded(_ trackId: String, with trackType: VLCMedia.TrackType) { tracksChanged() }
    func mediaPlayerTrackRemoved(_ trackId: String, with trackType: VLCMedia.TrackType) { tracksChanged() }

    private func tracksChanged() {
        let f = onTracks
        Task { @MainActor in f?() }
    }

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

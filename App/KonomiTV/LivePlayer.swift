import KonomiCore
import Observation
import SwiftUI
import UIKit
import VLCKit

/// ライブ (MPEG-TS) を libVLC で再生する。
@Observable
final class LivePlayer {
    enum State: Equatable { case loading, playing, paused, failed(String) }

    private(set) var state: State = .loading
    private(set) var audioTracks: [String] = []
    private(set) var selectedAudio = 0
    private(set) var hasCaptions = false
    var showsCaptions = false { didSet { applyCaptions() } }
    var isMuted = false { didSet { player.audio?.isMuted = isMuted } }

    @ObservationIgnored let view = UIView()
    @ObservationIgnored private let player: VLCMediaPlayer
    @ObservationIgnored private let proxy = LivePlayerDelegate()

    private static let library: VLCLibrary = {
        let l = VLCLibrary(options: ["--no-video-title-show", "--no-snapshot-preview"])
        l.setHumanReadableName("KonomiTV", withHTTPUserAgent: "KonomiTV")
        return l
    }()

    init() {
        player = VLCMediaPlayer(library: Self.library)
        view.backgroundColor = .black
        player.drawable = view
        proxy.onState = { [weak self] s in self?.update(s) }
        player.delegate = proxy
    }

    func play(_ url: URL, captionFontRounded: Bool = true, captionBackground: Bool = false) {
        state = .loading
        guard let media = VLCMedia(url: url) else { state = .failed("URL を開けません。"); return }
        media.addOption(":network-caching=1500")
        media.addOption(":live-caching=1500")
        media.addOption(":avcodec-hw=any")
        // 字幕は libaribcaption で描く
        media.addOption(":aribcaption-font=\(captionFontRounded ? "Hiragino Maru Gothic ProN" : "Hiragino Sans")")
        if !captionBackground { media.addOption(":aribcaption-ignore-background") }
        player.media = media
        player.play()
    }

    func togglePause() {
        if player.isPlaying { player.pause() } else { player.play() }
    }

    func stop() { player.stop() }

    private func applyCaptions() {
        if showsCaptions, let t = player.textTracks.first { t.isSelectedExclusively = true }
        else { player.deselectAllTextTracks() }
    }

    func selectAudio(_ index: Int) {
        let tracks = player.audioTracks
        guard tracks.indices.contains(index) else { return }
        tracks[index].isSelectedExclusively = true
        selectedAudio = index
    }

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

    private func update(_ s: VLCMediaPlayerState) {
        switch s {
        case .playing:
            state = .playing
            audioTracks = player.audioTracks.enumerated().map { i, t in
                t.trackName.isEmpty ? (i == 0 ? "主音声" : "副音声") : t.trackName
            }
            hasCaptions = !player.textTracks.isEmpty
            applyCaptions()
        case .paused: state = .paused
        case .error: state = .failed("再生できませんでした。")
        case .stopped where state == .loading: state = .failed("放送を受信できませんでした。")
        default: break
        }
    }
}

nonisolated final class LivePlayerDelegate: NSObject, VLCMediaPlayerDelegate, @unchecked Sendable {
    var onState: (@MainActor (VLCMediaPlayerState) -> Void)?

    func mediaPlayerStateChanged(_ newState: VLCMediaPlayerState) {
        let f = onState
        Task { @MainActor in f?(newState) }
    }
}

private struct VLCSurface: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .black
        view.frame = host.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(view)
        return host
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// ライブの映像と操作。
struct LivePlayerView: View {
    let channel: LiveChannel
    let player: LivePlayer
    let comments: LiveCommentSession
    let bml: DataBroadcasting
    var startBML: () -> Void
    var retry: () -> Void
    @Environment(AppSettings.self) private var settings
    @State private var showsControls = true
    @State private var showsRemote = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            GeometryReader { geo in
                // データ放送が映像の位置を決めているときは、その矩形に映像を収める
                let r = bml.state == .visible ? bml.videoRect : nil
                VLCSurface(view: player.view)
                    .frame(width: geo.size.width * (r?.width ?? 1), height: geo.size.height * (r?.height ?? 1))
                    .offset(x: geo.size.width * (r?.minX ?? 0), y: geo.size.height * (r?.minY ?? 0))
                    .onChange(of: geo.size, initial: true) { _, size in bml.resize(size) }
            }
            DataBroadcastingLayer(controller: bml)
                .opacity(bml.state == .visible ? 1 : 0)
                .allowsHitTesting(false)
            CommentOverlay(session: comments)
            switch player.state {
            case .loading:
                VStack(spacing: 12) {
                    ChannelLogo(channel: channel.channel, height: 40)
                    ProgressView().tint(.white)
                }
            case .failed(let m):
                ContentUnavailableView {
                    Label("再生できません", systemImage: "tv.slash")
                } description: { Text(m) } actions: {
                    Button("再試行") { retry() }.buttonStyle(.glass)
                }
            default:
                EmptyView()
            }
            if showsControls { controls.transition(.opacity) }
        }
        .contentShape(.rect)
        .onTapGesture { withAnimation { showsControls.toggle() }; scheduleHide() }
        .onAppear(perform: scheduleHide)
        .sheet(isPresented: $showsRemote) { RemoteControlSheet(controller: bml) }
    }

    private var controls: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Button { player.togglePause() } label: {
                    Image(systemName: player.state == .paused ? "play.fill" : "pause.fill").frame(width: 28, height: 28)
                }
                .accessibilityLabel(player.state == .paused ? "再生" : "一時停止")
                Button { player.isMuted.toggle() } label: {
                    Image(systemName: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 28, height: 28)
                }
                .accessibilityLabel(player.isMuted ? "消音を解除" : "消音")
                Spacer()
                Button { player.showsCaptions.toggle() } label: {
                    Image(systemName: player.showsCaptions ? "captions.bubble.fill" : "captions.bubble").frame(width: 28, height: 28)
                }
                .accessibilityLabel(player.showsCaptions ? "字幕を隠す" : "字幕を表示")
                if settings.dataBroadcastingEnabled {
                    Button {
                        if bml.state == .off { startBML() } else { bml.press("d") }
                        if bml.state == .visible { showsRemote = true }
                    } label: {
                        Group {
                            if bml.state == .loading { ProgressView() } else { Text("d").font(.headline) }
                        }
                        .frame(width: 28, height: 28)
                    }
                    .accessibilityLabel("データ放送")
                    if bml.state == .visible {
                        Button { showsRemote = true } label: {
                            Image(systemName: "av.remote").frame(width: 28, height: 28)
                        }
                        .accessibilityLabel("リモコン")
                    }
                }
                if player.audioTracks.count > 1 {
                    Menu {
                        ForEach(player.audioTracks.indices, id: \.self) { i in
                            Button(player.audioTracks[i]) { player.selectAudio(i) }
                        }
                    } label: { Image(systemName: "waveform").frame(width: 28, height: 28) }
                .accessibilityLabel("音声")
                }
            }
            .buttonStyle(.glass)
            .foregroundStyle(.white)
            .padding(12)
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { withAnimation { showsControls = false } }
        }
    }
}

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

    func play(_ url: URL) {
        state = .loading
        guard let media = VLCMedia(url: url) else { state = .failed("URL を開けません。"); return }
        media.addOption(":network-caching=1500")
        media.addOption(":live-caching=1500")
        player.media = media
        player.play()
    }

    func togglePause() {
        if player.isPlaying { player.pause() } else { player.play() }
    }

    func stop() { player.stop() }

    func selectAudio(_ index: Int) {
        let tracks = player.audioTracks
        guard tracks.indices.contains(index) else { return }
        tracks[index].isSelectedExclusively = true
        selectedAudio = index
    }

    func snapshot() -> UIImage? {
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
        return renderer.image { _ in view.drawHierarchy(in: view.bounds, afterScreenUpdates: false) }
    }

    private func update(_ s: VLCMediaPlayerState) {
        switch s {
        case .playing:
            state = .playing
            audioTracks = player.audioTracks.enumerated().map { i, t in
                t.trackName.isEmpty ? (i == 0 ? "主音声" : "副音声") : t.trackName
            }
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
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var player = LivePlayer()
    @State private var showsControls = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            VLCSurface(view: player.view)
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
                    Button("再試行") { start() }.buttonStyle(.glass)
                }
            default:
                EmptyView()
            }
            if showsControls { controls.transition(.opacity) }
        }
        .contentShape(.rect)
        .onTapGesture { withAnimation { showsControls.toggle() }; scheduleHide() }
        .task(id: channel.id) { start() }
        .onDisappear { player.stop() }
    }

    private var controls: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                Button { player.togglePause() } label: {
                    Image(systemName: player.state == .paused ? "play.fill" : "pause.fill").frame(width: 28, height: 28)
                }
                Button { player.isMuted.toggle() } label: {
                    Image(systemName: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 28, height: 28)
                }
                Spacer()
                if player.audioTracks.count > 1 {
                    Menu {
                        ForEach(player.audioTracks.indices, id: \.self) { i in
                            Button(player.audioTracks[i]) { player.selectAudio(i) }
                        }
                    } label: { Image(systemName: "waveform").frame(width: 28, height: 28) }
                }
            }
            .buttonStyle(.glass)
            .foregroundStyle(.white)
            .padding(12)
        }
    }

    private func start() {
        guard let c = model.client else { return }
        let q = NetworkMonitor.shared.isExpensive ? settings.liveQualityCellular : settings.liveQualityWiFi
        let quality = q == .original || !settings.preferHEVC ? q.rawValue : q.rawValue + "-hevc"
        player.play(c.liveStreamURL(displayChannelID: channel.channel.displayChannelID, quality: quality))
        NowPlaying.update(title: channel.programPresent?.title ?? channel.channel.name, subtitle: channel.channel.name, duration: nil)
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { withAnimation { showsControls = false } }
        }
    }
}

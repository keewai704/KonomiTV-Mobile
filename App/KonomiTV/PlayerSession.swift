import KonomiCore
import Observation
import SwiftUI

/// 撮ったキャプチャ (投稿に添付できるよう、番組を見ている間は残す)。
struct CapturedImage: Identifiable {
    let id = UUID()
    let jpeg: Data
    let thumbnail: UIImage
    let date = Date.now
}

/// 再生中の番組と、それに付くもの (コメント・データ放送・画質・キャプチャ) をまとめて持つ。
/// チャンネルを変えても作り直さず、`run` で中身を入れ替える。
@Observable
final class PlayerSession {
    let player = VLCPlayer()
    let live = LiveCommentSession()
    let past = VideoCommentFeed()
    let bml = DataBroadcasting()
    let lanes = CommentLanes()

    private(set) var item: PlaybackItem?
    /// 放送中の番組を 30 秒ごとに読み直したチャンネル一覧。
    private(set) var channels: LiveChannels?
    private(set) var channel: LiveChannel?
    private(set) var streamStatus: LiveStreamStatus?
    private(set) var quality: VideoQuality = .q1080p60
    private(set) var captures: [CapturedImage] = []
    private(set) var capturing = false
    /// 画面の上に短く出す知らせ。
    private(set) var notice: String?

    /// キーボードの M でコメントの入力欄を開くための通し番号。
    var commentFocusRequests = 0
    /// 投稿のあとにパネルを閉じるための通し番号。
    var foldRequests = 0

    @ObservationIgnored var surfaceSize = CGSize.zero
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var nowPlaying = NowPlayingCenter()
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var hls: (id: String, quality: String)?
    /// 録画番組の HLS を直して渡すための、アプリの中の URL。
    @ObservationIgnored private var proxied: URL?
    @ObservationIgnored private var watched = 0.0
    @ObservationIgnored private var retries = 0
    /// 映像が止まって開き直した回数と、最後に開き直した時刻。
    @ObservationIgnored private var stalls = 0
    @ObservationIgnored private var stalledAt = ContinuousClock.now
    @ObservationIgnored private var programEvent: Int?

    private var client: APIClient? { model?.client }
    private var settings: AppSettings? { model?.settings }

    var video: RecordedProgram? { if case .video(let p) = item { p } else { nil } }
    var isLive: Bool { channel != nil }
    var comments: any CommentSource { isLive ? live : past }

    var title: String { video?.title ?? channel?.programPresent?.title ?? channel?.channel.name ?? "" }
    var subtitle: String? { video?.channel?.name ?? channel?.channel.name }
    var channelHashtag: String? { subtitle.flatMap(ChannelHashtag.hashtag(for:)) }

    // MARK: 再生

    /// `item` の再生を始め、取り消されるまで状態の更新を続ける。
    func run(_ item: PlaybackItem, model: AppModel) async {
        finish()
        self.model = model
        self.item = item
        guard let client, let settings else { return }
        streamStatus = nil
        watched = 0
        retries = 0
        stalls = 0
        lanes.clear()
        var jobs: [Task<Void, Never>] = []
        defer { jobs.forEach { $0.cancel() } }

        switch item {
        case .live(let c):
            channel = c
            watchProgramChange()
            quality = settings.stream.live
            open()
            live.start(channelID: c.id, client: client, settings: settings, user: model.user)
            jobs.append(Task { await pollChannels(c.id) })
        case .video(let p):
            channel = nil
            live.stop()
            bml.stop()
            quality = settings.stream.video
            if quality == .original, !p.canPlayOriginal { quality = .q1080p60 }
            let feed = past
            player.onTime = { feed.advance(to: $0) }
            let resume = settings.local.resumesPlayback ? settings.position(for: p.id) : nil
            open(startAt: model.takeStartPosition() ?? resume.flatMap { $0 < p.recordedVideo.duration - 30 ? $0 : nil }
                ?? (p.startOffset > 5 ? p.startOffset : nil))
            jobs.append(Task { await past.load(videoID: p.id, client: client, settings: settings) })
        }
        nowPlaying.activate(title: title, subtitle: subtitle, player: player)

        while true {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await tick()
        }
    }

    /// 5 秒ごとの処理。
    private func tick() async {
        nowPlaying.update(title: title, subtitle: subtitle, player: player)
        if player.state == .playing { watched += 5 }
        if stalledAt.duration(to: .now) > .seconds(120) { stalls = 0 }
        if player.isStuck(), stalls < 3 {
            stalls += 1
            stalledAt = .now
            restart()
            return
        }
        if let p = video {
            if let hls { try? await client?.keepVideoStreamAlive(p.id, quality: hls.quality, sessionID: hls.id) }
            // 本家と同じく、30 秒以上見た番組だけを履歴に残す
            if watched >= 30, Int(watched) % 15 == 0 { savePosition() }
            if player.state == .ended, settings?.local.autoplayNext == true { await playNext(after: p) }
        } else if player.state == .playing {
            retries = 0
        } else if case .failed = player.state, streamStatus?.status != .offline, retries < 3 {
            retries += 1
            open()
        }
    }

    private func savePosition() {
        if let p = video, watched >= 30, player.time > 0 { settings?.recordPlayback(p.id, position: player.time) }
    }

    /// 前の番組の後始末。
    private func finish() {
        savePosition()
        events?.cancel()
        closeStream()
    }

    private func closeStream() {
        hls = nil
        if let proxied { Task { await RecordedStreamProxy.shared.close(proxied) } }
        proxied = nil
    }

    func stop() {
        finish()
        player.stop()
        live.stop()
        bml.stop()
        nowPlaying.deactivate()
    }

    private func open(startAt: Double? = nil) {
        guard let client, let settings, let item else { return }
        let stream = settings.stream, s = settings.synced
        let style = VLCPlayer.CaptionStyle(font: s.captionFont, bordered: s.alwaysBordersCaption,
                                           background: settings.local.showsCaptionBackground)
        player.showsCaptions = settings.local.showsCaptions
        player.showsSuperimpose = isLive ? s.tvShowsSuperimpose : s.videoShowsSuperimpose
        events?.cancel()
        closeStream()
        switch item {
        case .live(let c):
            // ラジオは映像がないので画質を選べない
            let path = c.channel.isRadiochannel ? "1080p" : quality.path(hevc: stream.liveHEVC, film: stream.liveFilm)
            player.open(client.liveStreamURL(displayChannelID: c.channel.displayChannelID, quality: path), live: true,
                        captions: style, buffer: stream.lowLatency ? 800 : 2000)
            events = Task { await watchEvents(c.channel.displayChannelID, path) }
            if bml.state != .off {
                bml.start(channel: c.channel, quality: path, client: client, settings: settings.local, shows: bml.state == .visible || bml.isOpening)
            }
        case .video(let p):
            if let file = OfflineVideoStore.shared.fileURL(for: p.id) {
                player.open(file, live: false, captions: style, buffer: 300, startAt: startAt)
            } else if quality == .original {
                player.open(client.downloadURL(p.id), live: false, captions: style, buffer: 1000, startAt: startAt)
            } else {
                let session = (id: UUID().uuidString, quality: quality.path(hevc: stream.videoHEVC, film: stream.videoFilm))
                hls = session
                let playlist = client.videoPlaylistURL(p.id, quality: session.quality, sessionID: session.id)
                player.prepare()
                events = Task {
                    let url = await RecordedStreamProxy.shared.open(playlist)
                    guard !Task.isCancelled, hls?.id == session.id else {
                        if let url { await RecordedStreamProxy.shared.close(url) }
                        return
                    }
                    proxied = url
                    player.open(url ?? playlist, live: false, captions: style, buffer: 1000, startAt: startAt)
                }
            }
        }
    }

    /// 同じ位置から開き直す (再試行・再起動)。
    func restart() {
        retries = 0
        streamStatus = nil
        open(startAt: isLive ? nil : player.time)
    }

    func setQuality(_ q: VideoQuality) {
        guard q != quality else { return }
        quality = q
        show("画質を \(q.label) に切り替えています…")
        restart()
    }

    /// データ放送の EIT で番組が変わったら、次の定期の更新を待たずに番組情報を読み直す。
    private func watchProgramChange() {
        bml.onPresentEvent = { [weak self] id in
            guard let self, let now = self.channel, now.programPresent?.eventID != id, self.programEvent != id else { return }
            self.programEvent = id
            Task {
                if let c = try? await self.client?.channel(now.id), self.channel?.id == c.id { self.channel = c }
            }
        }
    }

    func toggleBML() {
        if bml.isOpening {
            bml.stop()
        } else if bml.state == .off || bml.state == .error, let c = channel?.channel, let client, let settings {
            bml.start(channel: c, quality: quality.path(hevc: settings.stream.liveHEVC, film: settings.stream.liveFilm),
                      client: client, settings: settings.local, shows: true)
        } else if bml.state == .unavailable {
            show("この番組にはデータ放送がありません")
        } else {
            bml.press("d")
        }
    }

    // MARK: ライブ

    private func pollChannels(_ id: String) async {
        while !Task.isCancelled {
            if let r = try? await client?.channels(), !Task.isCancelled {
                channels = r
                if let c = r.all.first(where: { $0.id == id }) { channel = c }
            }
            try? await Task.sleep(for: .seconds(30))
        }
    }

    /// サーバーのエンコーダーの状態を受け取り、止まった理由の表示と開き直しをする。
    private func watchEvents(_ channelID: String, _ path: String) async {
        guard let client else { return }
        let request = client.request("GET", "/streams/live/\(channelID)/\(path)/events")
        while !Task.isCancelled {
            do {
                for try await e in URLSession.shared.serverSentEvents(for: request) {
                    guard let s = try? APIClient.decoder.decode(LiveStreamStatus.self, from: Data(e.data.utf8)) else { continue }
                    // 最初の通知は、視聴を始める前の古い状態のことがある
                    if e.event == "initial_update", s.status == .offline { continue }
                    streamStatus = s
                    if e.event == "status_update", s.status == .restart {
                        show(s.detail)
                        try await Task.sleep(for: .seconds(1))
                        open()
                        return
                    }
                }
            } catch { if Task.isCancelled { return } }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// 見ているチャンネルと同じ放送波の一覧。
    var siblings: [LiveChannel] {
        guard let channel, let channels else { return [] }
        return channels[channel.channel.type].filter { $0.isDisplay && $0.channel.isWatchable }
    }

    /// 一覧で前後のチャンネルに変える。
    func stepChannel(_ offset: Int) {
        let list = siblings
        guard let i = list.firstIndex(where: { $0.id == channel?.id }), list.count > 1 else { return }
        model?.playing = .live(list[(i + offset + list.count) % list.count])
    }

    func selectRemote(_ number: Int, type: ChannelType) {
        guard let c = channels?[type].first(where: { $0.channel.remoconID == number && $0.isDisplay }) else {
            show("\(type.label) のリモコン番号 \(number) のチャンネルはありません")
            return
        }
        model?.playing = .live(c)
    }

    // MARK: 録画番組

    private func playNext(after p: RecordedProgram) async {
        guard let id = p.seriesID, let s = try? await client?.series(id) else { return }
        if let next = s.allEpisodes.filter({ $0.startTime > p.startTime }).min(by: { $0.startTime < $1.startTime }) {
            savePosition()
            model?.playing = .video(next)
        }
    }

    // MARK: キャプチャ

    func capture(withComments: Bool) async {
        guard !capturing, let settings else { return }
        guard channel?.channel.isRadiochannel != true else { show("ラジオチャンネルはキャプチャできません"); return }
        capturing = true
        defer { capturing = false }

        // 映像のみ・字幕入りのどちらを撮るか。字幕を出していなければ映像のみ
        let mode = settings.synced.captureCaptionMode
        let captioned = player.showsCaptions && player.hasCaptions
        var shots: [(image: UIImage, captioned: Bool)] = []
        if !captioned || mode != .videoOnly, let i = await player.snapshot() { shots.append((i, captioned)) }
        if captioned, mode != .compositingCaption, let i = await player.snapshotWithoutCaptions() { shots.append((i, false)) }
        guard !shots.isEmpty else { show("キャプチャできませんでした"); return }

        let overlay = withComments ? commentImage(height: shots[0].image.size.height * shots[0].image.scale) : nil
        let info = captureInfo()
        let name = info.filename.string(pattern: settings.synced.captureFilenamePattern)
        var errors: [String] = []
        for (n, shot) in shots.enumerated() {
            let suffix = shots.count > 1 && shot.captioned ? "_caption" : ""
            var meta = info.metadata
            meta.isCaptionComposited = shot.captioned
            meta.isCommentComposited = overlay != nil
            let image = CaptureService.compose(shot.image, crop: settings.local.crop.visibleRect, overlay: overlay)
            guard let jpeg = CaptureService.jpeg(image, metadata: meta) else { continue }
            captures.append(CapturedImage(jpeg: jpeg, thumbnail: image.preparingThumbnail(of: CGSize(width: 320, height: 180)) ?? image))
            if n == 0, settings.local.copiesCaptures { UIPasteboard.general.setData(jpeg, forPasteboardType: "public.jpeg") }
            if let e = await CaptureService.save(jpeg, name: name + suffix + ".jpg", mode: settings.synced.captureSaveMode, client: client) {
                errors.append(e)
            }
        }
        if captures.count > 100 { captures.removeFirst(captures.count - 100) }
        show(errors.first ?? "キャプチャを保存しました")
    }

    private func commentImage(height: CGFloat) -> UIImage? {
        // CommentOverlay と同じ高さで描く
        let h = min(surfaceSize.height, surfaceSize.width * 9 / 16)
        guard h > 0 else { return nil }
        let size = CGSize(width: h * 16 / 9, height: h)
        let speed = settings?.synced.commentSpeedRate ?? 1
        let r = ImageRenderer(content: Canvas { [lanes] g, s in lanes.draw(in: &g, size: s, now: .now, speed: speed) }
            .frame(width: size.width, height: size.height))
        r.scale = height / size.height
        return r.uiImage
    }

    private func captureInfo() -> (metadata: CaptureMetadata, filename: CaptureFilename) {
        let now = Date.now
        if let p = video {
            let c = p.channel
            return (CaptureMetadata(capturedAt: now, position: player.time - p.startOffset, networkID: p.networkID ?? c?.networkID ?? -1,
                                    serviceID: p.serviceID ?? c?.serviceID ?? -1, eventID: p.eventID ?? -1, title: p.title,
                                    description: p.description, startTime: p.startTime, endTime: p.endTime, duration: p.duration),
                    CaptureFilename(channelName: c?.name ?? "", serviceID: c?.serviceID ?? -1, remoconID: c?.remoconID ?? 0, title: p.title,
                                    eventID: p.eventID ?? -1, start: p.startTime, end: p.endTime))
        }
        let c = channel?.channel, p = channel?.programPresent
        let start = p?.startTime ?? now
        return (CaptureMetadata(capturedAt: now, position: now.timeIntervalSince(start), networkID: c?.networkID ?? -1,
                                serviceID: c?.serviceID ?? -1, eventID: p?.eventID ?? -1, title: p?.title ?? "", description: p?.description ?? "",
                                startTime: start, endTime: p?.endTime, duration: p?.duration),
                CaptureFilename(channelName: c?.name ?? "", serviceID: c?.serviceID ?? -1, remoconID: c?.remoconID ?? 0, title: p?.title ?? "",
                                eventID: p?.eventID ?? -1, start: start, end: p?.endTime ?? now))
    }

    func show(_ message: String) {
        withAnimation { notice = message }
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { withAnimation { notice = nil } }
        }
    }
}

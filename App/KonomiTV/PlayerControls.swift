import KonomiCore
import SwiftUI

/// 映像・コメント・データ放送・操作を重ねる。ライブと録画番組で共通。
struct PlayerSurface: View {
    let session: PlayerSession
    @Binding var showsPanel: Bool
    @Binding var showsControls: Bool
    /// 映像だけを安全領域の外 (Duo の右端の列や横向きの iPhone の左右) へ広げる幅。操作は安全領域に残す。
    let bleed: EdgeInsets
    let showRemote: () -> Void
    let close: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var showsCrop = false
    @State private var hideTask: Task<Void, Never>?
    /// 最後にボタンを押した時刻。
    @State private var pressedAt = ContinuousClock.now
    @State private var scrub: Double?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tiles = SeekTiles()

    private var player: VLCPlayer { session.player }
    private var bml: DataBroadcasting { session.bml }
    /// 映像が出るのを待っている。
    private var waiting: Bool {
        player.state == .loading || player.state == .idle
            || player.state == .playing && !player.hasPicture && session.channel?.channel.isRadiochannel != true
    }

    var body: some View {
        ZStack {
            ZStack {
                video
                if bml.state != .off {
                    DataBroadcastingLayer(controller: bml)
                        .opacity(bml.state == .visible ? 1 : 0)
                        .allowsHitTesting(false)
                }
                CommentOverlay(source: session.comments, lanes: session.lanes, running: player.state != .paused)
                    // 操作のボタンと文字を読めるように、出している間は薄くする
                    .opacity(showsControls ? 0.25 : 1)
                backdrop
            }
            .clipped()
            .padding(bleed.negated)
            // ボタンの周りを触ったときにボタンが反応しないように、映像の側でもタップを受ける
            Color.clear
                .contentShape(Outset(insets: bleed))
                .onTapGesture {
                    // ボタンを押した指のタップが、こちらにも届くことがある
                    guard pressedAt.duration(to: .now) > .milliseconds(300) else { return }
                    withAnimation(.easeOut(duration: 0.2)) { showsControls.toggle() }
                    scheduleHide()
                }
                .accessibilityHidden(true)
            status.padding(bleed.negated)
            // 隠している間も押せないだけで残し、画面の読み上げには出さない
            controls
                .opacity(showsControls ? 1 : 0)
                .allowsHitTesting(showsControls)
                .accessibilityHidden(!showsControls)
        }
        .contentShape(Outset(insets: bleed))
        // 標準のプレーヤーと同じく、下へ払って閉じる。シークバーから始めた動きは除く
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { g in
            let d = g.translation
            if scrub == nil, g.startLocation.y < session.surfaceSize.height * 0.7, d.height > 120, abs(d.width) < d.height / 2 { close() }
        })
        .onContinuousHover { phase in
            guard case .active = phase else { return }
            if !showsControls { withAnimation { showsControls = true } }
            scheduleHide()
        }
        .accessibilityAction(named: showsControls ? "操作を隠す" : "操作を表示") { showsControls.toggle() }
        .onAppear { scheduleHide() }
        .onChange(of: player.state) { scheduleHide() }
        .onChange(of: bml.state) { _, s in
            if s == .unavailable { session.show("この番組にはデータ放送がありません") }
            if s == .error { session.show("データ放送を表示できませんでした") }
        }
        .onChange(of: bml.gaveUp) { _, on in
            if on { session.show("データ放送を表示できませんでした。もう一度 d を押してください") }
        }
        .task(id: session.video?.id) { await tiles.load(session.video, client: model.client) }
        .sheet(isPresented: $showsCrop) { ScreenCropSheet() }
    }

    private var video: some View {
        GeometryReader { geo in
            // データ放送が映像の位置を決めているときは、その矩形に映像を収める
            let r = bml.state == .visible ? bml.videoRect ?? CGRect(x: 0, y: 0, width: 1, height: 1) : CGRect(x: 0, y: 0, width: 1, height: 1)
            let w = geo.size.width * r.width, h = geo.size.height * r.height
            // L 字画面の切り取り: 映像を大きく置いて、見せる範囲だけを残す
            let c = settings.local.crop.visibleRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
            VLCSurface(view: player.view)
                .frame(width: w / c.width, height: h / c.height)
                .offset(x: -c.minX * w / c.width, y: -c.minY * h / c.height)
                .frame(width: w, height: h, alignment: .topLeading)
                .clipped()
                .offset(x: geo.size.width * r.minX, y: geo.size.height * r.minY)
                .onChange(of: geo.size, initial: true) { _, size in
                    session.surfaceSize = size
                    bml.resize(size)
                }
        }
    }

    /// 映像が出るまでの背景。
    @ViewBuilder private var backdrop: some View {
        if waiting, let p = session.video {
            RemoteImage(url: model.client?.thumbnailURL(p.id), contentMode: .fit) { Color.black }
                .opacity(0.35)
                .allowsHitTesting(false)
        } else if session.channel?.channel.isRadiochannel == true || (waiting && settings.synced.showsPlayerBackgroundImage) {
            LinearGradient(colors: settings.synced.usesPureBlackPlayerBackground ? [.black] : [Color(white: 0.16), .black],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private var status: some View {
        let offline = session.streamStatus?.status == .offline ? session.streamStatus?.detail : nil
        if let message = offline ?? failure {
            VStack(spacing: 10) {
                Image(systemName: offline == nil ? "exclamationmark.triangle" : "tv.slash").font(.title)
                Text(message).font(.subheadline).multilineTextAlignment(.center)
                Button("再試行", systemImage: "arrow.clockwise") { session.restart() }.buttonStyle(.glass)
            }
            .padding()
        } else if waiting || session.streamStatus?.status == .standby {
            VStack(spacing: 12) {
                if let c = session.channel?.channel { ChannelLogo(channel: c, height: 40) }
                ProgressView().controlSize(.large).tint(.white)
                if let d = session.streamStatus?.detail, session.streamStatus?.status == .standby {
                    Text(d).font(.footnote).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
                }
            }
            .padding()
            .allowsHitTesting(false)
        } else if player.isSeeking, !showsControls {
            ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
        } else if session.channel?.channel.isRadiochannel == true, let c = session.channel?.channel {
            VStack(spacing: 12) {
                ChannelLogo(channel: c, height: 56)
                Label("ラジオ", systemImage: "radio").font(.headline)
            }
            .allowsHitTesting(false)
        }
    }

    private var failure: String? { if case .failed(let m) = player.state { m } else { nil } }

    // MARK: 操作

    private var controls: some View {
        ZStack {
            // 透明なガラスのボタンを明るい映像の上でも読めるように、全体を 35% 暗くする (HIG の Materials)
            ZStack {
                Color.black.opacity(0.35)
                LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .center, endPoint: .bottom)
            }
            .padding(bleed.negated)
            .allowsHitTesting(false)
            transport.padding(bleed.negated)
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomBar
            }
        }
        .foregroundStyle(.white)
        .tint(.white)
        // 映像に重ねるので文字は抑え、長押しで大きく出す
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private var topBar: some View {
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 8) {
                circleButton("xmark", "閉じる", action: close)
                Spacer(minLength: 0)
                glassGroup {
                    iconButton("pip.enter", "ピクチャ・イン・ピクチャ") { player.startPictureInPicture() }
                    iconButton(session.capturing ? "camera.fill" : "camera", "キャプチャ") { Task { await session.capture(withComments: false) } }
                        .contextMenu {
                            Button("キャプチャ", systemImage: "camera") { Task { await session.capture(withComments: false) } }
                            Button("コメントも入れてキャプチャ", systemImage: "text.bubble") { Task { await session.capture(withComments: true) } }
                        }
                }
                optionsMenu.glassEffect(.clear, in: .circle)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
    }

    private var transport: some View {
        // パネルを開け閉めしても大きさを変えない
        let large = sizeClass == .regular
        let main: CGFloat = large ? 76 : 60, side: CGFloat = large ? 56 : 46
        return HStack(spacing: large ? 40 : 28) {
            if session.isLive {
                transportButton("chevron.up", "前のチャンネル", size: side) { session.stepChannel(settings.synced.reversesChannelUpDown ? 1 : -1) }
                    .disabled(session.siblings.count < 2)
            } else {
                transportButton("gobackward.10", "10 秒戻す", size: side) { player.jump(by: -10) }
            }
            transportButton(player.state == .playing ? "pause.fill" : "play.fill", player.state == .playing ? "一時停止" : "再生", size: main,
                            busy: player.isSeeking) {
                if player.state == .ended { session.restart() } else { player.togglePause() }
            }
            if session.isLive {
                transportButton("chevron.down", "次のチャンネル", size: side) { session.stepChannel(settings.synced.reversesChannelUpDown ? -1 : 1) }
                    .disabled(session.siblings.count < 2)
            } else {
                transportButton("goforward.30", "30 秒送る", size: side) { player.jump(by: 30) }
            }
        }
        // 読み込み中と失敗の表示に重ねない
        .opacity(waiting || failure != nil ? 0 : 1)
    }

    private func transportButton(_ symbol: String, _ label: String, size: CGFloat, busy: Bool = false, action: @escaping () -> Void) -> some View {
        Button { pressed(action) } label: {
            Group {
                if busy { ProgressView().tint(.white) }
                else { Image(systemName: symbol).font(size > 56 ? .title.weight(.medium) : .title3.weight(.medium)) }
            }
            .frame(width: size, height: size).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.clear, in: .circle)
        .accessibilityLabel(busy ? "読み込み中" : label)
    }

    private var bottomBar: some View {
        VStack(spacing: 4) {
            if let scrub, let image = tiles.image(at: scrub) {
                VStack(spacing: 2) {
                    Image(uiImage: image).resizable().aspectRatio(16 / 9, contentMode: .fit).frame(width: 150).clipShape(.rect(cornerRadius: 8))
                    Text(Format.clock(scrub)).font(.caption.weight(.semibold).monospacedDigit())
                }
            } else if showsPanel {
                // 番組名はパネルに出ているので、映像には重ねない
                HStack(spacing: 8) { Spacer(minLength: 0); toggles }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 8) { titles.frame(minWidth: 240, idealWidth: 240, maxWidth: .infinity, alignment: .leading); toggles }
                    VStack(alignment: .leading, spacing: 8) {
                        titles
                        HStack(spacing: 8) { Spacer(minLength: 0); toggles }
                    }
                }
            }
            Group { if session.isLive { liveClock } else { seekBar } }.frame(minHeight: 30)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, showsPanel ? 2 : 8)
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let s = session.subtitle { Text(s).font(.caption).foregroundStyle(.white.opacity(0.8)).lineLimit(1) }
            Text(session.title.withoutProgramMarks).font(.headline).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// 表示の切り替え。まとめて 1 つのガラスに載せる。
    private var toggles: some View {
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 8) {
                glassGroup {
                    iconButton(player.showsCaptions ? "captions.bubble.fill" : "captions.bubble", player.showsCaptions ? "字幕を隠す" : "字幕を表示") {
                        toggleCaptions()
                    }
                    iconButton(settings.local.showsComments ? "text.bubble.fill" : "text.bubble",
                               settings.local.showsComments ? "コメントを隠す" : "コメントを表示") { settings.local.showsComments.toggle() }
                    if session.isLive, settings.local.dataBroadcasting {
                        Button { pressed { session.toggleBML() } } label: {
                            Group { if bml.state == .loading || bml.isOpening { ProgressView().tint(.white) } else { Text("d").font(.headline) } }
                                .frame(width: 44, height: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("データ放送")
                        if bml.state == .visible { iconButton("av.remote", "リモコン") { showRemote() } }
                    }
                }
                circleButton(showsPanel ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
                             showsPanel ? "全画面にする" : "パネルを表示") {
                    withAnimation(.smooth(duration: 0.3)) { showsPanel.toggle() }
                }
            }
        }
        .fixedSize()
    }

    /// 触れて動くガラスは短いタップを取りこぼすので、動かないガラスに載せる。
    private func glassGroup<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        HStack(spacing: 0, content: content).padding(.horizontal, 4).glassEffect(.clear, in: .capsule)
    }

    private func circleButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        iconButton(symbol, label, action: action).glassEffect(.clear, in: .circle)
    }

    private func toggleCaptions() {
        player.showsCaptions.toggle()
        settings.local.showsCaptions = player.showsCaptions
        if player.showsCaptions, !player.hasCaptions { session.show("この番組には字幕がありません") }
    }

    private var liveClock: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(spacing: 10) {
                Text("ライブ").font(.caption2.weight(.bold)).padding(.horizontal, 7).padding(.vertical, 2).background(.red, in: .capsule)
                if let p = session.channel?.programPresent {
                    Text(p.startTime.hourMinute)
                    ProgressView(value: p.progress(at: ctx.date)).tint(.white).accessibilityLabel("番組の進み具合")
                    Text(p.endTime.hourMinute)
                } else {
                    Spacer()
                }
            }
            .font(.caption.monospacedDigit())
        }
    }

    private var seekBar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(Format.clock(scrub ?? player.time))
                if settings.synced.showsOriginalBroadcastTime, let start = session.video?.recordedVideo.recordingStartTime {
                    Text(start.addingTimeInterval(scrub ?? player.time).hourMinuteSecond).font(.caption2).foregroundStyle(.white.opacity(0.7))
                }
            }
            Slider(value: Binding(get: { scrub ?? min(player.time, max(player.length, 1)) }, set: { scrub = $0 }),
                   in: 0...max(player.length, 1)) { editing in
                if !editing, let s = scrub { player.seek(to: s); scrub = nil }
                scheduleHide(paused: editing)
            }
            .overlay { cmMarks.allowsHitTesting(false) }
            .disabled(player.length <= 0)
            .accessibilityLabel("再生位置")
            .accessibilityValue(Format.clock(player.time))
            Text("-\(Format.clock(max(0, player.length - (scrub ?? player.time))))").accessibilityLabel("残り \(Format.clock(max(0, player.length - player.time)))")
        }
        .font(.caption.monospacedDigit())
    }

    /// CM の区間をシークバーの下に示す。
    @ViewBuilder private var cmMarks: some View {
        if let cm = session.video?.recordedVideo.cmSections, !cm.isEmpty, player.length > 0 {
            GeometryReader { geo in
                ForEach(cm, id: \.self) { s in
                    Capsule().fill(.yellow.opacity(0.8))
                        .frame(width: max(2, geo.size.width * (s.endTime - s.startTime) / player.length), height: 2)
                        .offset(x: geo.size.width * s.startTime / player.length, y: geo.size.height / 2 + 7)
                }
            }
        }
    }

    // MARK: メニュー

    private var optionsMenu: some View {
        Menu {
            Menu("画質: \(session.quality.label)", systemImage: "sparkles.tv") {
                Picker("画質", selection: Binding(get: { session.quality }, set: { session.setQuality($0) })) {
                    ForEach(qualities) { Text($0.label).tag($0) }
                }
            }
            .disabled(session.channel?.channel.isRadiochannel == true || (session.video.map { OfflineVideoStore.shared.fileURL(for: $0.id) != nil } ?? false))
            if player.audioTracks.count > 1 {
                Menu("音声: \(player.audioTracks[min(player.selectedAudio, player.audioTracks.count - 1)])", systemImage: "waveform") {
                    Picker("音声", selection: Binding(get: { player.selectedAudio }, set: { player.selectAudio($0) })) {
                        ForEach(Array(player.audioTracks.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
                    }
                }
            }
            if !session.isLive {
                Menu("再生速度: \(Self.rateLabel(player.rate))", systemImage: "gauge.with.dots.needle.67percent") {
                    Picker("再生速度", selection: Binding(get: { player.rate }, set: { player.rate = $0 })) {
                        ForEach([0.25, 0.5, 0.75, 1, 1.1, 1.25, 1.5, 1.75, 2] as [Float], id: \.self) { Text(Self.rateLabel($0)).tag($0) }
                    }
                }
            }
            Divider()
            Button("コメントも入れてキャプチャ", systemImage: "text.below.photo") { Task { await session.capture(withComments: true) } }
            Toggle("文字スーパーを表示", systemImage: "text.badge.star", isOn: Binding(get: { player.showsSuperimpose }, set: {
                player.showsSuperimpose = $0
                if session.isLive { settings.synced.tvShowsSuperimpose = $0 } else { settings.synced.videoShowsSuperimpose = $0 }
            }))
            Button("L 字画面を切り取る…", systemImage: "crop") { showsCrop = true }
            Toggle("消音", systemImage: "speaker.slash", isOn: Binding(get: { player.isMuted }, set: { player.isMuted = $0 }))
            Button("再生をやり直す", systemImage: "arrow.clockwise") { session.restart() }
        } label: {
            Image(systemName: "ellipsis").font(.body.weight(.medium)).frame(width: 44, height: 44).contentShape(.circle)
        }
        .menuOrder(.fixed)
        .accessibilityLabel("その他の操作")
        .simultaneousGesture(TapGesture().onEnded { scheduleHide(paused: true) })
    }

    private var qualities: [VideoQuality] {
        session.isLive || session.video?.canPlayOriginal == true ? VideoQuality.allCases : VideoQuality.encoded
    }

    private static func rateLabel(_ r: Float) -> String { r == 1 ? "標準" : "\(r.formatted())×" }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button { pressed(action) } label: {
            Image(systemName: symbol).font(.body.weight(.medium)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer { Label(label, systemImage: symbol) }
    }

    private func pressed(_ action: () -> Void) {
        pressedAt = .now
        showsControls = true
        action()
        scheduleHide()
    }

    private func scheduleHide(paused: Bool = false) {
        hideTask?.cancel()
        guard !paused, !UIAccessibility.isVoiceOverRunning else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, player.state == .playing, scrub == nil { withAnimation { showsControls = false } }
        }
    }
}

// MARK: - シークバーのサムネイル

/// 録画番組のサムネイルを並べた 1 枚の画像から、位置に合う 1 コマを切り出す。
@Observable
final class SeekTiles {
    private var sheet: CGImage?
    @ObservationIgnored private var tile: RecordedVideo.ThumbnailInfo.Tile?
    @ObservationIgnored private var video: Int?

    func load(_ program: RecordedProgram?, client: APIClient?) async {
        guard program?.id != video else { return }
        video = program?.id
        sheet = nil
        tile = program?.recordedVideo.thumbnailInfo?.tile
        guard let id = video, tile != nil, let url = client?.tiledThumbnailURL(id),
              let (data, _) = try? await URLSession.shared.data(from: url) else { return }
        // 元の画像は横 16,000 px を超えることがあるので、半分に縮めて持つ
        let image = await Task.detached { () -> CGImage? in
            guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 8192,
            ] as CFDictionary)
        }.value
        if video == id { sheet = image }
    }

    func image(at time: Double) -> UIImage? {
        guard let sheet, let t = tile, t.intervalSec > 0, t.columnCount > 0, t.imageWidth > 0 else { return nil }
        let i = min(max(Int(time / t.intervalSec), 0), t.totalTiles - 1)
        let scale = CGFloat(sheet.width) / CGFloat(t.imageWidth)
        let r = CGRect(x: CGFloat(i % t.columnCount * t.tileWidth) * scale, y: CGFloat(i / t.columnCount * t.tileHeight) * scale,
                       width: CGFloat(t.tileWidth) * scale, height: CGFloat(t.tileHeight) * scale)
        return sheet.cropping(to: r).map { UIImage(cgImage: $0) }
    }
}

// MARK: - L 字画面の切り取り

struct ScreenCropSheet: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section {
                    Toggle("L 字画面を切り取る", isOn: $settings.local.crop.enabled)
                }
                Section {
                    slider("拡大率", $settings.local.crop.zoom, 100...200)
                    slider("横の位置", $settings.local.crop.x, 0...100)
                    slider("縦の位置", $settings.local.crop.y, 0...100)
                    Picker("拡大の起点", selection: $settings.local.crop.origin) {
                        ForEach(ScreenCrop.Origin.allCases) { Text($0.label).tag($0) }
                    }
                    Button("位置を元に戻す") {
                        settings.local.crop = ScreenCrop(enabled: settings.local.crop.enabled)
                    }
                }
                .disabled(!settings.local.crop.enabled)
            }
            .navigationTitle("L 字画面の切り取り")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled)
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        LabeledContent {
            Slider(value: value, in: range, step: 1).accessibilityLabel(title)
            Text("\(Int(value.wrappedValue))%").monospacedDigit().frame(width: 48, alignment: .trailing)
        } label: { Text(title).frame(width: 90, alignment: .leading) }
    }
}

private extension EdgeInsets {
    var negated: EdgeInsets { EdgeInsets(top: -top, leading: -leading, bottom: -bottom, trailing: -trailing) }
}

/// 広げた映像の端でもタップを受けるための形。
private struct Outset: Shape {
    let insets: EdgeInsets
    nonisolated func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - insets.leading, y: rect.minY - insets.top,
                    width: rect.width + insets.leading + insets.trailing, height: rect.height + insets.top + insets.bottom))
    }
}

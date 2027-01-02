import KonomiCore
import SwiftUI

/// 全画面のプレーヤー。映像と、その下か横に出すパネル (番組情報・チャンネル・コメント・Twitter) を並べる。
struct PlayerScreen: View {
    let item: PlaybackItem
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var session = PlayerSession()
    @State private var tab = PanelTab.program
    @State private var showsPanel = true
    /// 高さの足りない横長の画面 (横向きの iPhone) では、開くまでパネルを出さない。
    @State private var showsPanelWhenShort = false
    @State private var showsControls = true
    /// データ放送のリモコン。操作する画面を隠さないように、パネルの場所に出す。
    @State private var showsRemote = false
    @State private var typing = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let size = geo.size
                // 折りたたみの iPhone を開いた画面のように正方形に近くても、下に 280 pt 残れば縦に並べる
                let sideBySide = size.width > size.height || size.height - size.width * 9 / 16 < 280
                let short = sideBySide && size.height < 500
                let panelShown = showsRemote || (short ? showsPanelWhenShort : showsPanel)
                // 向きが変わっても映像のビューを作り直さない (AnyLayout は子の同一性を保つ)。
                // 作り直すと libVLC の描画先が付け替えられ、再生が止まる。
                let safe = geo.safeAreaInsets
                // 映像は画面の端まで使う。パネルを出している側には広げない。キーボードの分 (大きな下の余白) は除く
                let bottom = safe.bottom < 100 ? safe.bottom : 0
                let bleed = !panelShown ? EdgeInsets(top: safe.top, leading: safe.leading, bottom: bottom, trailing: safe.trailing)
                    : sideBySide ? EdgeInsets(top: safe.top, leading: safe.leading, bottom: bottom, trailing: 0)
                    : EdgeInsets(top: 0, leading: safe.leading, bottom: 0, trailing: safe.trailing)
                let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    PlayerSurface(session: session, showsPanel: Binding(get: { panelShown }, set: { on in
                                      if !on { showsRemote = false }
                                      if short { showsPanelWhenShort = on } else { showsPanel = on }
                                  }),
                                  showsControls: $showsControls, bleed: bleed,
                                  showRemote: { withAnimation(.smooth(duration: 0.3)) { showsRemote = true } }, close: { model.playing = nil })
                        .frame(maxWidth: .infinity, maxHeight: sideBySide || !panelShown ? .infinity : nil)
                        .frame(height: sideBySide || !panelShown ? nil : (size.width + safe.leading + safe.trailing) * 9 / 16)
                        .focusable(interactions: .edit)
                        .focusEffectDisabled()
                        .focused($focused)
                        .onKeyPress(phases: [.down, .repeat]) { handle($0) }
                    if panelShown {
                        Group {
                            if showsRemote {
                                RemoteControlPanel(controller: session.bml) { withAnimation(.smooth(duration: 0.3)) { showsRemote = false } }
                            } else {
                                PlayerPanel(session: session, tab: $tab)
                            }
                        }
                            .frame(width: sideBySide ? min(400, max(300, size.width * 0.34)) : nil)
                            .transition(.move(edge: sideBySide ? .trailing : .bottom).combined(with: .opacity))
                    }
                }
                .statusBarHidden(!panelShown && !showsControls)
                .persistentSystemOverlays(panelShown ? .automatic : .hidden)
            }
            .background((settings.synced.usesPureBlackPlayerBackground ? Color.black : Color(white: 0.06)).ignoresSafeArea())
            .overlay(alignment: .top) { notice }
            .toolbarVisibility(.hidden, for: .navigationBar)
            .withRoutes()
        }
        .preferredColorScheme(model.playerMinimized ? nil : .dark)
        .task(id: item.id) {
            chooseTab()
            await session.run(item, model: model)
        }
        // PiP が始まったらプレーヤーを隠す。「アプリに戻る」を使わずに PiP を閉じたら再生も終える。
        .onChange(of: session.player.isPictureInPictureActive) { _, active in
            if active { model.playerMinimized = true } else if model.playerMinimized { model.playing = nil }
        }
        .onChange(of: CommentFilter.Settings(settings.synced)) { _, s in
            let filter = CommentFilter(s)
            session.live.apply(filter)
            Task { await session.past.apply(filter) }
        }
        .onChange(of: session.foldRequests) {
            withAnimation(.smooth(duration: 0.3)) { showsPanel = false; showsPanelWhenShort = false; showsRemote = false }
        }
        .onChange(of: session.bml.state) { _, s in
            if s == .off || s == .error || s == .unavailable { withAnimation(.smooth(duration: 0.3)) { showsRemote = false } }
        }
        .onChange(of: showsPanel) { _, on in settings.local.panelShown = on }
        // 文字の入力を終えたら、キーボードの操作をプレーヤーに戻す
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { _ in typing = true }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { _ in typing = true }
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification)) { _ in endTyping() }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidEndEditingNotification)) { _ in endTyping() }
        .onAppear {
            focused = true
            showsPanel = switch settings.synced.panelDisplayState {
            case .restorePreviousState: settings.local.panelShown
            case .alwaysDisplay: true
            case .alwaysFold: false
            }
            session.player.onRestoreFromPictureInPicture = { done in
                model.playerMinimized = false
                // プレーヤーが出てから PiP の窓を戻す
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    done()
                }
            }
        }
        .onDisappear { session.stop() }
    }

    private func endTyping() {
        typing = false
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            if !typing { focused = true }
        }
    }

    /// 開いたときのタブ。見ている間に選んだタブは、チャンネルを変えても保つ。
    private func chooseTab() {
        switch item {
        case .live:
            if session.item == nil || !session.isLive { tab = PanelTab(settings.synced.tvPanelTab) }
        case .video(let p):
            if session.item == nil || session.isLive { tab = PanelTab(settings.synced.videoPanelTab) }
            if tab == .series, p.seriesID == nil { tab = .program }
        }
    }

    @ViewBuilder private var notice: some View {
        if let n = session.notice {
            Text(n)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
                .padding(.top, 8)
                .padding(.horizontal)
                .transition(.move(edge: .top).combined(with: .opacity))
                .onAppear { AccessibilityNotification.Announcement(n).post() }
        }
    }

    // MARK: キーボード

    /// WebUI と同じキー割り当て。
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        let player = session.player, m = press.modifiers, key = press.key
        if m.contains(.option), session.bml.state == .visible, let k = Self.remoteKeys[key] {
            session.bml.press(k)
            return .handled
        }
        if m.contains(.command) {
            switch key {
            case .leftArrow: player.jump(by: session.isLive ? -0.5 : -15)
            case .rightArrow: player.jump(by: session.isLive ? 0.5 : 15)
            case .upArrow: setVolume(player.volume + 5)
            case .downArrow: setVolume(player.volume - 5)
            default: return .ignored
            }
            return .handled
        }
        if session.isLive, let n = Self.remoteNumbers[key.character], m.contains(.option) || !settings.synced.channelSelectionRequiresAlt {
            session.selectRemote(n, type: m.contains(.shift) ? .bs : .gr)
            return .handled
        }
        switch key {
        case .space:
            if press.phase == .down { player.togglePause() }
            return .handled
        case .upArrow, .downArrow:
            guard session.isLive else { return .ignored }
            session.stepChannel((key == .upArrow) == settings.synced.reversesChannelUpDown ? 1 : -1)
            return .handled
        case .leftArrow, .rightArrow:
            guard !session.isLive else { return .ignored }
            let step: Double = m.contains(.shift) ? 30 : m.contains(.option) ? 60 : 5
            player.jump(by: key == .leftArrow ? -step : step)
            return .handled
        default: break
        }
        guard press.phase == .down else { return .ignored }
        switch press.characters.lowercased() {
        case "q": player.isMuted.toggle()
        case "w", "r": session.restart()
        case "f", "p": withAnimation(.smooth(duration: 0.3)) { 
            if showsRemote { showsRemote = false } else { showsPanel.toggle(); showsPanelWhenShort.toggle() }
        }
        case "e": player.startPictureInPicture()
        case "s":
            player.showsCaptions.toggle()
            settings.local.showsCaptions = player.showsCaptions
        case "d": settings.local.showsComments.toggle()
        case "c": Task { await session.capture(withComments: false) }
        case "v": Task { await session.capture(withComments: true) }
        case "m":
            guard session.isLive else { return .ignored }
            open(.comment)
            // 入力欄が出てからフォーカスを移す
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                session.commentFocusRequests += 1
            }
        case "k": open(.program)
        case "l": open(session.isLive ? .channel : session.video?.seriesID != nil ? .series : .program)
        case ";": open(.comment)
        case ":", "'": open(.social)
        case "/": if session.isLive { open(.channel) }
        case "[": settings.synced.twitterTab = .search; open(.social)
        case "]": settings.synced.twitterTab = .timeline; open(.social)
        case "\\", "_": settings.synced.twitterTab = .capture; open(.social)
        default: return .ignored
        }
        return .handled
    }

    private func open(_ t: PanelTab) {
        tab = t
        withAnimation(.smooth(duration: 0.3)) { showsRemote = false; showsPanel = true; showsPanelWhenShort = true }
    }

    private func setVolume(_ v: Int32) {
        session.player.volume = min(200, max(0, v))
        session.show("音量 \(session.player.volume)%")
    }

    private static let remoteNumbers: [Character: Int] = Dictionary(uniqueKeysWithValues: zip("1234567890-^", 1...12))
    private static let remoteKeys: [KeyEquivalent: String] = [
        "d": "d", .return: "enter", .delete: "back", .upArrow: "up", .downArrow: "down", .leftArrow: "left", .rightArrow: "right",
        KeyEquivalent("\u{F70C}"): "blue", KeyEquivalent("\u{F70D}"): "red", KeyEquivalent("\u{F70E}"): "green", KeyEquivalent("\u{F70F}"): "yellow",
    ]
}

import KonomiCore
import Observation
import SwiftUI

/// 流すコメントの出どころ (ライブのセッションか、録画番組の過去ログ)。
protocol CommentSource: AnyObject {
    func drainIncoming() -> [LiveComment]
}

enum CommentStatus: Equatable { case idle, connecting, connected, failed(String) }

/// ニコニコ実況のコメントを受信・投稿する (視聴セッションとコメントセッションの 2 本の WebSocket)。
@Observable
final class LiveCommentSession: CommentSource {
    private(set) var status: CommentStatus = .idle
    private(set) var comments: [LiveComment] = []
    /// 投稿先がニコニコ生放送のとき true (NX-Jikkyo なら false)。
    private(set) var usesNicolive = false
    private(set) var watching = false
    /// 一覧をさかのぼって読んでいる。
    @ObservationIgnored var isReadingBack = false
    /// 画面に流す新着コメント (受信順)。描画のたびに取り出すので監視しない。
    @ObservationIgnored private var incoming: [LiveComment] = []

    @ObservationIgnored private var watch: URLSessionWebSocketTask?
    @ObservationIgnored private var comment: URLSessionWebSocketTask?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var vposBase: Date?
    @ObservationIgnored private var filter = CommentFilter(ClientSettings())
    @ObservationIgnored private var user: User?
    @ObservationIgnored private var postReply: CheckedContinuation<String?, Never>?
    @ObservationIgnored private var disconnectReason: String?

    func start(channelID: String, client: APIClient, settings: AppSettings, user: User?) {
        stop()
        filter = CommentFilter(settings.synced)
        self.user = user
        comments = []
        incoming = []
        status = .connecting
        let nicolive = settings.synced.prefersPostingToNicolive
        tasks.append(Task { await run(channelID: channelID, client: client, prefersNicolive: nicolive) })
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        closeSockets()
        status = .idle
    }

    private func closeSockets() {
        watchTask?.cancel()
        watch?.cancel(with: .goingAway, reason: nil)
        comment?.cancel(with: .goingAway, reason: nil)
        watch = nil
        comment = nil
        watching = false
        finishPost("コメントサーバーとの接続が切れました。")
    }

    /// ミュートの設定が変わったら、表示中のコメントからも除く。
    func apply(_ filter: CommentFilter) {
        self.filter = filter
        comments.removeAll { !$0.isMine && filter.isMuted($0) }
    }

    func drainIncoming() -> [LiveComment] {
        defer { incoming = [] }
        return incoming
    }

    // MARK: 投稿

    /// 投稿する。失敗したら理由を返す。
    func post(_ text: String, color: String, position: CommentStyle.Position, size: CommentStyle.Size) async -> String? {
        guard let watch, status == .connected else { return "コメントサーバーに接続していません。" }
        if usesNicolive, user?.niconicoUserPremium == false {
            if position != .scroll { return "ニコニコ実況でコメントを上下に固定するには、ニコニコのプレミアム会員登録が必要です。" }
            if size == .big { return "ニコニコ実況でコメントを大きくするには、ニコニコのプレミアム会員登録が必要です。" }
        }
        let vpos = Int(((Date.now.timeIntervalSince(vposBase ?? .now)) * 100).rounded())
        do {
            try await watch.send(.string(JikkyoProtocol.postComment(text: text, color: color, position: position, size: size, vpos: vpos)))
        } catch { return error.localizedDescription }
        finishPost(nil)
        let timeout = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { finishPost("コメントの投稿結果が返ってきませんでした。") }
        }
        let failure = await withCheckedContinuation { postReply = $0 }
        timeout.cancel()
        if let failure { return failure }
        append(LiveComment(id: -Int(Date.now.timeIntervalSince1970 * 1000), text: text, userID: "", date: .now,
                           style: CommentStyle(color: CommentStyle.colors[color] ?? "#FFEAEA", position: position, size: size), isMine: true),
               live: true)
        return nil
    }

    private func finishPost(_ error: String?) {
        postReply?.resume(returning: error)
        postReply = nil
    }

    private func append(_ c: LiveComment, live: Bool) {
        comments.append(c)
        // 1 件ずつ消すと一覧が毎回ずれるので、まとめて消す。さかのぼって読んでいる間は消さない
        if comments.count > (isReadingBack ? 5000 : 700) { comments.removeFirst(comments.count - 400) }
        if live { incoming.append(c) }
    }

    // MARK: 受信

    private func run(channelID: String, client: APIClient, prefersNicolive: Bool) async {
        var attempt = 0
        while !Task.isCancelled {
            disconnectReason = nil
            do {
                let info = try await client.jikkyo(channelID: channelID)
                guard info.watchSessionURL != nil || info.commentSessionURL != nil else {
                    status = .failed("このチャンネルはニコニコ実況に対応していません。")
                    return
                }
                try await connect(info, prefersNicolive: prefersNicolive) { attempt = 0 }
            } catch {
                if Task.isCancelled { return }
                status = .failed(disconnectReason ?? error.localizedDescription)
            }
            closeSockets()
            attempt += 1
            try? await Task.sleep(for: .seconds(min(30, 3 * attempt)))
        }
    }

    private func connect(_ info: JikkyoWebSocketInfo, prefersNicolive: Bool, onConnected: () -> Void) async throws {
        var commentURL = info.commentSessionURL
        var threadID = ""
        var threadKey: String?
        var seat = 30.0
        let nicolive = prefersNicolive ? info.nicoliveWatchSessionURL : nil
        usesNicolive = nicolive != nil

        if let w = nicolive ?? info.watchSessionURL, let url = URL(string: w) {
            let ws = URLSession.shared.webSocketTask(with: url)
            watch = ws
            ws.resume()
            try await ws.send(.string(JikkyoProtocol.startWatching()))
            // コメントサーバーの情報が来るまで待つ
            loop: while true {
                guard case .string(let text) = try await ws.receive() else { continue }
                switch JikkyoProtocol.parseWatch(text) {
                case .room(let u, let t, let k, let base):
                    commentURL = u ?? commentURL
                    threadID = t
                    threadKey = k
                    vposBase = base
                    break loop
                case .messageServer(let hashed, let base):
                    // ニコニコ生放送のコメントは、それを取り込む NX-Jikkyo から受け取る
                    threadKey = hashed.map { "nicolive:\($0)" }
                    vposBase = base
                    break loop
                case .seat(let interval): seat = interval
                case .ping: try await ws.send(.string(JikkyoProtocol.pong))
                case .error(let code): throw APIError.transport(JikkyoProtocol.message(forCode: code))
                case .disconnect(let r): throw APIError.transport(JikkyoProtocol.message(forCode: r))
                default: break
                }
            }
            watching = true
            watchTask = Task { [seat] in await keepWatching(ws, seat: seat) }
        }

        guard let c = commentURL, let url = URL(string: c) else {
            throw APIError.transport("このチャンネルはニコニコ実況に対応していません。")
        }
        let cs = URLSession.shared.webSocketTask(with: url)
        comment = cs
        cs.resume()
        try await cs.send(.string(JikkyoProtocol.threadRequest(threadID: threadID, threadKey: threadKey)))
        status = .connected
        comments = []
        onConnected()
        var initialDone = false
        // 最初に届く過去のコメントは、まとめて並べる
        var initial: [LiveComment] = []
        while !Task.isCancelled {
            guard case .string(let text) = try await cs.receive() else { continue }
            switch JikkyoProtocol.parseComment(text) {
            case .chat(let chat):
                if chat.isMine && initialDone { continue }
                if filter.isMuted(chat) { continue }
                if initialDone { append(chat, live: true) } else { initial.append(chat) }
            case .initialDone:
                if !initialDone { comments = Array(initial.suffix(400)) + comments }
                initialDone = true
                initial = []
            case .threadFailed(let code):
                throw APIError.transport("コメントサーバーに接続できません (\(code))")
            case .other:
                break
            }
        }
    }

    private func keepWatching(_ ws: URLSessionWebSocketTask, seat: Double) async {
        let keepTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(max(seat, 10)))
                if !Task.isCancelled { try? await ws.send(.string(JikkyoProtocol.keepSeat)) }
            }
        }
        defer { keepTask.cancel() }
        while !Task.isCancelled {
            guard let msg = try? await ws.receive() else { break }
            guard case .string(let text) = msg else { continue }
            switch JikkyoProtocol.parseWatch(text) {
            case .ping:
                try? await ws.send(.string(JikkyoProtocol.pong))
            case .postResult:
                finishPost(nil)
            case .error(let code):
                if postReply != nil { finishPost(JikkyoProtocol.message(forCode: code)) }
                else { disconnectReason = JikkyoProtocol.message(forCode: code) }
            case .disconnect(let reason):
                disconnectReason = JikkyoProtocol.message(forCode: reason)
            default:
                break
            }
            if disconnectReason != nil { break }
        }
        // 視聴セッションが切れたら、コメントの受信も切って両方をつなぎ直す
        if !Task.isCancelled { comment?.cancel(with: .goingAway, reason: nil) }
    }
}

/// 録画番組の過去ログ。再生位置に合わせてコメントを出す。
@Observable
final class VideoCommentFeed: CommentSource {
    private(set) var comments: [LiveComment] = []
    private(set) var status: CommentStatus = .idle
    /// 再生位置までに出たコメントの数。
    private(set) var passed = 0
    @ObservationIgnored private var all: [LiveComment] = []
    @ObservationIgnored private var lastTime = 0.0
    @ObservationIgnored private var pending: [LiveComment] = []

    func load(videoID: Int, client: APIClient, settings: AppSettings) async {
        status = .connecting
        comments = []
        all = []
        passed = 0
        do {
            let r = try await client.videoJikkyo(videoID)
            guard r.isSuccess else { status = .failed(r.detail); return }
            // 長い番組では十数万件になるので、画面の外で直す
            all = await Task.detached {
                r.comments.sorted { $0.time < $1.time }.enumerated().map { i, c in
                    LiveComment(id: i, text: c.text, userID: c.author, date: .now,
                                style: CommentStyle(color: c.color, position: CommentStyle.Position(type: c.type),
                                                    size: CommentStyle.Size(rawValue: c.size) ?? .medium), time: c.time)
                }
            }.value
            if Task.isCancelled { return }
            await apply(CommentFilter(settings.synced))
            status = .connected
        } catch {
            if !Task.isCancelled { status = .failed(error.localizedDescription) }
        }
    }

    /// 数万件になることがあるので、判定は画面の外で行う。
    func apply(_ filter: CommentFilter) async {
        let all = all
        comments = await Task.detached { all.filter { !filter.isMuted($0) } }.value
        passed = index(at: lastTime)
    }

    private func index(at time: Double) -> Int {
        var lo = 0, hi = comments.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if (comments[mid].time ?? 0) <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// 再生位置を進める。シークしたら、とばした分のコメントは流さない。
    func advance(to time: Double) {
        let i = index(at: time)
        if time >= lastTime, time - lastTime <= 3, i > passed { pending += comments[passed..<i] }
        if i != passed { passed = i }
        lastTime = time
    }

    func drainIncoming() -> [LiveComment] {
        defer { pending = [] }
        return pending
    }
}

extension CommentStyle.Position {
    /// 過去ログ API の type (top / right / bottom)。
    nonisolated init(type: String) {
        switch type {
        case "top": self = .top
        case "bottom": self = .bottom
        default: self = .scroll
        }
    }
}

// MARK: - コメントを流す

/// 弾幕の描画。各コメントの位置は流し始めてからの時間で決め、Canvas でまとめて描く。
struct CommentOverlay: View {
    let source: any CommentSource
    let lanes: CommentLanes
    /// 一時停止の間はコメントも止める。
    let running: Bool
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let shows = settings.local.showsComments
        TimelineView(.animation(paused: !shows || !running)) { ctx in
            Canvas { g, size in
                lanes.advance(to: ctx.date, running: running)
                lanes.ingest(source.drainIncoming(), size: size, scale: Double(settings.synced.commentFontSize) / 34,
                             speed: settings.synced.commentSpeedRate, unlimited: settings.local.showsAllComments)
                lanes.draw(in: &g, size: size, now: ctx.date, speed: settings.synced.commentSpeedRate)
            }
            // 縦長の画面では、映像の高さに合わせて流す (文字の大きさも映像に対して決まる)
            .modifier(VideoBounds())
        }
        .opacity(shows ? settings.local.commentOpacity : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 幅いっぱいに置いた 16:9 の映像より高くならないようにする。
private struct VideoBounds: ViewModifier {
    func body(content: Content) -> some View {
        GeometryReader { geo in
            content
                .frame(width: geo.size.width, height: min(geo.size.height, geo.size.width * 9 / 16))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }
}

final class CommentLanes {
    private struct Flying {
        var text: Text
        var width: CGFloat
        var y: CGFloat
        var start: TimeInterval
        var position: CommentStyle.Position
    }

    private var flying: [Flying] = []
    private var free: [CommentStyle.Position: [Int: TimeInterval]] = [:]
    private var clock: TimeInterval = 0
    private var last: Date?
    private let duration: TimeInterval = 5

    func clear() {
        flying = []
        free = [:]
    }

    func advance(to now: Date, running: Bool) {
        if running, let last { clock += min(max(now.timeIntervalSince(last), 0), 0.5) }
        last = now
    }

    func ingest(_ comments: [LiveComment], size: CGSize, scale: Double, speed: Double, unlimited: Bool) {
        guard size.height > 0 else { return }
        let base = max(12, size.height / 13) * scale
        let laneHeight = base * 1.2
        let count = max(1, Int(size.height / laneHeight))
        for c in comments {
            let fontSize = base * (c.style.size == .big ? 1.4 : c.style.size == .small ? 0.7 : 1)
            let font = UIFont.systemFont(ofSize: fontSize, weight: .bold)
            let width = (c.text as NSString).size(withAttributes: [.font: font]).width
            let position = c.style.position
            var lanes = free[position] ?? [:]
            // 空いた段がなければ、すべて表示する設定のときだけ重ねて出す
            guard let lane = (0..<count).first(where: { (lanes[$0] ?? 0) <= clock }) ?? (unlimited ? Int.random(in: 0..<count) : nil)
            else { continue }
            // 流すコメントは、前のコメントの尾が画面に入るまで次を出さない
            let hold = position == .scroll ? (width + 20) / ((size.width + width) / (duration / max(speed, 0.1))) : 3
            lanes[lane] = clock + hold
            free[position] = lanes
            let y = position == .bottom ? size.height - CGFloat(lane + 1) * laneHeight : CGFloat(lane) * laneHeight
            flying.append(Flying(text: Text(c.text).font(Font(font)).foregroundStyle(Color(hex: c.style.color) ?? .white),
                                 width: width, y: y + laneHeight / 2, start: clock, position: position))
        }
    }

    func draw(in g: inout GraphicsContext, size: CGSize, now: Date, speed: Double) {
        let d = duration / max(speed, 0.1)
        flying.removeAll { clock - $0.start > ($0.position == .scroll ? d : 3) }
        g.addFilter(.shadow(color: .black.opacity(0.8), radius: 1.5))
        for f in flying {
            let t = (clock - f.start) / d
            let x: CGFloat = f.position == .scroll ? size.width + f.width / 2 - CGFloat(t) * (size.width + f.width) : size.width / 2
            g.draw(f.text, at: CGPoint(x: x, y: f.y))
        }
    }
}

extension Color {
    init?(hex: String) {
        let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double(v >> 16 & 0xFF) / 255, green: Double(v >> 8 & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

// MARK: - コメント一覧と投稿

/// ライブは新しいコメントを、録画番組は再生位置のコメントを追いかける一覧。
struct CommentPanel: View {
    let session: PlayerSession
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var follows = true
    @State private var showsMuteSettings = false

    /// 録画番組で一覧に並べる範囲。過去ログは十数万件になることがあり、すべて並べると画面が固まる。
    @State private var window = 0..<0

    private var all: [LiveComment] { session.isLive ? session.live.comments : session.past.comments }
    private var comments: ArraySlice<LiveComment> {
        let all = all
        return session.isLive ? all[...] : all[window.clamped(to: 0..<all.count)]
    }
    private var status: CommentStatus { session.isLive ? session.live.status : session.past.status }
    /// 追いかける先のコメント。
    private var target: Int? {
        if session.isLive { return comments.last?.id }
        let all = session.past.comments
        return all.isEmpty ? nil : all[min(max(session.past.passed - 1, 0), all.count - 1)].id
    }

    /// 再生位置が範囲の端に近づいたら、範囲を取り直す。
    private func recenter() {
        let count = session.past.comments.count, i = session.past.passed
        let low = window.lowerBound == 0 || i - window.lowerBound > 100
        let high = window.upperBound == count || window.upperBound - i > 100
        let inside = window.upperBound <= count && window.contains(max(i - 1, 0)) && low
        if inside, !high, window.count < 2000 {
            // 下に足すだけなら、表示中の位置はずれない
            window = window.lowerBound..<min(count, i + 400)
        } else if !inside || !high {
            window = max(0, i - 400)..<min(count, i + 400)
        }
    }

    private func follow(_ proxy: ScrollViewProxy, animated: Bool) {
        let before = window
        if !session.isLive { recenter() }
        guard let target else { return }
        let smooth = animated && window.lowerBound == before.lowerBound && !reduceMotion
        // 並べ終えてから動かす
        Task {
            withAnimation(smooth ? .smooth(duration: 0.35) : nil) { proxy.scrollTo(target, anchor: .bottom) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                let target = self.target
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if !session.isLive, window.lowerBound > 0, !comments.isEmpty {
                            Button("前のコメントを表示") {
                                follows = false
                                let first = comments.first?.id
                                window = max(0, window.lowerBound - 400)..<window.upperBound
                                if let first { Task { proxy.scrollTo(first, anchor: .top) } }
                            }
                            .frame(minHeight: 44)
                        }
                        ForEach(comments) { c in
                            row(c)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                                .frame(minHeight: 32)
                                .background(c.id == target && !session.isLive ? Color.white.opacity(0.1) : .clear)
                        }
                        if !session.isLive, window.upperBound < session.past.comments.count, !comments.isEmpty {
                            // 下まで来たら続きを並べる
                            Color.clear.frame(height: 1)
                                .onAppear { if !follows { window = window.lowerBound..<min(session.past.comments.count, window.upperBound + 400) } }
                        }
                    }
                }
                // 開いたときと、過去のコメントがまとめて届いたときは、動かさずに末尾を出す
                .onChange(of: target, initial: true) { old, new in
                    if follows { follow(proxy, animated: old != nil && old != new && (session.isLive || abs((new ?? 0) - (old ?? 0)) < 30)) }
                }
                // ミュートで件数が変わったとき
                .onChange(of: session.past.comments.count) { if !session.isLive { recenter() } }
                .onScrollPhaseChange { _, phase, context in
                    if phase == .interacting { follows = false }
                    // 自分で末尾まで戻ったら、また追いかける
                    let g = context.geometry
                    if phase == .idle, session.isLive, !follows, g.visibleRect.maxY > g.contentSize.height - 200 { follows = true }
                }
                .onChange(of: follows, initial: true) { _, on in session.live.isReadingBack = !on }
                .onDisappear { session.live.isReadingBack = false }
                .overlay(alignment: .bottom) {
                    if !follows, !comments.isEmpty {
                        Button(session.isLive ? "最新のコメントへ" : "再生位置へ", systemImage: "arrow.down") {
                            follows = true
                            follow(proxy, animated: false)
                        }
                        .buttonStyle(.glass)
                        .padding(.bottom, 8)
                    }
                }
            }
            .overlay {
                switch status {
                case .connecting: ProgressView()
                case .failed(let m):
                    ContentUnavailableView("コメントを受信できません", systemImage: "exclamationmark.bubble", description: Text(m))
                default: if comments.isEmpty { Text("コメントはまだありません").foregroundStyle(.secondary) }
                }
            }
            HStack(spacing: 4) {
                if session.isLive { CommentComposer(session: session) } else { Spacer() }
                Button("コメントの設定", systemImage: "slider.horizontal.3") { showsMuteSettings = true }
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .sheet(isPresented: $showsMuteSettings) {
            NavigationStack {
                Form {
                    CommentDisplaySections()
                    CommentMuteSections()
                }
                .navigationTitle("コメントの設定")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(role: .close) { showsMuteSettings = false } }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func row(_ c: LiveComment) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(c.text).font(.callout).foregroundStyle(c.isMine ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            Spacer(minLength: 0)
            Text(c.time.map(Format.clock) ?? c.date.formatted(.dateTime.hour().minute().second()))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
        .onTapGesture { if let t = c.time { session.player.seek(to: t); follows = true } }
        .contextMenu {
            if let t = c.time { Button("この場面から再生", systemImage: "play") { session.player.seek(to: t) } }
            Button("コピー", systemImage: "doc.on.doc") { UIPasteboard.general.string = c.text }
            if !c.isMine {
                Button("このコメントをミュート", systemImage: "speaker.slash") { settings.synced.mute(comment: c.text) }
                if !c.userID.isEmpty {
                    Button("このユーザーをミュート", systemImage: "person.slash") { settings.synced.mute(userID: c.userID) }
                }
            }
        }
    }
}

/// コメントの入力欄。
private struct CommentComposer: View {
    let session: PlayerSession
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var text = ""
    @State private var color = "white"
    @State private var position = CommentStyle.Position.scroll
    @State private var size = CommentStyle.Size.medium
    @State private var sending = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Picker("色", selection: $color) {
                    ForEach(CommentStyle.postColors, id: \.name) { c in
                        Label { Text(Self.colorLabels[c.name] ?? c.name) } icon: {
                            Image(systemName: "circle.fill").symbolRenderingMode(.palette).foregroundStyle(Color(hex: c.hex) ?? .white)
                        }
                        .tag(c.name)
                    }
                }
                Picker("位置", selection: $position) {
                    Text("上に固定").tag(CommentStyle.Position.top)
                    Text("流す").tag(CommentStyle.Position.scroll)
                    Text("下に固定").tag(CommentStyle.Position.bottom)
                }
                Picker("大きさ", selection: $size) {
                    Text("大").tag(CommentStyle.Size.big)
                    Text("中").tag(CommentStyle.Size.medium)
                    Text("小").tag(CommentStyle.Size.small)
                }
            } label: {
                Image(systemName: "paintpalette").frame(width: 32, height: 32)
            }
            .tint(Color(hex: CommentStyle.colors[color] ?? "") ?? .white)
            .accessibilityLabel("コメントの色・位置・大きさ")
            TextField("コメントする", text: $text)
                .submitLabel(.send)
                .focused($focused)
                .onSubmit { Task { await send() } }
            Button("送信", systemImage: "paperplane.fill") { Task { await send() } }
                .labelStyle(.iconOnly)
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || sending || !session.live.watching)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .onChange(of: session.commentFocusRequests) { focused = true }
    }

    private static let colorLabels = ["white": "白", "red": "赤", "pink": "ピンク", "orange": "オレンジ", "yellow": "黄", "green": "緑",
                                      "cyan": "水色", "blue": "青"]

    private func send() async {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !sending else { return }
        sending = true
        defer { sending = false }
        if settings.synced.prefersPostingToNicolive, !session.live.usesNicolive, model.user?.niconicoUserID == nil {
            session.show("ニコニコアカウントと連携していないため、NX-Jikkyo にコメントします")
        }
        if let e = await session.live.post(t, color: color, position: position, size: size) {
            session.show(e)
        } else {
            text = ""
            if settings.synced.closesCommentFormAfterSending { focused = false } else { focused = true }
        }
    }
}

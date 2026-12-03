import KonomiCore
import Observation
import SwiftUI

/// 流すコメントの出どころ (ライブのセッションか、録画番組の過去ログ)。
protocol CommentSource: AnyObject {
    func drainIncoming() -> [LiveComment]
}

/// ニコニコ実況のコメントを受信・投稿する (視聴セッションとコメントセッションの 2 本の WebSocket)。
@Observable
final class LiveCommentSession: CommentSource {
    enum Status: Equatable { case idle, connecting, connected, failed(String) }

    private(set) var status: Status = .idle
    private(set) var comments: [LiveComment] = []
    /// 画面に流す新着コメント (受信順)。描画のたびに取り出すので監視しない。
    @ObservationIgnored private var incoming: [LiveComment] = []
    var canPost: Bool { watch != nil && status == .connected }

    @ObservationIgnored private var watch: URLSessionWebSocketTask?
    @ObservationIgnored private var comment: URLSessionWebSocketTask?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var vposBase: Date?
    @ObservationIgnored private var mutedKeywords: [String] = []
    @ObservationIgnored private var mutedUsers: Set<String> = []

    func start(channelID: String, client: APIClient, settings: AppSettings) {
        stop()
        mutedKeywords = settings.mutedKeywords
        mutedUsers = Set(settings.mutedUserIDs)
        status = .connecting
        tasks.append(Task { await run(channelID: channelID, client: client) })
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        watch?.cancel(with: .goingAway, reason: nil)
        comment?.cancel(with: .goingAway, reason: nil)
        watch = nil
        comment = nil
        status = .idle
    }

    /// 流し終えたコメントを取り出す。
    func drainIncoming() -> [LiveComment] {
        defer { incoming = [] }
        return incoming
    }

    func post(_ text: String, color: String, position: CommentStyle.Position, size: CommentStyle.Size) {
        guard let watch else { return }
        let vpos = Int(((Date.now.timeIntervalSince(vposBase ?? .now)) * 100).rounded())
        watch.send(.string(JikkyoProtocol.postComment(text: text, color: color, position: position, size: size, vpos: vpos))) { _ in }
        let mine = LiveComment(id: -Int(Date.now.timeIntervalSince1970 * 1000), text: text, userID: "", date: .now,
                               style: CommentStyle(color: CommentStyle.colors[color] ?? "#FFEAEA", position: position, size: size),
                               isMine: true)
        append(mine, live: true)
    }

    private func append(_ c: LiveComment, live: Bool) {
        comments.append(c)
        if comments.count > 500 { comments.removeFirst(comments.count - 500) }
        if live { incoming.append(c) }
    }

    private func run(channelID: String, client: APIClient) async {
        var attempt = 0
        while !Task.isCancelled {
            do {
                let info = try await client.jikkyo(channelID: channelID)
                try await connect(info)
                attempt = 0
            } catch is CancellationError {
                return
            } catch {
                status = .failed(error.localizedDescription)
            }
            attempt += 1
            try? await Task.sleep(for: .seconds(min(30, 3 * attempt)))
        }
    }

    private func connect(_ info: JikkyoWebSocketInfo) async throws {
        var commentURL = info.commentSessionURL
        var threadID = ""
        var threadKey: String?

        if let w = info.watchSessionURL, let url = URL(string: w) {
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
                    threadKey = hashed.map { "nicolive:\($0)" }
                    vposBase = base
                    break loop
                case .ping: try await ws.send(.string(JikkyoProtocol.pong))
                case .error(let code): throw APIError.transport("ニコニコ実況に接続できません (\(code))")
                case .disconnect(let r): throw APIError.transport("ニコニコ実況から切断されました (\(r))")
                default: break
                }
            }
            tasks.append(Task { await keepWatching(ws) })
        }

        guard let c = commentURL, let url = URL(string: c) else {
            throw APIError.transport("このチャンネルはニコニコ実況に対応していません。")
        }
        let cs = URLSession.shared.webSocketTask(with: url)
        comment = cs
        cs.resume()
        try await cs.send(.string(JikkyoProtocol.threadRequest(threadID: threadID, threadKey: threadKey)))
        status = .connected
        var initialDone = false
        while !Task.isCancelled {
            guard case .string(let text) = try await cs.receive() else { continue }
            switch JikkyoProtocol.parseComment(text) {
            case .chat(let chat):
                if JikkyoProtocol.isMuted(chat, keywords: mutedKeywords, userIDs: mutedUsers) { continue }
                if chat.isMine && initialDone { continue }
                append(chat, live: initialDone)
            case .initialDone:
                initialDone = true
            case .threadFailed(let code):
                throw APIError.transport("コメントサーバーに接続できません (\(code))")
            case .other:
                break
            }
        }
    }

    private func keepWatching(_ ws: URLSessionWebSocketTask) async {
        var keepTask: Task<Void, Never>?
        defer { keepTask?.cancel() }
        while !Task.isCancelled {
            guard let msg = try? await ws.receive() else { return }
            guard case .string(let text) = msg else { continue }
            switch JikkyoProtocol.parseWatch(text) {
            case .ping:
                try? await ws.send(.string(JikkyoProtocol.pong))
            case .seat(let interval):
                keepTask?.cancel()
                keepTask = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(max(interval, 10)))
                        try? await ws.send(.string(JikkyoProtocol.keepSeat))
                    }
                }
            default:
                break
            }
        }
    }
}

// MARK: - コメントを流す

/// 弾幕の描画。各コメントの位置は受け取った時刻から計算し、Canvas でまとめて描く。
struct CommentOverlay: View {
    let session: any CommentSource
    @Environment(AppSettings.self) private var settings
    @State private var lanes = CommentLanes()

    var body: some View {
        TimelineView(.animation(paused: !settings.showsComments)) { ctx in
            Canvas { g, size in
                lanes.ingest(session.drainIncoming(), now: ctx.date, size: size, scale: settings.commentSize)
                lanes.draw(in: &g, size: size, now: ctx.date, speed: settings.commentSpeed)
            }
        }
        .opacity(settings.showsComments ? settings.commentOpacity : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

final class CommentLanes {
    struct Flying {
        var text: Text
        var width: CGFloat
        var y: CGFloat
        var start: Date
        var position: CommentStyle.Position
    }

    private var flying: [Flying] = []
    private var laneFree: [Int: Date] = [:]
    private var fixedFree: [CommentStyle.Position: [Int: Date]] = [:]
    private let duration: TimeInterval = 5

    func ingest(_ comments: [LiveComment], now: Date, size: CGSize, scale: Double) {
        guard size.height > 0 else { return }
        let base = max(14, size.height / 13) * scale
        for c in comments {
            let fontSize = base * (c.style.size == .big ? 1.4 : c.style.size == .small ? 0.7 : 1)
            let color = Color(hex: c.style.color) ?? .white
            let text = Text(c.text).font(.system(size: fontSize, weight: .bold)).foregroundStyle(color)
            let width = CGFloat(c.text.count) * fontSize
            let laneHeight = base * 1.2
            let count = max(1, Int(size.height / laneHeight))
            var lane = 0
            if c.style.position == .scroll {
                lane = (0..<count).first { (laneFree[$0] ?? .distantPast) <= now } ?? Int.random(in: 0..<count)
                // 次のコメントが追いつかないよう、前のコメントの尾が画面に入るまで空けない
                let speed = (size.width + width) / duration
                laneFree[lane] = now.addingTimeInterval(TimeInterval((width + 20) / speed))
            } else {
                var free = fixedFree[c.style.position] ?? [:]
                lane = (0..<count).first { (free[$0] ?? .distantPast) <= now } ?? 0
                free[lane] = now.addingTimeInterval(3)
                fixedFree[c.style.position] = free
            }
            let y = c.style.position == .bottom ? size.height - CGFloat(lane + 1) * laneHeight : CGFloat(lane) * laneHeight
            flying.append(Flying(text: text, width: width, y: y + laneHeight / 2, start: now, position: c.style.position))
        }
    }

    func draw(in g: inout GraphicsContext, size: CGSize, now: Date, speed: Double) {
        let d = duration / max(speed, 0.1)
        flying.removeAll { now.timeIntervalSince($0.start) > ($0.position == .scroll ? d : 3) }
        g.addFilter(.shadow(color: .black.opacity(0.8), radius: 1.5))
        for f in flying {
            let t = now.timeIntervalSince(f.start)
            let x: CGFloat = f.position == .scroll ? size.width + f.width / 2 - CGFloat(t / d) * (size.width + f.width) : size.width / 2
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

struct CommentPanel: View {
    let session: LiveCommentSession
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var color = "white"
    @State private var position = CommentStyle.Position.scroll
    @State private var size = CommentStyle.Size.medium

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List(session.comments) { c in
                    HStack(alignment: .firstTextBaseline) {
                        Text(c.text).font(.callout).foregroundStyle(c.isMine ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        Spacer()
                        Text(c.date.formatted(.dateTime.hour().minute().second())).font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .id(c.id)
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: session.comments.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            .overlay {
                switch session.status {
                case .connecting: ProgressView()
                case .failed(let m): ContentUnavailableView("コメントを受信できません", systemImage: "bubble.left.and.exclamationmark.bubble.right", description: Text(m))
                default: if session.comments.isEmpty { Text("コメントはまだありません").foregroundStyle(.secondary) }
                }
            }
            HStack(spacing: 8) {
                Menu {
                    Picker("色", selection: $color) {
                        ForEach(CommentStyle.postColors, id: \.name) { c in
                            Label { Text(c.name) } icon: { Image(systemName: "circle.fill").foregroundStyle(Color(hex: c.hex) ?? .white) }
                                .tag(c.name)
                        }
                    }
                    Picker("位置", selection: $position) {
                        Text("流す").tag(CommentStyle.Position.scroll)
                        Text("上").tag(CommentStyle.Position.top)
                        Text("下").tag(CommentStyle.Position.bottom)
                    }
                    Picker("大きさ", selection: $size) {
                        Text("大").tag(CommentStyle.Size.big)
                        Text("中").tag(CommentStyle.Size.medium)
                        Text("小").tag(CommentStyle.Size.small)
                    }
                } label: {
                    Image(systemName: "paintpalette").frame(width: 32, height: 32)
                }
                TextField(model.user?.niconicoUserName == nil ? "ニコニコと連携すると投稿できます" : "コメントする", text: $text)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .disabled(model.user?.niconicoUserName == nil)
                Button("送信", systemImage: "paperplane.fill", action: send)
                    .labelStyle(.iconOnly)
                    .disabled(text.isEmpty || !session.canPost)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .padding(8)
        }
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, session.canPost else { return }
        session.post(t, color: color, position: position, size: size)
        text = ""
    }
}

/// 録画番組の過去ログ。再生位置に合わせてコメントを出す。
@Observable
final class VideoCommentFeed: CommentSource {
    private(set) var all: [LiveComment] = []
    private(set) var status: LiveCommentSession.Status = .idle
    @ObservationIgnored private var times: [Double] = []
    @ObservationIgnored private var cursor = 0
    @ObservationIgnored private var lastTime = 0.0
    @ObservationIgnored private var pending: [LiveComment] = []

    func load(videoID: Int, client: APIClient, settings: AppSettings) async {
        status = .connecting
        do {
            let r = try await client.videoJikkyo(videoID)
            guard r.isSuccess else { status = .failed(r.detail); return }
            let muted = Set(settings.mutedUserIDs)
            let pairs = r.comments.enumerated().compactMap { i, c -> (Double, LiveComment)? in
                let lc = LiveComment(id: i, text: c.text, userID: c.author, date: .now,
                                     style: CommentStyle(color: c.color, position: CommentStyle.Position(type: c.type),
                                                         size: CommentStyle.Size(rawValue: c.size) ?? .medium))
                return JikkyoProtocol.isMuted(lc, keywords: settings.mutedKeywords, userIDs: muted) ? nil : (c.time, lc)
            }.sorted { $0.0 < $1.0 }
            times = pairs.map(\.0)
            all = pairs.map(\.1)
            status = .connected
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// 再生位置を進める。シークしたら出す位置を探し直す。
    func advance(to time: Double) {
        if time < lastTime || time - lastTime > 3 {
            cursor = times.firstIndex { $0 >= time } ?? times.count
        } else {
            while cursor < times.count && times[cursor] <= time {
                pending.append(all[cursor])
                cursor += 1
            }
        }
        lastTime = time
    }

    func drainIncoming() -> [LiveComment] {
        defer { pending = [] }
        return pending
    }
}

extension CommentStyle.Position {
    /// 過去ログ API の type (top / right / bottom)。
    init(type: String) {
        switch type {
        case "top": self = .top
        case "bottom": self = .bottom
        default: self = .scroll
        }
    }
}

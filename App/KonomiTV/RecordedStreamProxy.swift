import Foundation
import KonomiCore
import Network

/// 録画番組の HLS を libVLC に渡す前に直す、アプリの中だけの小さな HTTP サーバー。
///
/// libVLC は HLS の区切りを自分で取りに行くので、途中で直すには取りに行く先を差し替えるしかない。
/// 端末の中 (127.0.0.1) からだけ、番組ごとに作る推測できないパスで応える。
actor RecordedStreamProxy {
    nonisolated static let shared = RecordedStreamProxy()

    private nonisolated struct Stream {
        /// サーバーの `…/streams/video/ID/画質/`
        var base: URL
        var remuxer = RecordedStreamRemuxer()
        var loading: Task<(Int, Data), Never>?
    }

    private var streams: [String: Stream] = [:]
    private var listener: NWListener?
    private var port: NWEndpoint.Port?
    private var starting: Task<Void, Never>?
    private let queue = DispatchQueue(label: "recorded-stream-proxy")

    /// プレイリストの URL を、このサーバーを通す URL に直す。
    func open(_ playlist: URL) async -> URL? {
        await ensureRunning()
        guard let port, var c = URLComponents(url: playlist, resolvingAgainstBaseURL: false) else { return nil }
        let id = UUID().uuidString
        streams[id] = Stream(base: playlist.deletingLastPathComponent())
        c.scheme = "http"
        c.user = nil
        c.password = nil
        c.host = "127.0.0.1"
        c.port = Int(port.rawValue)
        c.path = "/\(id)/playlist"
        return c.url
    }

    func close(_ url: URL) {
        let id = url.pathComponents.dropFirst().first ?? ""
        streams[id]?.loading?.cancel()
        streams[id] = nil
    }

    /// アプリが休止している間に、システムが待ち受けを閉じることがある。戻ったときに確かめ、同じ番号で開き直す。
    func recover() async {
        if !streams.isEmpty { await ensureRunning() }
    }

    /// 2 つの画面から同時に頼まれても、待ち受けは 1 つだけ開く。
    private func ensureRunning() async {
        if let starting { return await starting.value }
        let task = Task { if await !isAlive() { await start() } }
        starting = task
        await task.value
        starting = nil
    }

    private func isAlive() async -> Bool {
        guard listener != nil, let port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)/") else { return false }
        var r = URLRequest(url: url)
        r.timeoutInterval = 1
        return (try? await URLSession.shared.data(for: r)) != nil
    }

    private func start() async {
        listener?.cancel()
        listener = nil
        // 前と同じ番号が使えなければ、空いている番号で開く
        for wanted in [port, nil] where listener == nil {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: wanted ?? .any)
            guard let l = try? NWListener(using: parameters) else { continue }
            l.newConnectionHandler = { [weak self, queue] c in
                c.start(queue: queue)
                Task { await self?.serve(c) }
            }
            let ready = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                let once = Once()
                l.stateUpdateHandler = { s in
                    switch s {
                    case .ready: if once.take() { done.resume(returning: true) }
                    case .failed, .cancelled, .waiting: if once.take() { done.resume(returning: false) }
                    default: break
                    }
                }
                l.start(queue: queue)
            }
            if ready {
                listener = l
                port = l.port
            } else {
                l.cancel()
            }
        }
    }

    // MARK: - 応答

    private func serve(_ c: NWConnection) async {
        defer { c.cancel() }
        guard let target = await Self.readTarget(c) else { return }
        let (status, type, body) = await respond(to: target)
        let head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            c.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true,
                   completion: .contentProcessed { _ in done.resume() })
        }
        // 送り終えたデータを相手が読み切る前に切らない
        _ = await Self.receive(c)
    }

    private func respond(to target: String) async -> (Int, String, Data) {
        guard let c = URLComponents(string: target) else { return (400, "text/plain", Data()) }
        let parts = c.path.split(separator: "/").map(String.init)
        guard parts.count == 2, let stream = streams[parts[0]], ["playlist", "segment"].contains(parts[1]),
              var u = URLComponents(url: stream.base.appending(path: parts[1]), resolvingAgainstBaseURL: false)
        else { return (404, "text/plain", Data()) }
        u.percentEncodedQuery = c.percentEncodedQuery
        guard let url = u.url else { return (400, "text/plain", Data()) }
        guard parts[1] == "segment" else {
            let (status, data) = await Self.load(url)
            return (status, "application/vnd.apple.mpegurl", data)
        }
        // 位置を動かすと前の区切りは要らなくなる。頼み続けると、サーバーが前の位置からのエンコードに戻ってしまう
        stream.loading?.cancel()
        let task = Task { await Self.load(url) }
        streams[parts[0]]?.loading = task
        let (status, data) = await task.value
        guard status == 200, !task.isCancelled, var remuxer = streams[parts[0]]?.remuxer else { return (status, "text/plain", data) }
        let sequence = c.queryItems?.first { $0.name == "sequence" }?.value.flatMap(Int.init) ?? 0
        let result = remuxer.remux(data, sequence: sequence)
        streams[parts[0]]?.remuxer = remuxer
        return (200, "video/mp2t", result)
    }

    /// エンコードの準備が間に合わないと、サーバーはエラーを返すことがある。少し待って頼み直す。
    private nonisolated static func load(_ url: URL) async -> (Int, Data) {
        var last = (502, Data())
        for attempt in 0..<4 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(500)) }
            if Task.isCancelled { break }
            var r = URLRequest(url: url)
            r.timeoutInterval = 60
            guard let (data, response) = try? await URLSession.shared.data(for: r) else { continue }
            last = ((response as? HTTPURLResponse)?.statusCode ?? 502, data)
            if last.0 == 200 { break }
        }
        return last
    }

    /// `GET /… HTTP/1.1` の行き先。
    private nonisolated static func readTarget(_ c: NWConnection) async -> String? {
        var head = Data()
        while head.range(of: Data("\r\n\r\n".utf8)) == nil {
            guard head.count < 16_384, let d = await receive(c) else { return nil }
            head += d
        }
        let line = String(decoding: head, as: UTF8.self).prefix { $0 != "\r\n" && $0 != "\r" }.split(separator: " ")
        return line.count == 3 && line[0] == "GET" ? String(line[1]) : nil
    }

    private nonisolated static func receive(_ c: NWConnection) async -> Data? {
        await withCheckedContinuation { (done: CheckedContinuation<Data?, Never>) in
            c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { d, _, _, _ in
                done.resume(returning: d?.isEmpty == false ? d : nil)
            }
        }
    }
}

/// 続きを 1 度だけ呼ぶための印。
private nonisolated final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func take() -> Bool { lock.withLock { defer { used = true }; return !used } }
}

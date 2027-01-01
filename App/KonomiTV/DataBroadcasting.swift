import KonomiCore
import Observation
import SwiftUI
import WebKit

/// データ放送 (web-bml を WKWebView で動かす)。ページとの橋渡しと状態を持つ。
@Observable
final class DataBroadcasting: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    enum State: String { case off, loading, ready, visible, invisible, unavailable, error }

    private(set) var state: State = .off
    private(set) var enabledKeys: Set<String> = ["d"]
    /// 映像を置く矩形 (ページ全体を 1 とした割合)。nil なら全面。
    private(set) var videoRect: CGRect?
    private(set) var errorMessage: String?

    @ObservationIgnored private(set) var webView: WKWebView?
    /// d ボタンを押してから画面が出るまで。
    private(set) var isOpening = false
    /// 押し直しても画面が出なかった。
    private(set) var gaveUp = false
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var size = CGSize.zero
    @ObservationIgnored private var handler: BMLSchemeHandler?
    /// 放送波から読んだ現在の番組の event_id が届いたときに呼ぶ。
    @ObservationIgnored var onPresentEvent: ((Int) -> Void)?

    /// データ放送が受信機に書き込んだデータ (NVRAM)。
    private static let storageKey = "bmlStorage"
    static func clearStorage() { UserDefaults.standard.removeObject(forKey: storageKey) }

    static let scheme = "konomitv-bml"

    /// `shows` なら、読み込めたら画面を出すところまで進める。
    func start(channel: Channel, quality: String, client: APIClient, settings: LocalSettings, shows: Bool) {
        stop()
        let handler = BMLSchemeHandler(client: client)
        self.handler = handler
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(handler, forURLScheme: Self.scheme)
        config.allowsInlineMediaPlayback = true
        config.userContentController.add(WeakMessageHandler(self), name: "bml")
        let page: [String: Any] = [
            "channelId": channel.displayChannelID, "channelName": channel.name,
            "networkId": channel.networkID, "serviceId": channel.serviceID,
            "quality": quality, "apiBase": "\(Self.scheme)://app/api",
            "internetAccess": settings.dataBroadcastingInternet,
            "receiverInfo": DataBroadcastingArea.receiverInfo(zipCode: settings.zipCode, prefecture: settings.prefecture),
            "storage": UserDefaults.standard.dictionary(forKey: Self.storageKey) as? [String: String] ?? [:],
        ]
        let json = (try? JSONSerialization.data(withJSONObject: page)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        config.userContentController.addUserScript(WKUserScript(source: "window.__KonomiBMLConfig = \(json);",
                                                                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isUserInteractionEnabled = false
        web.navigationDelegate = self
        webView = web
        state = .loading
        if shows { beginOpening() }
        web.load(URLRequest(url: URL(string: "\(Self.scheme)://app/index.html")!))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let page = size.width > 0 ? "{pageSize: {width: \(Int(size.width)), height: \(Int(size.height))}}" : ""
        call("KonomiBML.start(\(page))")
    }

    /// ページのプロセスが終わらされたら、もう一度 d で始め直せるようにする。
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        finishOpening()
        videoRect = nil
        state = .error
    }

    /// 出るまでの d の押し直しはページ (KonomiBML.show) がする。ここでは、いつまでも出ないときにやめる。
    private func beginOpening() {
        isOpening = true
        opening = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            guard let self, !Task.isCancelled else { return }
            self.stop()
            self.gaveUp = true
        }
    }

    private func finishOpening() {
        opening?.cancel()
        opening = nil
        isOpening = false
    }

    func stop() {
        finishOpening()
        gaveUp = false
        webView?.evaluateJavaScript("window.KonomiBML && KonomiBML.stop()")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "bml")
        webView = nil
        handler = nil
        state = .off
        errorMessage = nil
        videoRect = nil
        enabledKeys = ["d"]
    }

    func press(_ key: String) {
        call("KonomiBML.key('\(key)', true)")
        call("KonomiBML.key('\(key)', false)")
    }

    func toggle() { call("KonomiBML.toggle()") }

    func resize(_ size: CGSize) {
        guard size.width > 0 else { return }
        self.size = size
        call("KonomiBML.resize(\(Int(size.width)), \(Int(size.height)))")
    }

    private func call(_ js: String) {
        webView?.evaluateJavaScript("window.KonomiBML && \(js)", completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "state":
            if let s = (body["state"] as? String).flatMap(State.init(rawValue:)) {
                state = s
                switch s {
                case .ready, .invisible: if isOpening { call("KonomiBML.show()") }
                case .visible, .unavailable, .error: finishOpening()
                case .off, .loading: break
                }
            }
        case "usedKeys":
            enabledKeys = Set(body["keys"] as? [String] ?? ["d"])
        case "videoRect":
            if let r = body["rect"] as? [String: Double], let p = body["pageSize"] as? [String: Double],
               let pw = p["width"], let ph = p["height"], pw > 0, ph > 0 {
                videoRect = CGRect(x: (r["left"] ?? 0) / pw, y: (r["top"] ?? 0) / ph,
                                   width: (r["width"] ?? pw) / pw, height: (r["height"] ?? ph) / ph)
            } else {
                videoRect = nil
            }
        case "storage":
            guard let key = body["key"] as? String else { return }
            var saved = UserDefaults.standard.dictionary(forKey: Self.storageKey) ?? [:]
            saved[key] = body["value"] as? String
            UserDefaults.standard.set(saved, forKey: Self.storageKey)
        case "programPF":
            if body["presentOrFollowing"] as? String == "Present", let p = body["program"] as? [String: Any], let id = p["event_id"] as? Int {
                onPresentEvent?(id)
            }
        case "error":
            errorMessage = [body["title"] as? String, body["message"] as? String].compactMap { $0 }.joined(separator: "\n")
        default:
            break
        }
    }
}

/// WKUserContentController が持つ強参照で循環しないようにする。
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: DataBroadcasting?
    init(_ target: DataBroadcasting) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

/// `konomitv-bml://app/...` を返す。ページのファイルはアプリ内から、`/api/...` はサーバーへ中継する。
final class BMLSchemeHandler: NSObject, WKURLSchemeHandler {
    private let client: APIClient
    private var running: [ObjectIdentifier: BMLRelay] = [:]

    init(client: APIClient) { self.client = client }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        // パスに URL を含む API があるので、つなぎ直しても符号化を変えない
        let path = url.path(percentEncoded: true)
        if path.hasPrefix("/api/") {
            let base = client.baseURL.absoluteString.hasSuffix("/") ? String(client.baseURL.absoluteString.dropLast()) : client.baseURL.absoluteString
            guard let target = URL(string: base + path + (url.query(percentEncoded: true).map { "?\($0)" } ?? "")) else {
                task.didFailWithError(URLError(.badURL))
                return
            }
            var r = URLRequest(url: target)
            r.httpMethod = task.request.httpMethod ?? "GET"
            r.httpBody = task.request.httpBody ?? task.request.httpBodyStream.map(Self.read)
            r.timeoutInterval = 3600
            if let type = task.request.value(forHTTPHeaderField: "Content-Type") { r.setValue(type, forHTTPHeaderField: "Content-Type") }
            if let t = client.token { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
            let id = ObjectIdentifier(task)
            let relay = BMLRelay(task) { [weak self] in self?.running[id] = nil }
            running[id] = relay
            relay.start(r)
        } else {
            let name = path == "/" ? "index.html" : String(path.dropFirst())
            guard let root = Bundle.main.url(forResource: "BML", withExtension: nil),
                  let data = try? Data(contentsOf: root.appending(path: name)) else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                            headerFields: ["Content-Type": Self.mime(name)])!)
            task.didReceive(data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var out = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { return out }
            out.append(contentsOf: buffer[..<n])
        }
    }

    private static func mime(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "js": "text/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "woff2": "font/woff2"
        case "txt": "text/plain; charset=utf-8"
        default: "application/octet-stream"
        }
    }
}

/// サーバーの応答を、届いたそばからページに渡す (PSI/SI アーカイブデータは終わりのないストリーム)。
/// WKURLSchemeTask はメインスレッドでだけ触り、止められたあとは何も送らない (送ると例外になる)。
private final class BMLRelay: NSObject {
    private let task: any WKURLSchemeTask
    private let onFinish: () -> Void
    private var session: URLSession?
    private var done = false

    init(_ task: any WKURLSchemeTask, onFinish: @escaping () -> Void) {
        self.task = task
        self.onFinish = onFinish
    }

    func start(_ request: URLRequest) {
        let s = URLSession(configuration: .ephemeral, delegate: Receiver(self), delegateQueue: .main)
        session = s
        s.dataTask(with: request).resume()
    }

    func cancel() {
        done = true
        session?.invalidateAndCancel()
    }

    private func respond(_ response: URLResponse) {
        guard !done, let url = task.request.url else { return }
        let http = response as? HTTPURLResponse
        task.didReceive(HTTPURLResponse(
            url: url, statusCode: http?.statusCode ?? 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": http?.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"])!)
    }

    private func receive(_ data: Data) { if !done { task.didReceive(data) } }

    private func finish(_ error: Error?) {
        session?.finishTasksAndInvalidate()
        guard !done else { return }
        done = true
        if let error { task.didFailWithError(error) } else { task.didFinish() }
        onFinish()
    }

    /// URLSession はデリゲートを強く持つので、中継とは別の物にして循環させない。delegateQueue は main。
    private nonisolated final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private weak var relay: BMLRelay?
        init(_ relay: BMLRelay) { self.relay = relay }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            MainActor.assumeIsolated { relay?.respond(response) }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            MainActor.assumeIsolated { relay?.receive(data) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            MainActor.assumeIsolated { relay?.finish(error) }
        }
    }
}

struct DataBroadcastingLayer: UIViewRepresentable {
    let controller: DataBroadcasting

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = .clear
        host.isUserInteractionEnabled = false
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {
        guard let web = controller.webView, web.superview !== host else { return }
        host.subviews.forEach { $0.removeFromSuperview() }
        web.frame = host.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(web)
    }
}

/// データ放送のリモコン。
struct RemoteControlPanel: View {
    let controller: DataBroadcasting
    let close: () -> Void

    private let colors: [(String, Color, String)] = [("blue", .blue, "青"), ("red", .red, "赤"), ("green", .green, "緑"), ("yellow", .yellow, "黄")]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("リモコン").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 44, height: 44).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("リモコンを閉じる")
            }
            .padding(.leading)
            .frame(minHeight: 50)
            Divider()
            // 横向きの iPhone のように低い画面では、はみ出した分をスクロールで見せる
            ScrollView { keys.frame(maxWidth: .infinity) }
                .scrollBounceBehavior(.basedOnSize)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var keys: some View {
        VStack(spacing: 18) {
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    key("d", Text("d").font(.title3.bold()), label: "データ")
                    key("up", Image(systemName: "chevron.up"), label: "上")
                    key("back", Image(systemName: "arrow.uturn.backward"), label: "戻る")
                }
                GridRow {
                    key("left", Image(systemName: "chevron.left"), label: "左")
                    key("enter", Text("決定").font(.callout.bold()), label: "決定")
                    key("right", Image(systemName: "chevron.right"), label: "右")
                }
                GridRow { Color.clear.frame(width: 1, height: 1); key("down", Image(systemName: "chevron.down"), label: "下"); Color.clear.frame(width: 1, height: 1) }
            }
            HStack(spacing: 10) {
                ForEach(colors, id: \.0) { name, color, label in
                    Button { controller.press(name) } label: {
                        Capsule().fill(color).frame(width: 40, height: 28)
                    }
                    .disabled(!controller.enabledKeys.contains(name))
                    .accessibilityLabel(label)
                }
            }
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(0..<3) { row in
                    GridRow {
                        ForEach(1...4, id: \.self) { col in
                            let n = row * 4 + col
                            key("\(n)", Text("\(n)").font(.body.monospacedDigit()), label: "\(n)")
                        }
                    }
                }
            }
        }
        .buttonStyle(.glass)
        .tint(.primary)
        .padding(.horizontal, 8)
        .padding(.vertical, 20)
    }

    private func key<L: View>(_ name: String, _ content: L, label: String) -> some View {
        Button { controller.press(name) } label: { content.frame(width: 40, height: 32) }
            .disabled(!controller.enabledKeys.contains(name))
            .accessibilityLabel(label)
    }
}

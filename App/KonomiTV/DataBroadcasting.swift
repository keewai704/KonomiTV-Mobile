import KonomiCore
import Observation
import SwiftUI
import WebKit

/// データ放送 (web-bml を WKWebView で動かす)。ページとの橋渡しと状態を持つ。
@Observable
final class DataBroadcasting: NSObject, WKScriptMessageHandler {
    enum State: String { case off, loading, ready, visible, invisible, unavailable, error }

    private(set) var state: State = .off
    private(set) var enabledKeys: Set<String> = ["d"]
    /// 映像を置く矩形 (ページ全体を 1 とした割合)。nil なら全面。
    private(set) var videoRect: CGRect?
    private(set) var errorMessage: String?

    @ObservationIgnored private(set) var webView: WKWebView?
    @ObservationIgnored private var handler: BMLSchemeHandler?

    static let scheme = "konomitv-bml"

    func start(channel: Channel, quality: String, client: APIClient) {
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
            "internetAccess": false, "receiverInfo": [String: String](),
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
        webView = web
        state = .loading
        web.load(URLRequest(url: URL(string: "\(Self.scheme)://app/index.html")!))
    }

    func stop() {
        webView?.evaluateJavaScript("window.KonomiBML && KonomiBML.stop()")
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "bml")
        webView = nil
        handler = nil
        state = .off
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
        call("KonomiBML.resize(\(Int(size.width)), \(Int(size.height)))")
    }

    private func call(_ js: String) {
        webView?.evaluateJavaScript("window.KonomiBML && \(js)", completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "state":
            if let s = (body["state"] as? String).flatMap(State.init(rawValue:)) { state = s }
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
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(client: APIClient) { self.client = client }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let id = ObjectIdentifier(task)
        let box = SchemeTaskBox(task)
        if url.path.hasPrefix("/api/") {
            var c = URLComponents(url: client.baseURL.appending(path: String(url.path.dropFirst())), resolvingAgainstBaseURL: false)!
            c.query = url.query
            var r = URLRequest(url: c.url!)
            r.httpMethod = task.request.httpMethod ?? "GET"
            r.httpBody = task.request.httpBody
            r.timeoutInterval = 3600
            if let t = client.token { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
            running[id] = Task.detached { await Self.relay(r, to: box) }
        } else {
            let name = url.path == "/" ? "index.html" : String(url.path.dropFirst())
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
        let id = ObjectIdentifier(task)
        running[id]?.cancel()
        running[id] = nil
    }

    /// ストリーム (PSI/SI アーカイブデータ) は届いたそばからページに渡す。
    private nonisolated static func relay(_ request: URLRequest, to box: SchemeTaskBox) async {
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            await box.respond(response, pageURL: request.url!)
            var buffer = Data()
            buffer.reserveCapacity(64 << 10)
            for try await b in bytes {
                buffer.append(b)
                if buffer.count >= 64 << 10 {
                    await box.receive(buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty { await box.receive(buffer) }
            await box.finish(nil)
        } catch {
            await box.finish(error)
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

/// WKURLSchemeTask はメインスレッドでだけ触る。止められたタスクには何も送らない。
final class SchemeTaskBox: @unchecked Sendable {
    private let task: any WKURLSchemeTask
    private var done = false
    init(_ task: any WKURLSchemeTask) { self.task = task }

    func respond(_ response: URLResponse, pageURL: URL) {
        guard !done, !Task.isCancelled else { return }
        let http = response as? HTTPURLResponse
        task.didReceive(HTTPURLResponse(url: task.request.url ?? pageURL, statusCode: http?.statusCode ?? 200,
                                        httpVersion: "HTTP/1.1",
                                        headerFields: ["Content-Type": http?.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream"])!)
    }

    func receive(_ data: Data) {
        guard !done else { return }
        task.didReceive(data)
    }

    func finish(_ error: Error?) {
        guard !done else { return }
        done = true
        if let error, !(error is CancellationError) { task.didFailWithError(error) } else { task.didFinish() }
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
struct RemoteControlSheet: View {
    let controller: DataBroadcasting

    private let colors: [(String, Color, String)] = [("blue", .blue, "青"), ("red", .red, "赤"), ("green", .green, "緑"), ("yellow", .yellow, "黄")]

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 12) {
                key("d", Text("d").font(.title3.bold()), label: "データ")
                key("back", Image(systemName: "arrow.uturn.backward"), label: "戻る")
            }
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow { Color.clear.frame(width: 1, height: 1); key("up", Image(systemName: "chevron.up"), label: "上"); Color.clear.frame(width: 1, height: 1) }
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
                        Capsule().fill(color).frame(width: 56, height: 28)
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
        .padding()
        .presentationDetents([.medium])
        .presentationBackgroundInteraction(.enabled)
    }

    private func key<L: View>(_ name: String, _ content: L, label: String) -> some View {
        Button { controller.press(name) } label: { content.frame(width: 44, height: 32) }
            .disabled(!controller.enabledKeys.contains(name))
            .accessibilityLabel(label)
    }
}

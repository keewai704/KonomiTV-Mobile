import Foundation

/// text/event-stream を行ごとに読み、イベントにまとめる。
public struct ServerSentEventParser: Sendable {
    public struct Event: Sendable, Equatable {
        public var event: String
        public var data: String
    }

    private var event = ""
    private var data: [String] = []
    private var pending = ""

    public init() {}

    /// 受信した文字列 (行の途中で切れていてもよい) を渡し、まとまったイベントを返す。
    public mutating func feed(_ text: String) -> [Event] {
        pending += text
        var out: [Event] = []
        while let r = pending.firstIndex(where: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
            let text = String(pending[..<r])
            pending = String(pending[pending.index(after: r)...])
            if let e = line(text) { out.append(e) }
        }
        return out
    }

    public mutating func line(_ line: String) -> Event? {
        if line.isEmpty {
            defer { event = ""; data = [] }
            guard !data.isEmpty else { return nil }
            return Event(event: event.isEmpty ? "message" : event, data: data.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let field = String(parts[0])
        var value = parts.count > 1 ? String(parts[1]) : ""
        if value.hasPrefix(" ") { value.removeFirst() }
        switch field {
        case "event": event = value
        case "data": data.append(value)
        default: break
        }
        return nil
    }
}

#if canImport(Darwin)
public extension URLSession {
    /// SSE を受信し続ける。
    func serverSentEvents(for request: URLRequest) -> AsyncThrowingStream<ServerSentEventParser.Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var r = request
                    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    r.timeoutInterval = 3600
                    let (bytes, response) = try await self.bytes(for: r)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw APIError.server(status: http.statusCode, detail: HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
                    }
                    var parser = ServerSentEventParser()
                    for try await line in bytes.lines {
                        if let e = parser.line(line) { continuation.yield(e) }
                        // `lines` は空行を返さないため、data 行のあとにイベントを区切る
                        if line.hasPrefix("data:"), let e = parser.line("") { continuation.yield(e) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif

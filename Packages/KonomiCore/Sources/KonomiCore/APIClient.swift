import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum APIError: LocalizedError, Sendable, Equatable {
    case invalidServerURL
    case unauthorized(String)
    case server(status: Int, detail: String)
    case decoding(String)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL: "サーバーの URL が正しくありません。"
        case .unauthorized(let d): d.isEmpty ? "ログインが必要です。" : d
        case .server(_, let d): d
        case .decoding(let d): "サーバーの応答を読み取れませんでした。(\(d))"
        case .transport(let d): d
        }
    }
}

/// サーバーの JSON の日時 (タイムゾーン付き ISO 8601、小数秒あり・なし) を読む。
enum ServerDate {
    static func parse(_ s: String) -> Date? {
        if let d = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s) { return d }
        if let d = try? Date.ISO8601FormatStyle().parse(s) { return d }
        return nil
    }

    static func format(_ d: Date) -> String {
        d.formatted(Date.ISO8601FormatStyle(timeZone: TimeZone(identifier: "Asia/Tokyo") ?? .current))
    }

    /// yyyy-MM-dd (日本時間)。
    static func day(_ d: Date) -> String { String(format(d).prefix(10)) }
}

/// KonomiTV サーバーの REST API。値型で持ち運べ、トークンは呼び出し側が差し替える。
public struct APIClient: Sendable {
    public var baseURL: URL
    public var token: String?
    let session: URLSession

    public init(baseURL: URL, token: String? = nil, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
    }

    /// ユーザーが入力した文字列をサーバーのルート URL に直す (スキーム補完・末尾の `/` を除く)。
    public static func normalizedServerURL(_ input: String) -> URL? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s), let host = url.host, !host.isEmpty,
              url.scheme == "http" || url.scheme == "https" else { return nil }
        return url
    }

    // MARK: - URL 組み立て

    public func url(_ path: String, query: [String: String?] = [:]) -> URL {
        var c = URLComponents(url: baseURL.appendingPathComponent("api" + path), resolvingAgainstBaseURL: false)!
        Self.setQuery(query.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }.sorted { $0.name < $1.name }, on: &c)
        return c.url!
    }

    /// 同じ名前を何度も使うクエリ (ids=1&ids=2) の URL。
    public func url(_ path: String, items: [URLQueryItem]) -> URL {
        var c = URLComponents(url: baseURL.appendingPathComponent("api" + path), resolvingAgainstBaseURL: false)!
        Self.setQuery(items, on: &c)
        return c.url!
    }

    /// パスの 1 区切りに入れる値を符号化済みにした URL (Bluesky の at:// など、"/" を含む値のため)。
    func url(segments: [String]) -> URL {
        var c = URLComponents(url: baseURL.appendingPathComponent("api"), resolvingAgainstBaseURL: false)!
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        c.percentEncodedPath += segments.map { "/" + ($0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0) }.joined()
        return c.url!
    }

    private static func setQuery(_ items: [URLQueryItem], on c: inout URLComponents) {
        guard !items.isEmpty else { return }
        c.queryItems = items
        // URLComponents は "+" を符号化しない。サーバーは "+" を空白と読むので、日時の "+09:00" が壊れる。
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            if let n = try? c.decode(Double.self) { return Date(timeIntervalSince1970: n) }
            let s = try c.decode(String.self)
            guard let date = ServerDate.parse(s) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "日時を読めません: \(s)")
            }
            return date
        }
        return d
    }()

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(ServerDate.format(date))
        }
        return e
    }()

    // MARK: - 送受信

    public func request(_ method: String, _ path: String, query: [String: String?] = [:], body: Data? = nil,
                        contentType: String = "application/json") -> URLRequest {
        var r = URLRequest(url: url(path, query: query))
        r.httpMethod = method
        r.timeoutInterval = 30
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.httpBody = body
            r.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    @discardableResult
    public func send(_ r: URLRequest) async throws -> Data {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: r)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { return data }
        guard (200..<300).contains(http.statusCode) else {
            let detail = Self.errorDetail(data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            if http.statusCode == 401 { throw APIError.unauthorized(detail) }
            throw APIError.server(status: http.statusCode, detail: detail)
        }
        return data
    }

    static func errorDetail(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let s = obj["detail"] as? String { return s }
        if let arr = obj["detail"] as? [[String: Any]], let m = arr.first?["msg"] as? String { return m }
        return nil
    }

    public func get<T: Decodable>(_ path: String, query: [String: String?] = [:], as: T.Type = T.self) async throws -> T {
        try decode(try await send(request("GET", path, query: query)))
    }

    public func get<T: Decodable>(_ path: String, items: [URLQueryItem], as: T.Type = T.self) async throws -> T {
        var r = request("GET", path)
        r.url = url(path, items: items)
        return try decode(try await send(r))
    }

    public func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding(String(describing: error).prefix(300).description)
        }
    }

    @discardableResult
    public func json<B: Encodable>(_ method: String, _ path: String, _ body: B) async throws -> Data {
        try await send(request(method, path, body: try Self.encoder.encode(body)))
    }

    public func call(_ method: String, _ path: String, query: [String: String?] = [:]) async throws {
        try await send(request(method, path, query: query))
    }

    /// multipart/form-data の本文を作る。
    public static func multipart(fields: [String: String], files: [(name: String, filename: String, mime: String, data: Data)])
        -> (body: Data, contentType: String) {
        let boundary = "KonomiTV-\(UUID().uuidString)"
        var body = Data()
        func add(_ s: String) { body.append(Data(s.utf8)) }
        for (k, v) in fields.sorted(by: { $0.key < $1.key }) {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n")
        }
        for f in files {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(f.name)\"; filename=\"\(f.filename)\"\r\n")
            add("Content-Type: \(f.mime)\r\n\r\n")
            body.append(f.data)
            add("\r\n")
        }
        add("--\(boundary)--\r\n")
        return (body, "multipart/form-data; boundary=\(boundary)")
    }
}

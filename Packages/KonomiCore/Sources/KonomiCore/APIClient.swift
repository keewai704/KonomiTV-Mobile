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
        if let d = parseFast(s) { return d }
        if let d = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s) { return d }
        if let d = try? Date.ISO8601FormatStyle().parse(s) { return d }
        return nil
    }

    /// 番組表には数千の日時があり、FormatStyle では時間がかかる。決まった形 (2027-01-02T04:00:00.123+09:00) だけを自分で読む。
    private static func parseFast(_ s: String) -> Date? {
        let b = Array(s.utf8)
        func number(_ from: Int, _ count: Int) -> Int? {
            guard from + count <= b.count else { return nil }
            var n = 0
            for c in b[from..<from + count] {
                guard c >= 48, c <= 57 else { return nil }
                n = n * 10 + Int(c) - 48
            }
            return n
        }
        guard b.count >= 20, b[4] == 45, b[7] == 45, b[10] == 84, b[13] == 58, b[16] == 58,
              let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2),
              (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 60 else { return nil }
        var i = 19, fraction = 0.0, unit = 0.1
        if b[i] == 46 {
            i += 1
            while i < b.count, let n = number(i, 1) {
                fraction += Double(n) * unit
                unit /= 10
                i += 1
            }
        }
        guard i < b.count else { return nil }
        var offset = 0
        if b[i] == 90 {
            guard i + 1 == b.count else { return nil }
        } else {
            guard b[i] == 43 || b[i] == 45, i + 6 == b.count, b[i + 3] == 58,
                  let h = number(i + 1, 2), let m = number(i + 4, 2) else { return nil }
            offset = (h * 3600 + m * 60) * (b[i] == 43 ? 1 : -1)
        }
        // 1970-01-01 からの日数。3 月を年の始まりとして数える
        let y = month > 2 ? year : year - 1, shifted = (month + 9) % 12
        let leaps: Int = y / 4 - y / 100 + y / 400
        let dayOfYear: Int = (shifted * 153 + 2) / 5 + day - 1
        let days: Int = y * 365 + leaps + dayOfYear - 719_468
        let clock: Int = hour * 3600 + minute * 60 + second - offset
        return Date(timeIntervalSince1970: Double(days * 86400 + clock) + fraction)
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
            guard let s = try? c.decode(String.self) else { return Date(timeIntervalSince1970: try c.decode(Double.self)) }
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

import Foundation

/// ニコニコのコメントコマンド (mail 欄) を色・位置・大きさに直す。
public struct CommentStyle: Sendable, Equatable {
    public enum Position: String, Sendable { case top = "ue", scroll = "naka", bottom = "shita" }
    public enum Size: String, Sendable { case big, medium, small }

    /// `#RRGGBB`
    public var color: String = "#FFEAEA"
    public var position: Position = .scroll
    public var size: Size = .medium

    public init(color: String = "#FFEAEA", position: Position = .scroll, size: Size = .medium) {
        self.color = color
        self.position = position
        self.size = size
    }

    public static let colors: [String: String] = [
        "white": "#FFEAEA", "red": "#F02840", "pink": "#FD7E80", "orange": "#FDA708", "yellow": "#FFE133",
        "green": "#64DD17", "cyan": "#00D4F5", "blue": "#4763FF", "purple": "#D500F9", "black": "#1E1310",
        "white2": "#CCCC99", "niconicowhite": "#CCCC99", "red2": "#CC0033", "truered": "#CC0033",
        "pink2": "#FF33CC", "orange2": "#FF6600", "passionorange": "#FF6600", "yellow2": "#999900",
        "madyellow": "#999900", "green2": "#00CC66", "elementalgreen": "#00CC66", "cyan2": "#00CCCC",
        "blue2": "#3399FF", "marineblue": "#3399FF", "purple2": "#6633CC", "nobleviolet": "#6633CC",
        "black2": "#666666",
    ]

    /// 投稿で選べる色 (コマンド名と色)。
    public static let postColors: [(name: String, hex: String)] = [
        ("white", "#FFEAEA"), ("red", "#F02840"), ("pink", "#FD7E80"), ("orange", "#FDA708"),
        ("yellow", "#FFE133"), ("green", "#64DD17"), ("cyan", "#00D4F5"), ("blue", "#4763FF"),
    ]

    public init(mail: String?) {
        self.init()
        guard let mail else { return }
        for command in mail.replacingOccurrences(of: "184", with: "").split(separator: " ").map(String.init) {
            if command.count == 7, command.hasPrefix("#"), command.dropFirst().allSatisfy(\.isHexDigit) {
                color = command
            } else if let c = Self.colors[command] {
                color = c
            }
            if let p = Position(rawValue: command) { position = p }
            if let s = Size(rawValue: command) { size = s }
        }
    }
}

/// 流すコメント 1 件。
public struct LiveComment: Sendable, Equatable, Identifiable {
    public var id: Int
    public var text: String
    public var userID: String
    public var date: Date
    public var style: CommentStyle
    public var isMine: Bool
    /// 運営コメントは 3。わからないときは nil。
    public var premium: Int?
    /// 録画番組の再生位置 (秒)。ライブでは nil。
    public var time: Double?

    public init(id: Int, text: String, userID: String, date: Date, style: CommentStyle, isMine: Bool = false,
                premium: Int? = nil, time: Double? = nil) {
        self.id = id
        self.text = text
        self.userID = userID
        self.date = date
        self.style = style
        self.isMine = isMine
        self.premium = premium
        self.time = time
    }
}

/// ニコニコ生放送互換のコメントサーバー (NX-Jikkyo) とのやりとり。
public enum JikkyoProtocol {
    public static func startWatching() -> String { #"{"type":"startWatching","data":{"reconnect":false}}"# }
    public static let pong = #"{"type":"pong"}"#
    public static let keepSeat = #"{"type":"keepSeat"}"#

    public static func threadRequest(threadID: String, threadKey: String?) -> String {
        let thread: [String: Any] = ["version": "20061206", "thread": threadID, "threadkey": threadKey ?? "",
                                     "user_id": "", "res_from": -100]
        let body: [[String: Any]] = [["ping": ["content": "rs:0"]], ["ping": ["content": "ps:0"]], ["thread": thread],
                                     ["ping": ["content": "pf:0"]], ["ping": ["content": "rf:0"]]]
        return String(decoding: (try? JSONSerialization.data(withJSONObject: body)) ?? Data(), as: UTF8.self)
    }

    public static func postComment(text: String, color: String, position: CommentStyle.Position,
                                   size: CommentStyle.Size, vpos: Int) -> String {
        let body: [String: Any] = ["type": "postComment", "data": [
            "text": text, "color": color, "position": position.rawValue, "size": size.rawValue,
            "vpos": vpos, "isAnonymous": true,
        ]]
        return String(decoding: (try? JSONSerialization.data(withJSONObject: body)) ?? Data(), as: UTF8.self)
    }

    /// 視聴セッションから届くメッセージ。
    public enum WatchMessage: Sendable, Equatable {
        case seat(keepInterval: Double)
        case ping
        /// コメントサーバーの接続先 (nil なら視聴セッションの情報で決めた URL を使う)。
        case room(url: String?, threadID: String, threadKey: String?, vposBase: Date?)
        case messageServer(hashedUserID: String?, vposBase: Date?)
        case postResult(ok: Bool)
        case error(String)
        case disconnect(String)
        case other
    }

    public static func parseWatch(_ text: String) -> WatchMessage {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = obj["type"] as? String else { return .other }
        let data = obj["data"] as? [String: Any] ?? [:]
        let vposBase = (data["vposBaseTime"] as? String).flatMap(ServerDate.parse)
        switch type {
        case "seat": return .seat(keepInterval: (data["keepIntervalSec"] as? Double) ?? 30)
        case "ping": return .ping
        case "room":
            return .room(url: (data["messageServer"] as? [String: Any])?["uri"] as? String,
                         threadID: "\(data["threadId"] ?? "")", threadKey: data["yourPostKey"] as? String, vposBase: vposBase)
        case "messageServer": return .messageServer(hashedUserID: data["hashedUserId"] as? String, vposBase: vposBase)
        case "postCommentResult": return .postResult(ok: true)
        case "error": return .error(data["code"] as? String ?? "")
        case "disconnect": return .disconnect(data["reason"] as? String ?? "")
        default: return .other
        }
    }

    /// コメントサーバーから届くメッセージ。
    public enum CommentMessage: Sendable, Equatable {
        case chat(LiveComment)
        case initialDone
        case threadFailed(Int)
        case other
    }

    public static func parseComment(_ text: String) -> CommentMessage {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return .other }
        if let t = obj["thread"] as? [String: Any], let code = t["resultcode"] as? Int, code != 0 { return .threadFailed(code) }
        if let p = obj["ping"] as? [String: Any], p["content"] as? String == "rf:0" { return .initialDone }
        guard let c = obj["chat"] as? [String: Any], let content = c["content"] as? String, !content.isEmpty else { return .other }
        let date = (c["date"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? .now
        return .chat(LiveComment(id: c["no"] as? Int ?? 0, text: content, userID: c["user_id"] as? String ?? "",
                                 date: date, style: CommentStyle(mail: c["mail"] as? String),
                                 isMine: (c["yourpost"] as? Int) == 1,
                                 premium: c["premium"] as? Int ?? (c["premium"] as? String).flatMap(Int.init)))
    }

    /// 視聴セッションの error / disconnect のコードを読める文にする。
    public static func message(forCode code: String) -> String {
        switch code {
        case "COMMENT_POST_NOT_ALLOWED": "コメントが許可されていません。"
        case "INVALID_MESSAGE": "コメントの内容が無効です。"
        case "CONNECT_ERROR": "コメントサーバーに接続できません。"
        case "CONTENT_NOT_READY": "配信できない状態です。"
        case "NO_THREAD_AVAILABLE": "コメントスレッドを取得できません。"
        case "NO_ROOM_AVAILABLE": "コメント部屋を取得できません。"
        case "NO_PERMISSION": "接続する権限がありません。"
        case "NOT_ON_AIR": "放送中ではありません。"
        case "BROADCAST_NOT_FOUND": "配信情報を取得できません。"
        case "INTERNAL_SERVERERROR", "SERVICE_TEMPORARILY_UNAVAILABLE": "サーバーでエラーが発生しています。"
        case "TAKEOVER": "番組から追い出されました。"
        case "END_PROGRAM": "実況枠が終了またはリセットされました。"
        case "PING_TIMEOUT": "接続の生存確認に失敗しました。"
        case "TOO_MANY_CONNECTIONS": "同じユーザーからの接続数の上限を超えています。"
        case "TOO_MANY_WATCHINGS": "同じユーザーが視聴できる番組数の上限を超えています。"
        case "CROWDED": "番組が満席です。"
        case "MAINTENANCE_IN": "メンテナンス中です。"
        default: "エラーが発生しました。(\(code))"
        }
    }
}

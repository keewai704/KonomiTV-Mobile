import Foundation

/// 投稿を前の投稿への返信としてつなげる (リプライツリー実況) かどうかの判定。本家 TweetUtils.decideReplyThread と同じ。
public enum ReplyThread {
    /// 返信先。Twitter は `lastID`、Bluesky は root / parent を使う。
    public struct State: Codable, Equatable, Sendable {
        public var startedAt: Date
        public var hashtagKey: String
        public var lastID: String?
        public var rootURI: String?
        public var rootCID: String?
        public var parentURI: String?
        public var parentCID: String?

        public init(startedAt: Date, hashtagKey: String) {
            self.startedAt = startedAt
            self.hashtagKey = hashtagKey
        }
    }

    public enum Decision: Equatable, Sendable {
        /// 単独で投稿し、状態は変えない。
        case standalone
        /// 単独で投稿し、続きのツリーを切る。
        case standaloneAndClear
        /// 単独で投稿し、これを新しいツリーの先頭にする。
        case startThread
        /// 前の投稿に返信する。
        case reply
    }

    public static func decide(mode: ReplyThreadMode, state: State?, hashtagKey: String, now: Date = .now) -> Decision {
        switch mode {
        case .disabled: return .standalone
        case .perHashtag:
            if hashtagKey.isEmpty { return .standaloneAndClear }
            return state?.hashtagKey == hashtagKey ? .reply : .startThread
        case .perDay:
            guard let state else { return .startThread }
            return broadcastDay(state.startedAt) == broadcastDay(now) ? .reply : .startThread
        }
    }

    /// 大文字小文字と順序を無視したハッシュタグの組。
    public static func hashtagKey(_ tags: [String]) -> String {
        Set(tags.map { ($0.hasPrefix("#") ? String($0.dropFirst()) : $0).lowercased() }).sorted().joined(separator: ",")
    }

    /// 朝 4 時を境にした日。
    static func broadcastDay(_ d: Date) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        return c.startOfDay(for: d.addingTimeInterval(-4 * 3600))
    }
}

/// 投稿の本文とハッシュタグの組み立て。
public enum TweetText {
    /// 全角の # や空白をそろえ、`#` の抜けを補う。`channelHashtag` があれば足す。
    public static func normalizeHashtags(_ input: String, channelHashtag: String? = nil) -> [String] {
        var s = input.replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "＃", with: "#")
            .replacingOccurrences(of: "　", with: " ")
        while s.contains("##") { s = s.replacingOccurrences(of: "##", with: "#") }
        var tags = s.split(whereSeparator: \.isWhitespace).map { $0.hasPrefix("#") ? String($0) : "#\($0)" }
        if let channelHashtag, !channelHashtag.isEmpty, !tags.contains(channelHashtag) { tags.append(channelHashtag) }
        return tags
    }

    public static func compose(_ text: String, hashtags: [String], position: HashtagPosition) -> String {
        guard !hashtags.isEmpty else { return text }
        let h = hashtags.joined(separator: " ")
        guard !text.isEmpty else { return h }
        return switch position {
        case .prepend: "\(h) \(text)"
        case .append: "\(text) \(h)"
        case .prependWithLineBreak: "\(h)\n\(text)"
        case .appendWithLineBreak: "\(text)\n\(h)"
        }
    }

    /// 残り文字数 (本家と同じく 1 文字を 1 と数える)。
    public static func remaining(_ text: String, hashtags: [String]) -> Int {
        140 - hashtags.joined(separator: " ").unicodeScalars.count - text.unicodeScalars.count
    }
}

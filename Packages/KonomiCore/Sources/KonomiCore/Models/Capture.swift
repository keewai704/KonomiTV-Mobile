import Foundation

public struct Capture: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var fileHash: String
    public var fileSize: Int
    public var capturedAt: Date
    public var broadcastAt: Date?
    public var imageWidth: Int
    public var imageHeight: Int
    public var playbackPosition: Double?
    public var captionText: String?
    public var captureProgramID: Int?
    public var isFavorite: Bool?
    public var tagIDs: [Int]?
    public var isCaptionComposited: Bool?
    public var isCommentComposited: Bool?
    /// Parsed / NoMetadata / Invalid
    public var metadataStatus: String?

    enum CodingKeys: String, CodingKey {
        case id
        case fileHash = "file_hash"
        case fileSize = "file_size"
        case capturedAt = "captured_at"
        case broadcastAt = "broadcast_at"
        case imageWidth = "image_width"
        case imageHeight = "image_height"
        case playbackPosition = "playback_position"
        case captionText = "caption_text"
        case captureProgramID = "capture_program_id"
        case isFavorite = "is_favorite"
        case tagIDs = "tag_ids"
        case isCaptionComposited = "is_caption_composited"
        case isCommentComposited = "is_comment_composited"
        case metadataStatus = "metadata_status"
    }
}

public struct CaptureChannel: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var displayChannelID: String
    public var name: String
    public var type: String

    enum CodingKeys: String, CodingKey {
        case id, name, type
        case displayChannelID = "display_channel_id"
    }
}

public struct CaptureProgram: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var startTime: Date
    public var endTime: Date?
    public var title: String
    public var description: String
    public var channel: CaptureChannel?
    public var recordedProgramIDs: [Int]
    /// 放送回の一覧 (`/api/captures/programs`) のときだけ入る。
    public var captureCount: Int?
    public var coverCapture: Capture?

    enum CodingKeys: String, CodingKey {
        case id, title, description, channel
        case startTime = "start_time"
        case endTime = "end_time"
        case recordedProgramIDs = "recorded_program_ids"
        case captureCount = "capture_count"
        case coverCapture = "cover_capture"
    }
}

public struct Captures: Codable, Sendable {
    public var captures: [Capture]
    public var programs: [CaptureProgram]
    public var nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case captures, programs
        case nextCursor = "next_cursor"
    }
}

public struct CapturePrograms: Codable, Sendable {
    public var programs: [CaptureProgram]
    public var nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case programs
        case nextCursor = "next_cursor"
    }
}

public struct CaptureTag: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var name: String
    public var captureCount: Int

    enum CodingKeys: String, CodingKey {
        case id, name
        case captureCount = "capture_count"
    }
}

public struct CaptureDetail: Codable, Sendable {
    public var capture: Capture
    public var program: CaptureProgram?
    public var files: [File]

    public struct File: Codable, Sendable, Hashable {
        public var fileName: String
        public var filePath: String
        public var status: String

        enum CodingKeys: String, CodingKey {
            case status
            case fileName = "file_name"
            case filePath = "file_path"
        }
    }

    enum CodingKeys: String, CodingKey { case program, files }

    public init(from decoder: Decoder) throws {
        capture = try Capture(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        program = try c.decodeIfPresent(CaptureProgram.self, forKey: .program)
        files = try c.decodeIfPresent([File].self, forKey: .files) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        try capture.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(program, forKey: .program)
        try c.encode(files, forKey: .files)
    }
}

/// 日付ごとの枚数 (一覧の見出しと日付への移動に使う)。
public struct CaptureSections: Codable, Sendable {
    public var sections: [Section]
    public var total: Int

    public struct Section: Codable, Sendable, Hashable, Identifiable {
        /// yyyy-MM-dd
        public var date: String
        public var count: Int
        public var id: String { date }

        public init(date: String, count: Int) {
            self.date = date
            self.count = count
        }
    }
}

public struct CaptureDeleteResult: Codable, Sendable {
    public var deletedCaptureIDs: [Int]
    public var failedCaptureIDs: [Int]

    enum CodingKeys: String, CodingKey {
        case deletedCaptureIDs = "deleted_capture_ids"
        case failedCaptureIDs = "failed_capture_ids"
    }
}

/// キャプチャの一覧の絞り込みと並び順。
public struct CaptureQuery: Sendable, Hashable {
    public enum Order: String, Sendable, CaseIterable, Identifiable {
        case capturedDesc = "CapturedAtDesc", capturedAsc = "CapturedAtAsc"
        case broadcastDesc = "BroadcastAtDesc", broadcastAsc = "BroadcastAtAsc", position = "PlaybackPosition"
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .capturedDesc: "撮影が新しい順"
            case .capturedAsc: "撮影が古い順"
            case .broadcastDesc: "放送が新しい順"
            case .broadcastAsc: "放送が古い順"
            case .position: "番組の再生位置順"
            }
        }
        public var usesBroadcastDate: Bool { self == .broadcastDesc || self == .broadcastAsc }
    }

    public var programID: Int?
    public var recordedProgramID: Int?
    /// 番組を network_id・service_id・event_id で指定する (視聴中の番組のキャプチャ)。
    public var event: Event?
    public var favoritesOnly = false
    public var tagIDs: Set<Int> = []
    public var channelIDs: Set<String> = []
    public var startDate: Date?
    public var endDate: Date?
    public var captionComposited: Bool?
    public var commentComposited: Bool?
    public var hasCaptionText: Bool?
    public var text = ""
    /// 検索語を探す範囲。空ならすべての項目から探す。
    public var targets: Set<Target> = []
    /// 日付の境目とする時刻 (28 時間表記なら 4)。
    public var dayStartHour = 0
    public var order: Order = .capturedDesc

    public enum Target: String, Sendable, CaseIterable, Identifiable {
        case captionText = "CaptionText", title = "ProgramTitle", description = "ProgramDescription"
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .captionText: "字幕"
            case .title: "番組名"
            case .description: "番組の概要"
            }
        }
    }

    public struct Event: Sendable, Hashable {
        public var networkID: Int
        public var serviceID: Int
        public var eventID: Int
        /// event_id は使い回されるので、サーバーは開始時刻も求める。
        public var startTime: Date
        public init(networkID: Int, serviceID: Int, eventID: Int, startTime: Date) {
            self.networkID = networkID
            self.serviceID = serviceID
            self.eventID = eventID
            self.startTime = startTime
        }
    }

    public init() {}

    /// 絞り込みの数 (並び順と番組の指定は数えない)。
    public var filterCount: Int {
        [favoritesOnly, !tagIDs.isEmpty, !channelIDs.isEmpty, startDate != nil || endDate != nil, captionComposited != nil,
         commentComposited != nil, hasCaptionText != nil].filter { $0 }.count
    }

    var items: [URLQueryItem] {
        var out: [URLQueryItem] = []
        func add(_ name: String, _ value: String?) { if let value { out.append(URLQueryItem(name: name, value: value)) } }
        add("capture_program_id", programID.map(String.init))
        add("recorded_program_id", recordedProgramID.map(String.init))
        if let event {
            add("network_id", String(event.networkID))
            add("service_id", String(event.serviceID))
            add("event_id", String(event.eventID))
            add("start_time", ServerDate.format(event.startTime))
        }
        if favoritesOnly { add("is_favorite", "true") }
        for id in tagIDs.sorted() { add("tag_ids", String(id)) }
        for id in channelIDs.sorted() { add("channel_ids", id) }
        add("start_date", startDate.map(ServerDate.day))
        add("end_date", endDate.map(ServerDate.day))
        add("is_caption_composited", captionComposited.map(String.init))
        add("is_comment_composited", commentComposited.map(String.init))
        add("has_caption_text", hasCaptionText.map(String.init))
        if !text.isEmpty {
            add("query", text)
            for t in Target.allCases where targets.contains(t) { add("query_targets", t.rawValue) }
        }
        if dayStartHour > 0 { add("day_start_hour", String(dayStartHour)) }
        return out
    }
}


// MARK: - ニコニコ実況

public struct JikkyoWebSocketInfo: Codable, Sendable {
    public var watchSessionURL: String?
    public var commentSessionURL: String?
    public var isNXJikkyoExclusive: Bool
    /// ニコニコアカウントと連携しているときだけ入る、ニコニコ生放送の視聴セッション。
    public var nicoliveWatchSessionURL: String?
    public var nicoliveWatchSessionError: String?

    enum CodingKeys: String, CodingKey {
        case watchSessionURL = "watch_session_url"
        case commentSessionURL = "comment_session_url"
        case isNXJikkyoExclusive = "is_nxjikkyo_exclusive"
        case nicoliveWatchSessionURL = "nicolive_watch_session_url"
        case nicoliveWatchSessionError = "nicolive_watch_session_error"
    }
}

public struct JikkyoComment: Codable, Sendable, Hashable {
    public var time: Double
    public var type: String
    public var size: String
    public var color: String
    public var author: String
    public var text: String
}

public struct JikkyoComments: Codable, Sendable {
    public var isSuccess: Bool
    public var comments: [JikkyoComment]
    public var detail: String

    enum CodingKeys: String, CodingKey {
        case comments, detail
        case isSuccess = "is_success"
    }
}

// MARK: - Twitter / Bluesky

public struct Tweet: Codable, Sendable, Hashable, Identifiable {
    /// Twitter / Bluesky
    public var source: String
    public var id: String
    public var createdAt: Date
    public var user: TweetUser
    public var text: String
    public var imageURLs: [String]?
    public var movieURL: String?
    public var retweetCount: Int
    public var retweeted: Bool
    public var favoriteCount: Int
    public var favorited: Bool
    /// 構造体は自分自身を持てないので配列に入れる (0 か 1 件)。
    private var retweetedTweets: [Tweet] = []
    private var quotedTweets: [Tweet] = []

    public var retweetedTweet: Tweet? {
        get { retweetedTweets.first }
        set { retweetedTweets = newValue.map { [$0] } ?? [] }
    }
    public var quotedTweet: Tweet? { quotedTweets.first }

    /// 一覧で重複を除くためのキー。Bluesky のリポストは元の投稿と同じ ID を持つので、した人も含める。
    public var identityKey: String {
        source == "Bluesky" && retweetedTweet != nil ? "\(source):\(id):repost:\(user.id)" : "\(source):\(id)"
    }

    /// 投稿のページ。
    public var webURL: URL? {
        if source == "Bluesky" {
            guard let key = id.split(separator: "/").last else { return nil }
            return URL(string: "https://bsky.app/profile/\(user.screenName)/post/\(key)")
        }
        return URL(string: "https://x.com/\(user.screenName)/status/\(id)")
    }

    public struct TweetUser: Codable, Sendable, Hashable {
        public var id: String
        public var name: String
        public var screenName: String
        public var iconURL: String

        enum CodingKeys: String, CodingKey {
            case id, name
            case screenName = "screen_name"
            case iconURL = "icon_url"
        }
    }

    enum CodingKeys: String, CodingKey {
        case source, id, user, text, retweeted, favorited
        case createdAt = "created_at"
        case imageURLs = "image_urls"
        case retweetCount = "retweet_count"
        case favoriteCount = "favorite_count"
        case movieURL = "movie_url"
        case retweetedTweet = "retweeted_tweet"
        case quotedTweet = "quoted_tweet"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "Twitter"
        id = try c.decode(String.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        user = try c.decode(TweetUser.self, forKey: .user)
        text = try c.decode(String.self, forKey: .text)
        imageURLs = try c.decodeIfPresent([String].self, forKey: .imageURLs)
        movieURL = try c.decodeIfPresent(String.self, forKey: .movieURL)
        retweetCount = try c.decodeIfPresent(Int.self, forKey: .retweetCount) ?? 0
        retweeted = try c.decodeIfPresent(Bool.self, forKey: .retweeted) ?? false
        favoriteCount = try c.decodeIfPresent(Int.self, forKey: .favoriteCount) ?? 0
        favorited = try c.decodeIfPresent(Bool.self, forKey: .favorited) ?? false
        retweetedTweets = try c.decodeIfPresent(Tweet.self, forKey: .retweetedTweet).map { [$0] } ?? []
        quotedTweets = try c.decodeIfPresent(Tweet.self, forKey: .quotedTweet).map { [$0] } ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(source, forKey: .source)
        try c.encode(id, forKey: .id)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(user, forKey: .user)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(imageURLs, forKey: .imageURLs)
        try c.encodeIfPresent(movieURL, forKey: .movieURL)
        try c.encode(retweetCount, forKey: .retweetCount)
        try c.encode(retweeted, forKey: .retweeted)
        try c.encode(favoriteCount, forKey: .favoriteCount)
        try c.encode(favorited, forKey: .favorited)
        try c.encodeIfPresent(retweetedTweet, forKey: .retweetedTweet)
        try c.encodeIfPresent(quotedTweet, forKey: .quotedTweet)
    }
}

public struct TimelineTweetsResult: Codable, Sendable {
    public var isSuccess: Bool
    public var detail: String
    public var tweets: [Tweet]?
    /// 新しい投稿を取りに行くときのカーソル。
    public var newerCursorID: String?
    public var loadMoreCursors: [LoadMoreCursor]?

    public struct LoadMoreCursor: Codable, Sendable, Hashable {
        /// Older / Gap / ShowMore
        public var cursorType: String
        public var cursorID: String

        enum CodingKeys: String, CodingKey {
            case cursorType = "cursor_type"
            case cursorID = "cursor_id"
        }
    }

    enum CodingKeys: String, CodingKey {
        case detail, tweets
        case isSuccess = "is_success"
        case newerCursorID = "newer_cursor_id"
        case loadMoreCursors = "load_more_cursors"
    }

    /// 続き (古い投稿) を読むカーソル。
    public var olderCursor: LoadMoreCursor? { loadMoreCursors?.last { $0.cursorType == "Older" } ?? loadMoreCursors?.last }
}

public struct PostTweetResult: Codable, Sendable {
    public var isSuccess: Bool
    public var detail: String
    public var tweetURL: String?
    public var tweetID: String?
    public var postURI: String?
    public var postCID: String?

    enum CodingKeys: String, CodingKey {
        case detail
        case isSuccess = "is_success"
        case tweetURL = "tweet_url"
        case tweetID = "tweet_id"
        case postURI = "post_uri"
        case postCID = "post_cid"
    }
}

/// いいね・リツイートなどの結果。
public struct SocialActionResult: Codable, Sendable {
    public var isSuccess: Bool
    public var detail: String

    enum CodingKeys: String, CodingKey {
        case detail
        case isSuccess = "is_success"
    }
}

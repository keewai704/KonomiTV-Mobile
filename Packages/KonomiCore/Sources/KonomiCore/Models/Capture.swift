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
    }
}

public struct CaptureChannel: Codable, Sendable, Hashable {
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

    enum CodingKeys: String, CodingKey { case program }

    public init(from decoder: Decoder) throws {
        capture = try Capture(from: decoder)
        program = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(CaptureProgram.self, forKey: .program)
    }

    public func encode(to encoder: Encoder) throws {
        try capture.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(program, forKey: .program)
    }
}


// MARK: - ニコニコ実況

public struct JikkyoWebSocketInfo: Codable, Sendable {
    public var watchSessionURL: String?
    public var commentSessionURL: String?
    public var isNXJikkyoExclusive: Bool

    enum CodingKeys: String, CodingKey {
        case watchSessionURL = "watch_session_url"
        case commentSessionURL = "comment_session_url"
        case isNXJikkyoExclusive = "is_nxjikkyo_exclusive"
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
    public var source: String
    public var id: String
    public var createdAt: Date
    public var user: TweetUser
    public var text: String
    public var imageURLs: [String]?
    public var retweetCount: Int
    public var retweeted: Bool
    public var favoriteCount: Int
    public var favorited: Bool

    public struct TweetUser: Codable, Sendable, Hashable {
        public var name: String
        public var screenName: String
        public var iconURL: String

        enum CodingKeys: String, CodingKey {
            case name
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
    }
}

public struct TimelineTweetsResult: Codable, Sendable {
    public var isSuccess: Bool
    public var detail: String
    public var tweets: [Tweet]?

    enum CodingKeys: String, CodingKey {
        case detail, tweets
        case isSuccess = "is_success"
    }
}

public struct PostTweetResult: Codable, Sendable {
    public var isSuccess: Bool
    public var detail: String

    enum CodingKeys: String, CodingKey {
        case detail
        case isSuccess = "is_success"
    }
}

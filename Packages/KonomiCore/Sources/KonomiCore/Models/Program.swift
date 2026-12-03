import Foundation

public struct Genre: Codable, Sendable, Hashable {
    public var major: String
    public var middle: String

    public init(major: String, middle: String) {
        self.major = major
        self.middle = middle
    }
}

public struct Program: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var channelID: String
    public var networkID: Int
    public var serviceID: Int
    public var eventID: Int
    public var title: String
    public var description: String
    public var detail: [String: String]
    public var startTime: Date
    public var endTime: Date
    public var duration: Double
    public var isFree: Bool
    public var genres: [Genre]
    public var videoResolution: String?
    public var primaryAudioType: String?
    public var secondaryAudioType: String?

    enum CodingKeys: String, CodingKey {
        case id, title, description, detail, duration, genres
        case channelID = "channel_id"
        case networkID = "network_id"
        case serviceID = "service_id"
        case eventID = "event_id"
        case startTime = "start_time"
        case endTime = "end_time"
        case isFree = "is_free"
        case videoResolution = "video_resolution"
        case primaryAudioType = "primary_audio_type"
        case secondaryAudioType = "secondary_audio_type"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        channelID = try c.decode(String.self, forKey: .channelID)
        networkID = try c.decode(Int.self, forKey: .networkID)
        serviceID = try c.decode(Int.self, forKey: .serviceID)
        eventID = try c.decode(Int.self, forKey: .eventID)
        title = try c.decode(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        detail = try c.decodeIfPresent([String: String].self, forKey: .detail) ?? [:]
        startTime = try c.decode(Date.self, forKey: .startTime)
        endTime = try c.decode(Date.self, forKey: .endTime)
        duration = try c.decode(Double.self, forKey: .duration)
        isFree = try c.decodeIfPresent(Bool.self, forKey: .isFree) ?? true
        genres = try c.decodeIfPresent([Genre].self, forKey: .genres) ?? []
        videoResolution = try c.decodeIfPresent(String.self, forKey: .videoResolution)
        primaryAudioType = try c.decodeIfPresent(String.self, forKey: .primaryAudioType)
        secondaryAudioType = try c.decodeIfPresent(String.self, forKey: .secondaryAudioType)
    }

    /// 放送時間のうち経過した割合 (0〜1)。
    public func progress(at now: Date) -> Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, now.timeIntervalSince(startTime) / duration))
    }

    public func isOnAir(at now: Date) -> Bool { startTime <= now && now < endTime }

    /// 副音声・二か国語などで音声が2本あるか。
    public var hasSecondaryAudio: Bool { secondaryAudioType != nil }
}

public struct Programs: Codable, Sendable {
    public var total: Int
    public var programs: [Program]
}

public struct ToruCount: Codable, Sendable, Hashable {
    public var count: Int
    public var highlightBase: Int?

    enum CodingKeys: String, CodingKey {
        case count
        case highlightBase = "highlight_base"
    }
}

// MARK: - 番組表

public struct TimeTable: Codable, Sendable {
    public var channels: [TimeTableChannel]
    public var dateRange: DateRange

    public struct DateRange: Codable, Sendable {
        public var earliest: Date
        public var latest: Date
    }

    enum CodingKeys: String, CodingKey {
        case channels
        case dateRange = "date_range"
    }
}

public struct TimeTableChannel: Codable, Sendable, Identifiable {
    public var channel: Channel
    public var programs: [TimeTableProgram]
    public var subchannels: [TimeTableSubchannel]?

    public var id: String { channel.id }
}

public struct TimeTableSubchannel: Codable, Sendable {
    public var channel: Channel
    public var programs: [TimeTableProgram]
}

public struct TimeTableProgram: Codable, Sendable, Identifiable, Hashable {
    public var program: Program
    public var reservation: Reservation?

    public var id: String { program.id }

    public struct Reservation: Codable, Sendable, Hashable {
        public var id: Int
        public var status: String
        public var recordingAvailability: String

        enum CodingKeys: String, CodingKey {
            case id, status
            case recordingAvailability = "recording_availability"
        }
    }

    enum CodingKeys: String, CodingKey { case reservation }

    public init(from decoder: Decoder) throws {
        program = try Program(from: decoder)
        reservation = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Reservation.self, forKey: .reservation)
    }

    public func encode(to encoder: Encoder) throws {
        try program.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(reservation, forKey: .reservation)
    }
}

// MARK: - 番組検索条件 (番組検索とキーワード自動予約で共通)

public struct ProgramSearchCondition: Codable, Sendable, Hashable {
    public var isEnabled = true
    public var keyword = ""
    public var excludeKeyword = ""
    public var note = ""
    public var isTitleOnly = false
    public var isCaseSensitive = false
    public var isFuzzySearchEnabled = false
    public var isRegexSearchEnabled = false
    public var serviceRanges: [ServiceRange]?
    public var genreRanges: [Genre]?
    public var isExcludeGenreRanges = false
    public var dateRanges: [DateRange]?
    public var isExcludeDateRanges = false
    public var durationRangeMin: Int?
    public var durationRangeMax: Int?
    public var broadcastType: BroadcastType = .all
    public var duplicateTitleCheckScope: DuplicateScope = .none
    public var duplicateTitleCheckPeriodDays = 6

    public init() {}

    public enum BroadcastType: String, Codable, Sendable, CaseIterable {
        case all = "All", freeOnly = "FreeOnly", paidOnly = "PaidOnly"
        public var label: String {
            switch self {
            case .all: "すべて"
            case .freeOnly: "無料放送のみ"
            case .paidOnly: "有料放送のみ"
            }
        }
    }

    public enum DuplicateScope: String, Codable, Sendable, CaseIterable {
        case none = "None", sameChannelOnly = "SameChannelOnly", allChannels = "AllChannels"
        public var label: String {
            switch self {
            case .none: "確認しない"
            case .sameChannelOnly: "同じチャンネルのみ"
            case .allChannels: "すべてのチャンネル"
            }
        }
    }

    public struct ServiceRange: Codable, Sendable, Hashable {
        public var networkID: Int
        public var transportStreamID: Int
        public var serviceID: Int

        public init(channel: Channel) {
            networkID = channel.networkID
            transportStreamID = channel.transportStreamID ?? 0
            serviceID = channel.serviceID
        }

        enum CodingKeys: String, CodingKey {
            case networkID = "network_id"
            case transportStreamID = "transport_stream_id"
            case serviceID = "service_id"
        }
    }

    public struct DateRange: Codable, Sendable, Hashable {
        public var startDayOfWeek: Int
        public var startHour: Int
        public var startMinute: Int
        public var endDayOfWeek: Int
        public var endHour: Int
        public var endMinute: Int

        public init(startDayOfWeek: Int, startHour: Int, startMinute: Int, endDayOfWeek: Int, endHour: Int, endMinute: Int) {
            self.startDayOfWeek = startDayOfWeek
            self.startHour = startHour
            self.startMinute = startMinute
            self.endDayOfWeek = endDayOfWeek
            self.endHour = endHour
            self.endMinute = endMinute
        }

        enum CodingKeys: String, CodingKey {
            case startDayOfWeek = "start_day_of_week"
            case startHour = "start_hour"
            case startMinute = "start_minute"
            case endDayOfWeek = "end_day_of_week"
            case endHour = "end_hour"
            case endMinute = "end_minute"
        }
    }

    enum CodingKeys: String, CodingKey {
        case keyword, note
        case isEnabled = "is_enabled"
        case excludeKeyword = "exclude_keyword"
        case isTitleOnly = "is_title_only"
        case isCaseSensitive = "is_case_sensitive"
        case isFuzzySearchEnabled = "is_fuzzy_search_enabled"
        case isRegexSearchEnabled = "is_regex_search_enabled"
        case serviceRanges = "service_ranges"
        case genreRanges = "genre_ranges"
        case isExcludeGenreRanges = "is_exclude_genre_ranges"
        case dateRanges = "date_ranges"
        case isExcludeDateRanges = "is_exclude_date_ranges"
        case durationRangeMin = "duration_range_min"
        case durationRangeMax = "duration_range_max"
        case broadcastType = "broadcast_type"
        case duplicateTitleCheckScope = "duplicate_title_check_scope"
        case duplicateTitleCheckPeriodDays = "duplicate_title_check_period_days"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        keyword = try c.decodeIfPresent(String.self, forKey: .keyword) ?? ""
        excludeKeyword = try c.decodeIfPresent(String.self, forKey: .excludeKeyword) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        isTitleOnly = try c.decodeIfPresent(Bool.self, forKey: .isTitleOnly) ?? false
        isCaseSensitive = try c.decodeIfPresent(Bool.self, forKey: .isCaseSensitive) ?? false
        isFuzzySearchEnabled = try c.decodeIfPresent(Bool.self, forKey: .isFuzzySearchEnabled) ?? false
        isRegexSearchEnabled = try c.decodeIfPresent(Bool.self, forKey: .isRegexSearchEnabled) ?? false
        serviceRanges = try c.decodeIfPresent([ServiceRange].self, forKey: .serviceRanges)
        genreRanges = try c.decodeIfPresent([Genre].self, forKey: .genreRanges)
        isExcludeGenreRanges = try c.decodeIfPresent(Bool.self, forKey: .isExcludeGenreRanges) ?? false
        dateRanges = try c.decodeIfPresent([DateRange].self, forKey: .dateRanges)
        isExcludeDateRanges = try c.decodeIfPresent(Bool.self, forKey: .isExcludeDateRanges) ?? false
        durationRangeMin = try c.decodeIfPresent(Int.self, forKey: .durationRangeMin)
        durationRangeMax = try c.decodeIfPresent(Int.self, forKey: .durationRangeMax)
        broadcastType = try c.decodeIfPresent(BroadcastType.self, forKey: .broadcastType) ?? .all
        duplicateTitleCheckScope = try c.decodeIfPresent(DuplicateScope.self, forKey: .duplicateTitleCheckScope) ?? .none
        duplicateTitleCheckPeriodDays = try c.decodeIfPresent(Int.self, forKey: .duplicateTitleCheckPeriodDays) ?? 6
    }
}

/// ARIB STD-B10 のジャンル大分類 (番組表の色分けと絞り込みに使う)。
public enum GenreMajor: String, CaseIterable, Sendable {
    case news = "ニュース・報道"
    case sports = "スポーツ"
    case information = "情報・ワイドショー"
    case drama = "ドラマ"
    case music = "音楽"
    case variety = "バラエティ"
    case movie = "映画"
    case anime = "アニメ・特撮"
    case documentary = "ドキュメンタリー・教養"
    case theater = "劇場・公演"
    case hobby = "趣味・教育"
    case welfare = "福祉"
    case other = "その他"
}

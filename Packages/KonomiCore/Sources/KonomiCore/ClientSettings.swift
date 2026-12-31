import Foundation

/// サーバーと同期するクライアント設定 (本家 ClientSettings と同じキー・同じ値)。
/// 項目を増やすときは本家 server/app/config.py の ClientSettings に合わせる。
public struct ClientSettings: Codable, Equatable, Sendable {
    // MARK: ライブラリ
    public var savedHashtags: [String] = []
    public var mylist: [MyListItem] = []
    public var history: [HistoryItem] = []
    public var pinnedChannelIDs: [String] = []
    // MARK: 番組表
    public var timetableChannelWidth: SizeOption = .normal
    public var timetableHourHeight: SizeOption = .normal
    public var timetableHoverExpand: Bool = false
    public var timetableDimsShopping: Bool = true
    public var timetableGenreColors: [String: GenreColor] = ClientSettings.defaultGenreColors
    // MARK: 全般
    public var showsPlayerBackgroundImage: Bool = true
    public var usesPureBlackPlayerBackground: Bool = false
    public var sortsChannelsByJikkyoForce: Bool = false
    public var reversesChannelUpDown: Bool = false
    public var channelSelectionRequiresAlt: Bool = false
    public var uses28HourClock: Bool = false
    public var showsOriginalBroadcastTime: Bool = false
    public var panelDisplayState: PanelDisplayState = .restorePreviousState
    public var tvPanelTab: TVPanelTab = .program
    public var videoPanelTab: VideoPanelTab = .recordedProgram
    public var historyMaxCount: Int = 50
    // MARK: 字幕
    public var captionFont: String = "Windows TV MaruGothic"
    public var alwaysBordersCaption: Bool = true
    public var specifiesCaptionOpacity: Bool = false
    public var captionOpacity: Double = 1
    public var tvShowsSuperimpose: Bool = true
    public var videoShowsSuperimpose: Bool = false
    // MARK: キャプチャ
    public var captureSaveMode: CaptureSaveMode = .uploadServer
    public var captureCaptionMode: CaptureCaptionMode = .both
    public var captureFilenamePattern: String = "Capture_%date%-%time%"
    // MARK: ニコニコ実況
    public var prefersPostingToNicolive: Bool = true
    public var commentSpeedRate: Double = 1
    public var commentFontSize: Int = 34
    public var closesCommentFormAfterSending: Bool = true
    public var mutesVulgar: Bool = true
    public var mutesAbusive: Bool = true
    public var mutesBigSize: Bool = true
    public var mutesFixed: Bool = false
    public var mutesColored: Bool = false
    public var mutesConsecutive: Bool = false
    public var normalizesMutedKeywords: Bool = true
    public var mutedKeywords: [MutedKeyword] = []
    public var mutedUserIDs: [String] = []
    // MARK: Twitter
    public var foldsPanelAfterTweet: Bool = false
    public var resetsHashtagOnProgramChange: Bool = true
    public var addsChannelHashtag: Bool = true
    public var twitterReplyThreadMode: ReplyThreadMode = .perHashtag
    public var blueskyReplyThreadMode: ReplyThreadMode = .disabled
    public var twitterTab: TwitterTab = .capture
    public var hashtagPosition: HashtagPosition = .append
    public var watermarkPosition: WatermarkPosition = .none

    public init() {}

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case savedHashtags = "saved_twitter_hashtags"
        case mylist
        case history = "watched_history"
        case pinnedChannelIDs = "pinned_channel_ids"
        case timetableChannelWidth = "timetable_channel_width"
        case timetableHourHeight = "timetable_hour_height"
        case timetableHoverExpand = "timetable_hover_expand"
        case timetableDimsShopping = "timetable_dim_shopping_programs"
        case timetableGenreColors = "timetable_genre_colors"
        case showsPlayerBackgroundImage = "show_player_background_image"
        case usesPureBlackPlayerBackground = "use_pure_black_player_background"
        case sortsChannelsByJikkyoForce = "tv_channel_sort_by_jikkyo_force"
        case reversesChannelUpDown = "tv_channel_up_down_buttons_reverse"
        case channelSelectionRequiresAlt = "tv_channel_selection_requires_alt_key"
        case uses28HourClock = "use_28hour_clock"
        case showsOriginalBroadcastTime = "show_original_broadcast_time_during_playback"
        case panelDisplayState = "panel_display_state"
        case tvPanelTab = "tv_panel_active_tab"
        case videoPanelTab = "video_panel_active_tab"
        case historyMaxCount = "video_watched_history_max_count"
        case captionFont = "caption_font"
        case alwaysBordersCaption = "always_border_caption_text"
        case specifiesCaptionOpacity = "specify_caption_opacity"
        case captionOpacity = "caption_opacity"
        case tvShowsSuperimpose = "tv_show_superimpose"
        case videoShowsSuperimpose = "video_show_superimpose"
        case captureSaveMode = "capture_save_mode"
        case captureCaptionMode = "capture_caption_mode"
        case captureFilenamePattern = "capture_filename_pattern"
        case prefersPostingToNicolive = "prefer_posting_to_nicolive"
        case commentSpeedRate = "comment_speed_rate"
        case commentFontSize = "comment_font_size"
        case closesCommentFormAfterSending = "close_comment_form_after_sending"
        case mutesVulgar = "mute_vulgar_comments"
        case mutesAbusive = "mute_abusive_discriminatory_prejudiced_comments"
        case mutesBigSize = "mute_big_size_comments"
        case mutesFixed = "mute_fixed_comments"
        case mutesColored = "mute_colored_comments"
        case mutesConsecutive = "mute_consecutive_same_characters_comments"
        case normalizesMutedKeywords = "mute_comment_keywords_normalize_alphanumeric_width_case"
        case mutedKeywords = "muted_comment_keywords"
        case mutedUserIDs = "muted_niconico_user_ids"
        case foldsPanelAfterTweet = "fold_panel_after_sending_tweet"
        case resetsHashtagOnProgramChange = "reset_hashtag_when_program_switches"
        case addsChannelHashtag = "auto_add_watching_channel_hashtag"
        case twitterReplyThreadMode = "twitter_reply_thread_mode"
        case blueskyReplyThreadMode = "bluesky_reply_thread_mode"
        case twitterTab = "twitter_active_tab"
        case hashtagPosition = "tweet_hashtag_position"
        case watermarkPosition = "tweet_capture_watermark_position"
    }

    /// 読めない項目は既定値のまま残す (版の違うサーバーでも全体を失わない)。
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            if let v = try? c.decodeIfPresent(T.self, forKey: key) { value = v }
        }
        read(.savedHashtags, &savedHashtags)
        read(.mylist, &mylist)
        read(.history, &history)
        read(.pinnedChannelIDs, &pinnedChannelIDs)
        read(.timetableChannelWidth, &timetableChannelWidth)
        read(.timetableHourHeight, &timetableHourHeight)
        read(.timetableHoverExpand, &timetableHoverExpand)
        read(.timetableDimsShopping, &timetableDimsShopping)
        read(.timetableGenreColors, &timetableGenreColors)
        read(.showsPlayerBackgroundImage, &showsPlayerBackgroundImage)
        read(.usesPureBlackPlayerBackground, &usesPureBlackPlayerBackground)
        read(.sortsChannelsByJikkyoForce, &sortsChannelsByJikkyoForce)
        read(.reversesChannelUpDown, &reversesChannelUpDown)
        read(.channelSelectionRequiresAlt, &channelSelectionRequiresAlt)
        read(.uses28HourClock, &uses28HourClock)
        read(.showsOriginalBroadcastTime, &showsOriginalBroadcastTime)
        read(.panelDisplayState, &panelDisplayState)
        read(.tvPanelTab, &tvPanelTab)
        read(.videoPanelTab, &videoPanelTab)
        read(.historyMaxCount, &historyMaxCount)
        read(.captionFont, &captionFont)
        read(.alwaysBordersCaption, &alwaysBordersCaption)
        read(.specifiesCaptionOpacity, &specifiesCaptionOpacity)
        read(.captionOpacity, &captionOpacity)
        read(.tvShowsSuperimpose, &tvShowsSuperimpose)
        read(.videoShowsSuperimpose, &videoShowsSuperimpose)
        read(.captureSaveMode, &captureSaveMode)
        read(.captureCaptionMode, &captureCaptionMode)
        read(.captureFilenamePattern, &captureFilenamePattern)
        read(.prefersPostingToNicolive, &prefersPostingToNicolive)
        read(.commentSpeedRate, &commentSpeedRate)
        read(.commentFontSize, &commentFontSize)
        read(.closesCommentFormAfterSending, &closesCommentFormAfterSending)
        read(.mutesVulgar, &mutesVulgar)
        read(.mutesAbusive, &mutesAbusive)
        read(.mutesBigSize, &mutesBigSize)
        read(.mutesFixed, &mutesFixed)
        read(.mutesColored, &mutesColored)
        read(.mutesConsecutive, &mutesConsecutive)
        read(.normalizesMutedKeywords, &normalizesMutedKeywords)
        read(.mutedKeywords, &mutedKeywords)
        read(.mutedUserIDs, &mutedUserIDs)
        read(.foldsPanelAfterTweet, &foldsPanelAfterTweet)
        read(.resetsHashtagOnProgramChange, &resetsHashtagOnProgramChange)
        read(.addsChannelHashtag, &addsChannelHashtag)
        read(.twitterReplyThreadMode, &twitterReplyThreadMode)
        read(.blueskyReplyThreadMode, &blueskyReplyThreadMode)
        read(.twitterTab, &twitterTab)
        read(.hashtagPosition, &hashtagPosition)
        read(.watermarkPosition, &watermarkPosition)
    }

    public static let defaultGenreColors: [String: GenreColor] = [
        "ニュース・報道": .white, "情報・ワイドショー": .white, "ドキュメンタリー・教養": .blue, "スポーツ": .cyan,
        "ドラマ": .pink, "アニメ・特撮": .yellow, "バラエティ": .lime, "音楽": .orange, "映画": .brown,
        "劇場・公演": .ochre, "趣味・教育": .teal, "福祉": .white, "その他": .white,
    ]
}

/// マイリストの 1 件。シリーズと録画番組が混ざる。
public struct MyListItem: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case series = "Series", video = "RecordedProgram" }
    public var type: Kind
    public var id: Int
    /// UNIX 秒。
    public var createdAt: Double

    public init(type: Kind, id: Int, createdAt: Double = Date.now.timeIntervalSince1970) {
        self.type = type
        self.id = id
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case type, id
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decode(Kind.self, forKey: .type)) ?? .video
        id = try c.decode(Int.self, forKey: .id)
        createdAt = c.unixTime(.createdAt) ?? 0
    }
}

/// 視聴履歴の 1 件。時刻は UNIX 秒。
public struct HistoryItem: Codable, Hashable, Sendable {
    public var videoID: Int
    public var lastPlaybackPosition: Double
    public var createdAt: Double
    public var updatedAt: Double

    public init(videoID: Int, lastPlaybackPosition: Double, createdAt: Double, updatedAt: Double) {
        self.videoID = videoID
        self.lastPlaybackPosition = lastPlaybackPosition
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case videoID = "video_id"
        case lastPlaybackPosition = "last_playback_position"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        videoID = try c.decode(Int.self, forKey: .videoID)
        lastPlaybackPosition = try c.decodeIfPresent(Double.self, forKey: .lastPlaybackPosition) ?? 0
        createdAt = c.unixTime(.createdAt) ?? 0
        updatedAt = c.unixTime(.updatedAt) ?? 0
    }
}

private extension KeyedDecodingContainer {
    /// UNIX 秒 (本家) か ISO 8601 の文字列 (このアプリの以前の版が端末に保存した形式)。
    func unixTime(_ key: Key) -> Double? {
        if let n = try? decode(Double.self, forKey: key) { return n }
        return (try? decode(String.self, forKey: key)).flatMap(ServerDate.parse)?.timeIntervalSince1970
    }
}

public struct MutedKeyword: Codable, Hashable, Sendable {
    public enum Match: String, Codable, Sendable, CaseIterable, Identifiable {
        case partial, forward, backward, exact, regex
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .partial: "部分一致"
            case .forward: "前方一致"
            case .backward: "後方一致"
            case .exact: "完全一致"
            case .regex: "正規表現"
            }
        }
    }
    public var match: Match
    public var pattern: String

    public init(match: Match = .partial, pattern: String) {
        self.match = match
        self.pattern = pattern
    }
}

public enum SizeOption: String, Codable, Sendable, CaseIterable, Identifiable {
    case wide = "Wide"
    case normal = "Normal"
    case narrow = "Narrow"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .wide: "広い"
        case .normal: "標準"
        case .narrow: "狭い"
        }
    }
}

public enum GenreColor: String, Codable, Sendable, CaseIterable, Identifiable {
    case white = "White"
    case pink = "Pink"
    case red = "Red"
    case orange = "Orange"
    case yellow = "Yellow"
    case lime = "Lime"
    case teal = "Teal"
    case cyan = "Cyan"
    case blue = "Blue"
    case ochre = "Ochre"
    case brown = "Brown"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .white: "白"
        case .pink: "ピンク"
        case .red: "赤"
        case .orange: "オレンジ"
        case .yellow: "黄"
        case .lime: "ライム"
        case .teal: "ティール"
        case .cyan: "シアン"
        case .blue: "青"
        case .ochre: "黄土"
        case .brown: "茶"
        }
    }
}

public enum PanelDisplayState: String, Codable, Sendable, CaseIterable, Identifiable {
    case restorePreviousState = "RestorePreviousState"
    case alwaysDisplay = "AlwaysDisplay"
    case alwaysFold = "AlwaysFold"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .restorePreviousState: "前回の状態を復元"
        case .alwaysDisplay: "常に表示"
        case .alwaysFold: "常に折りたたむ"
        }
    }
}

public enum TVPanelTab: String, Codable, Sendable, CaseIterable, Identifiable {
    case program = "Program"
    case channel = "Channel"
    case comment = "Comment"
    case twitter = "Twitter"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .program: "番組情報"
        case .channel: "チャンネル"
        case .comment: "コメント"
        case .twitter: "Twitter"
        }
    }
}

public enum VideoPanelTab: String, Codable, Sendable, CaseIterable, Identifiable {
    case recordedProgram = "RecordedProgram"
    case series = "Series"
    case comment = "Comment"
    case twitter = "Twitter"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .recordedProgram: "番組情報"
        case .series: "シリーズ"
        case .comment: "コメント"
        case .twitter: "Twitter"
        }
    }
}

public enum CaptureSaveMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case browser = "Browser"
    case uploadServer = "UploadServer"
    case both = "Both"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .browser: "この端末 (写真)"
        case .uploadServer: "サーバー"
        case .both: "この端末とサーバー"
        }
    }
}

public enum CaptureCaptionMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case videoOnly = "VideoOnly"
    case compositingCaption = "CompositingCaption"
    case both = "Both"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .videoOnly: "映像のみ"
        case .compositingCaption: "字幕を合成"
        case .both: "映像のみと字幕入りの両方"
        }
    }
}

public enum ReplyThreadMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case perHashtag = "PerHashtag"
    case perDay = "PerDay"
    case disabled = "Disabled"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .perHashtag: "ハッシュタグごと"
        case .perDay: "1 日ごと"
        case .disabled: "使わない"
        }
    }
}

public enum TwitterTab: String, Codable, Sendable, CaseIterable, Identifiable {
    case search = "Search"
    case timeline = "Timeline"
    case capture = "Capture"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .search: "検索"
        case .timeline: "タイムライン"
        case .capture: "キャプチャ"
        }
    }
}

public enum HashtagPosition: String, Codable, Sendable, CaseIterable, Identifiable {
    case prepend = "Prepend"
    case append = "Append"
    case prependWithLineBreak = "PrependWithLineBreak"
    case appendWithLineBreak = "AppendWithLineBreak"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .prepend: "本文の前"
        case .append: "本文の後"
        case .prependWithLineBreak: "本文の前 (改行)"
        case .appendWithLineBreak: "本文の後 (改行)"
        }
    }
}

public enum WatermarkPosition: String, Codable, Sendable, CaseIterable, Identifiable {
    case none = "None"
    case topLeft = "TopLeft"
    case topRight = "TopRight"
    case bottomLeft = "BottomLeft"
    case bottomRight = "BottomRight"
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .none: "入れない"
        case .topLeft: "左上"
        case .topRight: "右上"
        case .bottomLeft: "左下"
        case .bottomRight: "右下"
        }
    }
}

// MARK: - 同期

/// 端末とサーバーの設定をキーごとに突き合わせる。
///
/// `base` は最後に同期したときの内容。端末で変えたキーだけを端末の値にし、残りはサーバーの値を使うので、
/// ほかの端末や WebUI で変えた項目を古い値で上書きしない。
public enum SettingsSync {
    public static func merge(base: [String: JSONValue], local: [String: JSONValue],
                             server: [String: JSONValue]) -> [String: JSONValue] {
        var out = server
        for (key, value) in local where value != base[key] { out[key] = value }
        return out
    }

    public static func dictionary(_ s: ClientSettings) -> [String: JSONValue] {
        guard case .object(let o)? = try? JSONValue(encoding: s) else { return [:] }
        return o
    }

    public static func settings(_ d: [String: JSONValue]) -> ClientSettings {
        (try? JSONValue.object(d).decoded()) ?? ClientSettings()
    }
}

import Foundation

public struct RecordedVideo: Codable, Sendable, Hashable {
    public var id: Int
    public var status: String
    public var filePath: String
    public var fileHash: String
    public var fileSize: Int
    public var recordingStartTime: Date?
    public var recordingEndTime: Date?
    public var duration: Double
    public var containerFormat: String
    public var videoCodec: String
    public var videoCodecProfile: String?
    public var videoScanType: String?
    public var videoFrameRate: Double?
    public var videoResolutionWidth: Int
    public var videoResolutionHeight: Int
    public var primaryAudioCodec: String
    public var primaryAudioChannel: String
    public var secondaryAudioCodec: String?
    public var secondaryAudioChannel: String?
    public var cmSections: [CMSection]?
    public var thumbnailInfo: ThumbnailInfo?

    public struct CMSection: Codable, Sendable, Hashable {
        public var startTime: Double
        public var endTime: Double
        enum CodingKeys: String, CodingKey {
            case startTime = "start_time"
            case endTime = "end_time"
        }
    }

    public struct ThumbnailInfo: Codable, Sendable, Hashable {
        public var version: Int
        public var tile: Tile

        public struct Tile: Codable, Sendable, Hashable {
            public var imageWidth: Int
            public var imageHeight: Int
            public var tileWidth: Int
            public var tileHeight: Int
            public var totalTiles: Int
            public var columnCount: Int
            public var rowCount: Int
            public var intervalSec: Double

            enum CodingKeys: String, CodingKey {
                case imageWidth = "image_width"
                case imageHeight = "image_height"
                case tileWidth = "tile_width"
                case tileHeight = "tile_height"
                case totalTiles = "total_tiles"
                case columnCount = "column_count"
                case rowCount = "row_count"
                case intervalSec = "interval_sec"
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, status, duration
        case filePath = "file_path"
        case fileHash = "file_hash"
        case fileSize = "file_size"
        case recordingStartTime = "recording_start_time"
        case recordingEndTime = "recording_end_time"
        case containerFormat = "container_format"
        case videoCodec = "video_codec"
        case videoCodecProfile = "video_codec_profile"
        case videoScanType = "video_scan_type"
        case videoFrameRate = "video_frame_rate"
        case videoResolutionWidth = "video_resolution_width"
        case videoResolutionHeight = "video_resolution_height"
        case primaryAudioCodec = "primary_audio_codec"
        case primaryAudioChannel = "primary_audio_channel"
        case secondaryAudioCodec = "secondary_audio_codec"
        case secondaryAudioChannel = "secondary_audio_channel"
        case cmSections = "cm_sections"
        case thumbnailInfo = "thumbnail_info"
    }

    public var fileName: String { (filePath as NSString).lastPathComponent }
}

/// 録画番組 (`/api/videos`)。
public struct RecordedProgram: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var recordedVideo: RecordedVideo
    public var isPartiallyRecorded: Bool
    public var channel: Channel?
    public var seriesID: Int?
    public var seriesBroadcastPeriodID: Int?
    public var title: String
    public var seriesTitle: String?
    public var episodeNumber: String?
    public var subtitle: String?
    public var description: String
    public var detail: [String: String]
    public var startTime: Date
    public var endTime: Date
    public var duration: Double
    public var genres: [Genre]
    public var primaryAudioType: String?
    public var secondaryAudioType: String?
    public var networkID: Int?
    public var serviceID: Int?
    public var eventID: Int?
    public var isFree: Bool
    public var recordingStartMargin: Double
    public var recordingEndMargin: Double

    enum CodingKeys: String, CodingKey {
        case id, channel, title, subtitle, description, detail, duration, genres
        case networkID = "network_id"
        case serviceID = "service_id"
        case eventID = "event_id"
        case isFree = "is_free"
        case recordingStartMargin = "recording_start_margin"
        case recordingEndMargin = "recording_end_margin"
        case recordedVideo = "recorded_video"
        case isPartiallyRecorded = "is_partially_recorded"
        case seriesID = "series_id"
        case seriesBroadcastPeriodID = "series_broadcast_period_id"
        case seriesTitle = "series_title"
        case episodeNumber = "episode_number"
        case startTime = "start_time"
        case endTime = "end_time"
        case primaryAudioType = "primary_audio_type"
        case secondaryAudioType = "secondary_audio_type"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        recordedVideo = try c.decode(RecordedVideo.self, forKey: .recordedVideo)
        isPartiallyRecorded = try c.decodeIfPresent(Bool.self, forKey: .isPartiallyRecorded) ?? false
        channel = try c.decodeIfPresent(Channel.self, forKey: .channel)
        seriesID = try c.decodeIfPresent(Int.self, forKey: .seriesID)
        seriesBroadcastPeriodID = try c.decodeIfPresent(Int.self, forKey: .seriesBroadcastPeriodID)
        title = try c.decode(String.self, forKey: .title)
        seriesTitle = try c.decodeIfPresent(String.self, forKey: .seriesTitle)
        episodeNumber = try c.decodeIfPresent(String.self, forKey: .episodeNumber)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        detail = try c.decodeIfPresent([String: String].self, forKey: .detail) ?? [:]
        startTime = try c.decode(Date.self, forKey: .startTime)
        endTime = try c.decode(Date.self, forKey: .endTime)
        duration = try c.decode(Double.self, forKey: .duration)
        genres = try c.decodeIfPresent([Genre].self, forKey: .genres) ?? []
        primaryAudioType = try c.decodeIfPresent(String.self, forKey: .primaryAudioType)
        secondaryAudioType = try c.decodeIfPresent(String.self, forKey: .secondaryAudioType)
        networkID = try c.decodeIfPresent(Int.self, forKey: .networkID)
        serviceID = try c.decodeIfPresent(Int.self, forKey: .serviceID)
        eventID = try c.decodeIfPresent(Int.self, forKey: .eventID)
        isFree = try c.decodeIfPresent(Bool.self, forKey: .isFree) ?? true
        recordingStartMargin = try c.decodeIfPresent(Double.self, forKey: .recordingStartMargin) ?? 0
        recordingEndMargin = try c.decodeIfPresent(Double.self, forKey: .recordingEndMargin) ?? 0
    }

    public var isRecording: Bool { recordedVideo.status == "Recording" }
    public var analysisFailed: Bool { recordedVideo.status == "AnalysisFailed" }
    /// 録画ファイルの先頭から番組の始まりまでの秒数。
    public var startOffset: Double {
        recordedVideo.recordingStartTime.map { startTime.timeIntervalSince($0) } ?? recordingStartMargin
    }
    /// 再エンコードせずに録画ファイルをそのまま再生できるか。
    public var canPlayOriginal: Bool { !isRecording && recordedVideo.containerFormat == "MPEG-TS" }
    public var hasSecondaryAudio: Bool { recordedVideo.secondaryAudioCodec != nil }
}

public struct RecordedPrograms: Codable, Sendable {
    public var total: Int
    public var recordedPrograms: [RecordedProgram]

    enum CodingKeys: String, CodingKey {
        case total
        case recordedPrograms = "recorded_programs"
    }
}

public enum VideoOrder: String, Sendable, CaseIterable, Identifiable {
    case desc, asc
    case filePathAsc = "file_path_asc"
    case filePathDesc = "file_path_desc"

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .desc: "録画日時が新しい順"
        case .asc: "録画日時が古い順"
        case .filePathAsc: "ファイル名順"
        case .filePathDesc: "ファイル名の逆順"
        }
    }
}

// MARK: - シリーズ

public struct Series: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var title: String
    public var description: String
    public var genres: [Genre]
    public var broadcastPeriods: [BroadcastPeriod]

    public struct BroadcastPeriod: Codable, Sendable, Hashable {
        public var channel: Channel
        public var startDate: String
        public var endDate: String
        public var recordedPrograms: [RecordedProgram]

        enum CodingKeys: String, CodingKey {
            case channel
            case startDate = "start_date"
            case endDate = "end_date"
            case recordedPrograms = "recorded_programs"
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, description, genres
        case broadcastPeriods = "broadcast_periods"
    }

    public var allEpisodes: [RecordedProgram] { broadcastPeriods.flatMap(\.recordedPrograms) }
}

public struct SeriesList: Codable, Sendable {
    public var total: Int
    public var seriesList: [Series]

    enum CodingKeys: String, CodingKey {
        case total
        case seriesList = "series_list"
    }
}

/// 録画番組の視聴画質 (サーバーの `quality` パスに渡す値)。
public enum VideoQuality: String, Codable, Sendable, CaseIterable, Identifiable {
    case original, q1080p60 = "1080p-60fps", q1080p = "1080p", q810p = "810p", q720p = "720p", q540p = "540p", q480p = "480p",
         q360p = "360p", q240p = "240p"

    public var id: String { rawValue }

    /// オフライン保存で選べる画質 (オリジナルはサーバーが変換しないので選べない)。
    public static let encoded = allCases.filter { $0 != .original }

    public var label: String {
        switch self {
        case .original: "オリジナル"
        case .q1080p60: "1080p (60fps)"
        default: rawValue
        }
    }

    /// 映像と音声を合わせたおおよそのビットレート (Mbps)。容量の見積もりに使う。
    public var approximateMbps: Double {
        switch self {
        case .original: 16
        case .q1080p60: 9.5
        case .q1080p: 6.5
        case .q810p: 5.0
        case .q720p: 4.5
        case .q540p: 3.0
        case .q480p: 2.0
        case .q360p: 1.5
        case .q240p: 0.8
        }
    }

    /// サーバーの API に渡す画質。24fps は 1080p (60fps) とは併用できない。
    public func path(hevc: Bool, film: Bool = false) -> String {
        guard self != .original else { return rawValue }
        return rawValue + (hevc ? "-hevc" : "") + (film && self != .q1080p60 ? "-24fps" : "")
    }

    /// 保存したときのおおよその容量 (バイト)。
    public func estimatedBytes(duration: Double, hevc: Bool) -> Int {
        Int(approximateMbps * (hevc ? 0.5 : 1) * 1_000_000 / 8 * duration)
    }
}

/// ライブストリームの状態 (`/events` の Server-Sent Events)。
public struct LiveStreamStatus: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case offline = "Offline", standby = "Standby", onAir = "ONAir", idling = "Idling", restart = "Restart" }
    public var status: Status
    public var detail: String
    public var clientCount: Int

    enum CodingKeys: String, CodingKey {
        case status, detail
        case clientCount = "client_count"
    }
}

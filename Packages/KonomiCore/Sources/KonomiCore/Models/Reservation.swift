import Foundation

public struct RecordSettings: Codable, Sendable, Hashable {
    public var isEnabled = true
    public var priority = 3
    public var recordingFolders: [RecordingFolder] = []
    public var recordingStartMargin: Int?
    public var recordingEndMargin: Int?
    public var recordingMode = "SpecifiedService"
    public var captionRecordingMode: OptionalMode = .default
    public var dataBroadcastingRecordingMode: OptionalMode = .default
    public var postRecordingMode: PostRecordingMode = .default
    public var postRecordingBatFilePath: String?
    public var isEventRelayFollowEnabled = true
    public var isExactRecordingEnabled = false
    public var isOnesegSeparateOutputEnabled = false
    public var isSequentialRecordingInSingleFileEnabled = false
    public var forcedTunerID: Int?

    public init() {}

    public enum OptionalMode: String, Codable, Sendable, CaseIterable {
        case `default` = "Default", enable = "Enable", disable = "Disable"
        public var label: String {
            switch self {
            case .default: "既定"
            case .enable: "録画する"
            case .disable: "録画しない"
            }
        }
    }

    public enum PostRecordingMode: String, Codable, Sendable, CaseIterable {
        case `default` = "Default", nothing = "Nothing", standby = "Standby", standbyAndReboot = "StandbyAndReboot",
             suspend = "Suspend", suspendAndReboot = "SuspendAndReboot", shutdown = "Shutdown"
        public var label: String {
            switch self {
            case .default: "既定"
            case .nothing: "何もしない"
            case .standby: "スタンバイ"
            case .standbyAndReboot: "スタンバイ (復帰後再起動)"
            case .suspend: "休止"
            case .suspendAndReboot: "休止 (復帰後再起動)"
            case .shutdown: "シャットダウン"
            }
        }
    }

    public struct RecordingFolder: Codable, Sendable, Hashable {
        public var recordingFolderPath: String
        public var recordingFileNameTemplate: String?
        public var isOnesegSeparateRecordingFolder = false

        public init(recordingFolderPath: String, recordingFileNameTemplate: String? = nil) {
            self.recordingFolderPath = recordingFolderPath
            self.recordingFileNameTemplate = recordingFileNameTemplate
        }

        enum CodingKeys: String, CodingKey {
            case recordingFolderPath = "recording_folder_path"
            case recordingFileNameTemplate = "recording_file_name_template"
            case isOnesegSeparateRecordingFolder = "is_oneseg_separate_recording_folder"
        }
    }

    enum CodingKeys: String, CodingKey {
        case priority
        case isEnabled = "is_enabled"
        case recordingFolders = "recording_folders"
        case recordingStartMargin = "recording_start_margin"
        case recordingEndMargin = "recording_end_margin"
        case recordingMode = "recording_mode"
        case captionRecordingMode = "caption_recording_mode"
        case dataBroadcastingRecordingMode = "data_broadcasting_recording_mode"
        case postRecordingMode = "post_recording_mode"
        case postRecordingBatFilePath = "post_recording_bat_file_path"
        case isEventRelayFollowEnabled = "is_event_relay_follow_enabled"
        case isExactRecordingEnabled = "is_exact_recording_enabled"
        case isOnesegSeparateOutputEnabled = "is_oneseg_separate_output_enabled"
        case isSequentialRecordingInSingleFileEnabled = "is_sequential_recording_in_single_file_enabled"
        case forcedTunerID = "forced_tuner_id"
    }
}

public struct Reservation: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var channel: Channel
    public var program: Program
    public var isRecordingInProgress: Bool
    public var recordingAvailability: Availability
    public var comment: String
    public var scheduledRecordingFileName: String
    public var estimatedRecordingFileSize: Int
    public var recordSettings: RecordSettings

    public enum Availability: String, Codable, Sendable {
        case full = "Full", partial = "Partial", unavailable = "Unavailable"
    }

    enum CodingKeys: String, CodingKey {
        case id, channel, program, comment
        case isRecordingInProgress = "is_recording_in_progress"
        case recordingAvailability = "recording_availability"
        case scheduledRecordingFileName = "scheduled_recording_file_name"
        case estimatedRecordingFileSize = "estimated_recording_file_size"
        case recordSettings = "record_settings"
    }

    /// 一覧で分ける区分。
    public enum Group: Int, CaseIterable, Sendable {
        case recording, upcoming, shortage, disabled
        public var label: String {
            switch self {
            case .recording: "録画中"
            case .upcoming: "予約"
            case .shortage: "チューナー不足"
            case .disabled: "無効"
            }
        }
    }

    public var group: Group {
        if isRecordingInProgress { return .recording }
        if !recordSettings.isEnabled { return .disabled }
        if recordingAvailability != .full { return .shortage }
        return .upcoming
    }
}

public struct Reservations: Codable, Sendable {
    public var total: Int
    public var reservations: [Reservation]
}

public struct ReservationCondition: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var reservationCount: Int
    public var programSearchCondition: ProgramSearchCondition
    public var recordSettings: RecordSettings

    enum CodingKeys: String, CodingKey {
        case id
        case reservationCount = "reservation_count"
        case programSearchCondition = "program_search_condition"
        case recordSettings = "record_settings"
    }
}

public struct ReservationConditions: Codable, Sendable {
    public var total: Int
    public var reservationConditions: [ReservationCondition]

    enum CodingKeys: String, CodingKey {
        case total
        case reservationConditions = "reservation_conditions"
    }
}

public struct RecordSettingsPresets: Codable, Sendable {
    public var globalDefaults: GlobalDefaults?
    public var presets: [Preset]

    /// 録画設定で「既定」を選んだときに EDCB が使う値。
    public struct GlobalDefaults: Codable, Sendable, Hashable {
        public var recordingStartMargin: Int
        public var recordingEndMargin: Int
        public var captionRecordingMode: RecordSettings.OptionalMode
        public var dataBroadcastingRecordingMode: RecordSettings.OptionalMode
        public var postRecordingMode: RecordSettings.PostRecordingMode

        enum CodingKeys: String, CodingKey {
            case recordingStartMargin = "recording_start_margin"
            case recordingEndMargin = "recording_end_margin"
            case captionRecordingMode = "caption_recording_mode"
            case dataBroadcastingRecordingMode = "data_broadcasting_recording_mode"
            case postRecordingMode = "post_recording_mode"
        }
    }

    enum CodingKeys: String, CodingKey {
        case presets
        case globalDefaults = "global_defaults"
    }

    public struct Preset: Codable, Sendable, Hashable, Identifiable {
        public var id: Int
        public var name: String
        public var recordSettings: RecordSettings

        enum CodingKeys: String, CodingKey {
            case id, name
            case recordSettings = "record_settings"
        }
    }
}

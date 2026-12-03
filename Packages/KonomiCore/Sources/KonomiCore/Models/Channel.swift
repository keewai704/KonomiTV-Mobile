import Foundation

/// 放送波の種別。サーバーの `type` と同じ値を持つ。
public enum ChannelType: String, Codable, Sendable, CaseIterable, Identifiable {
    case gr = "GR", bs = "BS", cs = "CS", catv = "CATV", sky = "SKY", bs4k = "BS4K"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .gr: "地デジ"
        case .bs: "BS"
        case .cs: "CS"
        case .catv: "CATV"
        case .sky: "SKY"
        case .bs4k: "BS4K"
        }
    }
}

public struct Channel: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var displayChannelID: String
    public var networkID: Int
    public var serviceID: Int
    public var transportStreamID: Int?
    public var remoconID: Int
    public var channelNumber: String
    public var type: ChannelType
    public var name: String
    public var jikkyoForce: Int?
    public var isSubchannel: Bool
    public var isRadiochannel: Bool
    public var isWatchable: Bool

    enum CodingKeys: String, CodingKey {
        case id, type, name
        case displayChannelID = "display_channel_id"
        case networkID = "network_id"
        case serviceID = "service_id"
        case transportStreamID = "transport_stream_id"
        case remoconID = "remocon_id"
        case channelNumber = "channel_number"
        case jikkyoForce = "jikkyo_force"
        case isSubchannel = "is_subchannel"
        case isRadiochannel = "is_radiochannel"
        case isWatchable = "is_watchable"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayChannelID = try c.decode(String.self, forKey: .displayChannelID)
        networkID = try c.decode(Int.self, forKey: .networkID)
        serviceID = try c.decode(Int.self, forKey: .serviceID)
        transportStreamID = try c.decodeIfPresent(Int.self, forKey: .transportStreamID)
        remoconID = try c.decodeIfPresent(Int.self, forKey: .remoconID) ?? 0
        channelNumber = try c.decode(String.self, forKey: .channelNumber)
        type = try c.decode(ChannelType.self, forKey: .type)
        name = try c.decode(String.self, forKey: .name)
        jikkyoForce = try c.decodeIfPresent(Int.self, forKey: .jikkyoForce)
        isSubchannel = try c.decodeIfPresent(Bool.self, forKey: .isSubchannel) ?? false
        isRadiochannel = try c.decodeIfPresent(Bool.self, forKey: .isRadiochannel) ?? false
        isWatchable = try c.decodeIfPresent(Bool.self, forKey: .isWatchable) ?? true
    }
}

/// 現在・次の番組と視聴者数つきのチャンネル (`/api/channels`)。
public struct LiveChannel: Codable, Sendable, Hashable, Identifiable {
    public var channel: Channel
    public var isDisplay: Bool
    public var viewerCount: Int
    public var programPresent: Program?
    public var programFollowing: Program?

    public var id: String { channel.id }

    enum CodingKeys: String, CodingKey {
        case isDisplay = "is_display"
        case viewerCount = "viewer_count"
        case programPresent = "program_present"
        case programFollowing = "program_following"
    }

    public init(from decoder: Decoder) throws {
        channel = try Channel(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isDisplay = try c.decodeIfPresent(Bool.self, forKey: .isDisplay) ?? true
        viewerCount = try c.decodeIfPresent(Int.self, forKey: .viewerCount) ?? 0
        programPresent = try c.decodeIfPresent(Program.self, forKey: .programPresent)
        programFollowing = try c.decodeIfPresent(Program.self, forKey: .programFollowing)
    }

    public func encode(to encoder: Encoder) throws {
        try channel.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isDisplay, forKey: .isDisplay)
        try c.encode(viewerCount, forKey: .viewerCount)
        try c.encodeIfPresent(programPresent, forKey: .programPresent)
        try c.encodeIfPresent(programFollowing, forKey: .programFollowing)
    }
}

public struct LiveChannels: Codable, Sendable {
    public var gr: [LiveChannel]
    public var bs: [LiveChannel]
    public var cs: [LiveChannel]
    public var catv: [LiveChannel]
    public var sky: [LiveChannel]
    public var bs4k: [LiveChannel]

    enum CodingKeys: String, CodingKey {
        case gr = "GR", bs = "BS", cs = "CS", catv = "CATV", sky = "SKY", bs4k = "BS4K"
    }

    public subscript(type: ChannelType) -> [LiveChannel] {
        switch type {
        case .gr: gr
        case .bs: bs
        case .cs: cs
        case .catv: catv
        case .sky: sky
        case .bs4k: bs4k
        }
    }

    /// 表示する種別だけ (空の種別は出さない)。
    public var availableTypes: [ChannelType] {
        ChannelType.allCases.filter { !self[$0].filter(\.isDisplay).isEmpty }
    }

    public var all: [LiveChannel] { ChannelType.allCases.flatMap { self[$0] } }
}

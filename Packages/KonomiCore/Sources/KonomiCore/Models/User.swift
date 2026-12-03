import Foundation

public struct User: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var name: String
    public var isAdmin: Bool
    public var niconicoUserID: Int?
    public var niconicoUserName: String?
    public var niconicoUserPremium: Bool?
    public var twitterAccounts: [TwitterAccount]
    public var blueskyAccounts: [BlueskyAccount]
    public var accountLinks: [AccountLink]

    enum CodingKeys: String, CodingKey {
        case id, name
        case isAdmin = "is_admin"
        case niconicoUserID = "niconico_user_id"
        case niconicoUserName = "niconico_user_name"
        case niconicoUserPremium = "niconico_user_premium"
        case twitterAccounts = "twitter_accounts"
        case blueskyAccounts = "bluesky_accounts"
        case accountLinks = "account_links"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        isAdmin = try c.decode(Bool.self, forKey: .isAdmin)
        niconicoUserID = try c.decodeIfPresent(Int.self, forKey: .niconicoUserID)
        niconicoUserName = try c.decodeIfPresent(String.self, forKey: .niconicoUserName)
        niconicoUserPremium = try c.decodeIfPresent(Bool.self, forKey: .niconicoUserPremium)
        twitterAccounts = try c.decodeIfPresent([TwitterAccount].self, forKey: .twitterAccounts) ?? []
        blueskyAccounts = try c.decodeIfPresent([BlueskyAccount].self, forKey: .blueskyAccounts) ?? []
        accountLinks = try c.decodeIfPresent([AccountLink].self, forKey: .accountLinks) ?? []
    }
}

public struct TwitterAccount: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var name: String
    public var screenName: String
    public var iconURL: String

    enum CodingKeys: String, CodingKey {
        case id, name
        case screenName = "screen_name"
        case iconURL = "icon_url"
    }
}

public struct BlueskyAccount: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var did: String
    public var handle: String
    public var name: String
    public var iconURL: String

    enum CodingKeys: String, CodingKey {
        case id, did, handle, name
        case iconURL = "icon_url"
    }
}

public struct AccountLink: Codable, Sendable, Hashable, Identifiable {
    public var id: Int
    public var twitterAccount: TwitterAccount
    public var blueskyAccount: BlueskyAccount

    enum CodingKeys: String, CodingKey {
        case id
        case twitterAccount = "twitter_account"
        case blueskyAccount = "bluesky_account"
    }
}

public struct UserAccessToken: Codable, Sendable {
    public var accessToken: String
    public var tokenType: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
    }
}

public struct VersionInformation: Codable, Sendable, Hashable {
    public var version: String
    public var latestVersion: String?
    public var environment: String
    public var backend: String
    public var encoder: String

    enum CodingKeys: String, CodingKey {
        case version, environment, backend, encoder
        case latestVersion = "latest_version"
    }

    /// キーワード自動予約などは EDCB バックエンドのときだけ使える。
    public var isEDCB: Bool { backend == "EDCB" }

    /// `0.15.0` のような版を数値の配列にして比べる (`-dev` などの接尾辞は無視)。
    public func isAtLeast(_ other: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.split(separator: "-").first.map { $0.split(separator: ".").compactMap { Int($0) } } ?? []
        }
        let a = parts(version), b = parts(other)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return true
    }
}

public struct MaintenanceTaskStatus: Codable, Sendable, Hashable {
    public var isRunning: Bool
    public var processedCount: Int
    public var totalCount: Int

    enum CodingKeys: String, CodingKey {
        case isRunning = "is_running"
        case processedCount = "processed_count"
        case totalCount = "total_count"
    }

    public var fraction: Double { totalCount > 0 ? Double(processedCount) / Double(totalCount) : 0 }
}

public enum MaintenanceTask: String, Sendable, CaseIterable, Identifiable {
    case batchScan = "batch-scan"
    case backgroundAnalysis = "background-analysis"
    case captureScan = "capture-scan"
    case databaseVacuum = "database-vacuum"

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .batchScan: "録画フォルダを一括スキャン"
        case .backgroundAnalysis: "バックグラウンド解析を再実行"
        case .captureScan: "キャプチャフォルダをスキャン"
        case .databaseVacuum: "データベースを最適化"
        }
    }
}

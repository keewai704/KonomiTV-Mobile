import Foundation
import KonomiCore
import Observation

nonisolated struct MyListItem: Codable, Hashable, Sendable {
    var id: Int
    var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
    }
}

nonisolated struct HistoryItem: Codable, Hashable, Sendable {
    var videoID: Int
    var lastPlaybackPosition: Double
    var createdAt: Date
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case videoID = "video_id"
        case lastPlaybackPosition = "last_playback_position"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

nonisolated enum LiveQuality: String, CaseIterable, Identifiable, Codable, Sendable {
    case original = "original", q1080p60 = "1080p-60fps", q1080p = "1080p", q810p = "810p", q720p = "720p",
         q540p = "540p", q480p = "480p", q360p = "360p", q240p = "240p"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .original: "オリジナル"
        case .q1080p60: "1080p (60fps)"
        default: rawValue
        }
    }
}

/// 端末の設定。マイリスト・視聴履歴・ピン留めはサーバーの「クライアント設定」と同期する。
@Observable
final class AppSettings {
    @ObservationIgnored private let d = UserDefaults.standard

    var pinnedChannelIDs: [String] { didSet { save("pinned_channel_ids", pinnedChannelIDs) } }
    var mylist: [MyListItem] { didSet { save("mylist", mylist) } }
    var history: [HistoryItem] { didSet { save("watched_history", history) } }
    var mutedKeywords: [String] { didSet { save("muted_comment_keywords", mutedKeywords) } }
    var mutedUserIDs: [String] { didSet { save("muted_niconico_user_ids", mutedUserIDs) } }

    var liveQualityWiFi: LiveQuality { didSet { d.set(liveQualityWiFi.rawValue, forKey: "liveQualityWiFi") } }
    var liveQualityCellular: LiveQuality { didSet { d.set(liveQualityCellular.rawValue, forKey: "liveQualityCellular") } }
    var videoQualityWiFi: VideoQuality { didSet { d.set(videoQualityWiFi.rawValue, forKey: "videoQualityWiFi") } }
    var videoQualityCellular: VideoQuality { didSet { d.set(videoQualityCellular.rawValue, forKey: "videoQualityCellular") } }
    var preferHEVC: Bool { didSet { d.set(preferHEVC, forKey: "preferHEVC") } }
    var showsComments: Bool { didSet { d.set(showsComments, forKey: "showsComments") } }
    var commentSpeed: Double { didSet { d.set(commentSpeed, forKey: "commentSpeed") } }
    var commentSize: Double { didSet { d.set(commentSize, forKey: "commentSize") } }
    var commentOpacity: Double { didSet { d.set(commentOpacity, forKey: "commentOpacity") } }
    var showsCaptions: Bool { didSet { d.set(showsCaptions, forKey: "showsCaptions") } }
    var captionFontRounded: Bool { didSet { d.set(captionFontRounded, forKey: "captionFontRounded") } }
    var captionBackground: Bool { didSet { d.set(captionBackground, forKey: "captionBackground") } }
    var dataBroadcastingEnabled: Bool { didSet { d.set(dataBroadcastingEnabled, forKey: "dataBroadcastingEnabled") } }
    var captureSavesToPhotos: Bool { didSet { d.set(captureSavesToPhotos, forKey: "captureSavesToPhotos") } }
    var captureUploadsToServer: Bool { didSet { d.set(captureUploadsToServer, forKey: "captureUploadsToServer") } }
    var captureWithComments: Bool { didSet { d.set(captureWithComments, forKey: "captureWithComments") } }
    var captureWithCaptions: Bool { didSet { d.set(captureWithCaptions, forKey: "captureWithCaptions") } }
    var showsTimetableGenreColors: Bool { didSet { d.set(showsTimetableGenreColors, forKey: "timetableGenreColors") } }
    var timetableHourHeight: Double { didSet { d.set(timetableHourHeight, forKey: "timetableHourHeight") } }
    var syncsSettings: Bool { didSet { d.set(syncsSettings, forKey: "syncsSettings") } }
    var autoplayNext: Bool { didSet { d.set(autoplayNext, forKey: "autoplayNext") } }
    var resumesPlayback: Bool { didSet { d.set(resumesPlayback, forKey: "resumesPlayback") } }

    init() {
        func load<T: Decodable>(_ key: String, _ fallback: T) -> T {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let v = try? APIClient.decoder.decode(T.self, from: data) else { return fallback }
            return v
        }
        let d = UserDefaults.standard
        pinnedChannelIDs = load("pinned_channel_ids", [])
        mylist = load("mylist", [])
        history = load("watched_history", [])
        mutedKeywords = load("muted_comment_keywords", [])
        mutedUserIDs = load("muted_niconico_user_ids", [])
        liveQualityWiFi = LiveQuality(rawValue: d.string(forKey: "liveQualityWiFi") ?? "") ?? .q1080p60
        liveQualityCellular = LiveQuality(rawValue: d.string(forKey: "liveQualityCellular") ?? "") ?? .q480p
        videoQualityWiFi = VideoQuality(rawValue: d.string(forKey: "videoQualityWiFi") ?? "") ?? .q1080p60
        videoQualityCellular = VideoQuality(rawValue: d.string(forKey: "videoQualityCellular") ?? "") ?? .q480p
        preferHEVC = d.object(forKey: "preferHEVC") as? Bool ?? true
        showsComments = d.object(forKey: "showsComments") as? Bool ?? true
        commentSpeed = d.object(forKey: "commentSpeed") as? Double ?? 1
        commentSize = d.object(forKey: "commentSize") as? Double ?? 1
        commentOpacity = d.object(forKey: "commentOpacity") as? Double ?? 1
        showsCaptions = d.object(forKey: "showsCaptions") as? Bool ?? false
        captionFontRounded = d.object(forKey: "captionFontRounded") as? Bool ?? true
        captionBackground = d.object(forKey: "captionBackground") as? Bool ?? false
        dataBroadcastingEnabled = d.object(forKey: "dataBroadcastingEnabled") as? Bool ?? false
        captureSavesToPhotos = d.object(forKey: "captureSavesToPhotos") as? Bool ?? true
        captureUploadsToServer = d.object(forKey: "captureUploadsToServer") as? Bool ?? true
        captureWithComments = d.object(forKey: "captureWithComments") as? Bool ?? false
        captureWithCaptions = d.object(forKey: "captureWithCaptions") as? Bool ?? true
        showsTimetableGenreColors = d.object(forKey: "timetableGenreColors") as? Bool ?? true
        timetableHourHeight = d.object(forKey: "timetableHourHeight") as? Double ?? 180
        syncsSettings = d.object(forKey: "syncsSettings") as? Bool ?? true
        autoplayNext = d.object(forKey: "autoplayNext") as? Bool ?? false
        resumesPlayback = d.object(forKey: "resumesPlayback") as? Bool ?? true
    }

    @ObservationIgnored private var client: APIClient?
    @ObservationIgnored private var pushTask: Task<Void, Never>?

    private func save<T: Encodable>(_ key: String, _ value: T) {
        if let data = try? APIClient.encoder.encode(value) { d.set(data, forKey: key) }
        schedulePush()
    }

    // MARK: マイリスト・視聴履歴

    func isInMyList(_ id: Int) -> Bool { mylist.contains { $0.id == id } }

    func toggleMyList(_ id: Int) {
        if let i = mylist.firstIndex(where: { $0.id == id }) { mylist.remove(at: i) }
        else { mylist.insert(MyListItem(id: id, createdAt: .now), at: 0) }
    }

    func position(for id: Int) -> Double? { history.first { $0.videoID == id }?.lastPlaybackPosition }

    func recordPlayback(_ id: Int, position: Double) {
        let now = Date.now
        if let i = history.firstIndex(where: { $0.videoID == id }) {
            var h = history.remove(at: i)
            h.lastPlaybackPosition = position
            h.updatedAt = now
            history.insert(h, at: 0)
        } else {
            history.insert(HistoryItem(videoID: id, lastPlaybackPosition: position, createdAt: now, updatedAt: now), at: 0)
        }
        if history.count > 200 { history.removeLast(history.count - 200) }
    }

    func togglePin(_ id: String) {
        if let i = pinnedChannelIDs.firstIndex(of: id) { pinnedChannelIDs.remove(at: i) }
        else { pinnedChannelIDs.append(id) }
    }

    // MARK: サーバーとの同期

    /// サーバーに保存された設定のうち、この端末で使う項目を取り込む。
    func pull(from client: APIClient) async {
        self.client = client
        guard syncsSettings, let data = try? await client.clientSettings(),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        func decode<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
            guard let v = obj[key], let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
            return try? APIClient.decoder.decode(T.self, from: d)
        }
        // サーバーは時刻を UNIX 秒で持つ。
        if let v = decode("pinned_channel_ids", [String].self) { pinnedChannelIDs = v }
        if let v = decode("mylist", [MyListItem].self) { mylist = v }
        if let v = decode("watched_history", [HistoryItem].self) { history = v }
        if let v = decode("muted_comment_keywords", [MutedKeyword].self) { mutedKeywords = v.map(\.pattern) }
        if let v = decode("muted_niconico_user_ids", [String].self) { mutedUserIDs = v }
    }

    func attach(_ client: APIClient?) { self.client = client }

    private func schedulePush() {
        guard syncsSettings, let client, client.token != nil else { return }
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            await self.push(to: client)
        }
    }

    /// サーバーの設定を読み、同期する項目だけを書き換えて戻す (ほかの端末の項目は残す)。
    private func push(to client: APIClient) async {
        guard let data = try? await client.clientSettings(),
              var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        func put<T: Encodable>(_ key: String, _ v: T) {
            if let d = try? Self.unixEncoder.encode(v), let j = try? JSONSerialization.jsonObject(with: d) { obj[key] = j }
        }
        put("pinned_channel_ids", pinnedChannelIDs)
        put("mylist", mylist)
        put("watched_history", history)
        put("muted_niconico_user_ids", mutedUserIDs)
        let existing = (obj["muted_comment_keywords"] as? [[String: Any]]) ?? []
        let kept = existing.filter { mutedKeywords.contains(($0["pattern"] as? String) ?? "") }
        let keptPatterns = Set(kept.compactMap { $0["pattern"] as? String })
        obj["muted_comment_keywords"] = kept + mutedKeywords.filter { !keptPatterns.contains($0) }
            .map { ["match": "partial", "pattern": $0] }
        if let body = try? JSONSerialization.data(withJSONObject: obj) {
            try? await client.putClientSettings(body)
        }
    }

    private static let unixEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    nonisolated struct MutedKeyword: Decodable, Sendable { var pattern: String }
}

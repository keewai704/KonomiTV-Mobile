import KonomiCore
import Observation
import SwiftUI

/// 回線の種類ごとの再生の設定。
nonisolated struct StreamProfile: Codable, Equatable, Sendable {
    var live: VideoQuality
    var video: VideoQuality
    var liveHEVC: Bool
    var videoHEVC: Bool
    var liveFilm = false
    var videoFilm = false
    var lowLatency: Bool
}

/// L 字画面 (災害時の字幕枠) を切り取る設定。
nonisolated struct ScreenCrop: Codable, Equatable, Sendable {
    enum Origin: String, Codable, CaseIterable, Identifiable {
        case topRight = "TopRight", bottomRight = "BottomRight", topLeft = "TopLeft", bottomLeft = "BottomLeft"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .topRight: "右上"
            case .bottomRight: "右下"
            case .topLeft: "左上"
            case .bottomLeft: "左下"
            }
        }
    }
    var enabled = false
    /// 100〜200 %
    var zoom = 100.0
    /// 0〜100 %
    var x = 0.0
    var y = 0.0
    var origin = Origin.bottomRight

    /// 元の映像のうち表示する範囲 (全体を 1 とした割合)。切り取らないときは nil。
    var visibleRect: CGRect? {
        guard enabled, zoom > 100 else { return nil }
        let size = 100 / zoom, slack = 1 - size
        let left = origin == .topLeft || origin == .bottomLeft, top = origin == .topLeft || origin == .topRight
        return CGRect(x: slack * (left ? x / 100 : 1 - x / 100), y: slack * (top ? y / 100 : 1 - y / 100), width: size, height: size)
    }
}

/// この端末だけの設定 (サーバーと同期しない)。
nonisolated struct LocalSettings: Codable, Equatable, Sendable {
    var wifi = StreamProfile(live: .q1080p60, video: .q1080p60, liveHEVC: false, videoHEVC: false, lowLatency: true)
    var cellular = StreamProfile(live: .q480p, video: .q480p, liveHEVC: true, videoHEVC: true, lowLatency: false)
    var showsComments = true
    var showsAllComments = false
    var commentOpacity = 1.0
    var showsCaptions = false
    var showsCaptionBackground = false
    var crop = ScreenCrop()
    var dataBroadcasting = true
    var dataBroadcastingInternet = false
    var zipCode = ""
    var prefecture = DataBroadcastingArea.unset
    var copiesCaptures = false
    var panelShown = true
    /// `t:screenName` または `b:handle`。
    var socialAccount = ""
    /// 組にしたアカウントで投稿する先。
    var postsToTwitter = true
    var postsToBluesky = true
    var replyThreads: [String: ReplyThread.State] = [:]
    var autoplayNext = false
    var resumesPlayback = true
    var syncs = false
}

/// 端末の設定と、サーバーの「クライアント設定」に同期する設定。
@Observable
final class AppSettings {
    /// WebUI と共有する設定。
    var synced: ClientSettings {
        didSet {
            guard synced != oldValue else { return }
            ClockStyle.shared.uses28Hour = synced.uses28HourClock
            Self.store(SettingsSync.dictionary(synced), "syncedSettings")
            if !applying { schedulePush() }
        }
    }
    var local: LocalSettings { didSet { if local != oldValue { Self.store(local, "localSettings") } } }

    @ObservationIgnored private var client: APIClient?
    @ObservationIgnored private var pushTask: Task<Void, Never>?
    /// サーバーから読んだ値を入れている間は送り返さない。
    @ObservationIgnored private var applying = false
    /// 最後に同期したときの内容。
    @ObservationIgnored private var base: [String: JSONValue]

    init() {
        let d = UserDefaults.standard
        base = Self.read("syncBase") ?? [:]
        if let v: [String: JSONValue] = Self.read("syncedSettings") {
            synced = SettingsSync.settings(v)
        } else {
            // 以前の版は項目ごとに保存していた
            var s = ClientSettings()
            s.pinnedChannelIDs = Self.read("pinned_channel_ids") ?? []
            s.mylist = Self.read("mylist") ?? []
            s.history = Self.read("watched_history") ?? []
            s.mutedKeywords = (Self.read("muted_comment_keywords") as [String]? ?? []).map { MutedKeyword(pattern: $0) }
            s.mutedUserIDs = Self.read("muted_niconico_user_ids") ?? []
            synced = s
        }
        var l = LocalSettings()
        if let stored: JSONValue = Self.read("localSettings"), let defaults = try? JSONValue(encoding: l) {
            l = (try? Self.overlay(stored, on: defaults).decoded()) ?? l
        } else {
            func quality(_ key: String) -> VideoQuality? { d.string(forKey: key).flatMap(VideoQuality.init) }
            l.wifi.live = quality("liveQualityWiFi") ?? l.wifi.live
            l.wifi.video = quality("videoQualityWiFi") ?? l.wifi.video
            l.cellular.live = quality("liveQualityCellular") ?? l.cellular.live
            l.cellular.video = quality("videoQualityCellular") ?? l.cellular.video
            l.showsCaptions = d.bool(forKey: "showsCaptions")
        }
        local = l
        ClockStyle.shared.uses28Hour = synced.uses28HourClock
    }

    private static func read<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func store<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// 保存した値を既定値に重ねる (版を上げて項目が増えても、保存した設定を失わない)。
    private static func overlay(_ stored: JSONValue, on defaults: JSONValue) -> JSONValue {
        guard case .object(let s) = stored, case .object(var out) = defaults else { return stored }
        for (k, v) in s { out[k] = out[k].map { overlay(v, on: $0) } ?? v }
        return .object(out)
    }

    /// いまの回線で使う再生の設定。
    var stream: StreamProfile { NetworkMonitor.shared.isExpensive ? local.cellular : local.wifi }

    // MARK: マイリスト・視聴履歴・ピン留め

    func isInMyList(_ kind: MyListItem.Kind, _ id: Int) -> Bool { synced.mylist.contains { $0.type == kind && $0.id == id } }

    func toggleMyList(_ kind: MyListItem.Kind, _ id: Int) {
        if isInMyList(kind, id) { synced.mylist.removeAll { $0.type == kind && $0.id == id } }
        else { synced.mylist.append(MyListItem(type: kind, id: id)) }
    }

    func position(for id: Int) -> Double? { synced.history.first { $0.videoID == id }?.lastPlaybackPosition }

    /// 新しく見た順の視聴履歴。
    var recentHistory: [HistoryItem] { synced.history.sorted { $0.updatedAt > $1.updatedAt } }

    func recordPlayback(_ id: Int, position: Double) {
        let now = Date.now.timeIntervalSince1970
        var h = synced.history
        if let i = h.firstIndex(where: { $0.videoID == id }) {
            h[i].lastPlaybackPosition = position
            h[i].updatedAt = now
        } else {
            h.append(HistoryItem(videoID: id, lastPlaybackPosition: position, createdAt: now, updatedAt: now))
        }
        synced.history = Self.trimmed(h, to: synced.historyMaxCount)
    }

    static func trimmed(_ h: [HistoryItem], to count: Int) -> [HistoryItem] {
        h.count <= count ? h : Array(h.sorted { $0.updatedAt > $1.updatedAt }.prefix(count))
    }

    func togglePin(_ id: String) {
        if synced.pinnedChannelIDs.contains(id) { synced.pinnedChannelIDs.removeAll { $0 == id } }
        else { synced.pinnedChannelIDs.append(id) }
    }

    // MARK: サーバーとの同期

    enum SyncSource { case server, device }

    /// ログインしていて、同期を始めておらず、サーバーと端末の内容が違うとき true。
    func differsFromServer() async -> Bool {
        guard let client, let server = try? await client.clientSettings() else { return false }
        return SettingsSync.settings(server) != synced
    }

    /// 同期を始める。どちらの内容にそろえるかを選ぶ。
    func startSync(from source: SyncSource) async throws {
        guard let client else { return }
        let server = try await client.clientSettings()
        switch source {
        case .server:
            apply(server)
        case .device:
            // base を空にすると、この端末の値がすべて優先される
            base = [:]
            try await push(to: client, server: server)
        }
        local.syncs = true
    }

    func attach(_ client: APIClient?) {
        self.client = client
        if client == nil { local.syncs = false; pushTask?.cancel() }
    }

    /// サーバーの変更を取り込み、この端末だけの変更があれば送る。
    func pull(from client: APIClient) async {
        self.client = client
        guard local.syncs, let server = try? await client.clientSettings() else { return }
        let merged = SettingsSync.merge(base: base, local: SettingsSync.dictionary(synced), server: server)
        if SettingsSync.settings(merged) == SettingsSync.settings(server) { apply(server) }
        else { try? await push(to: client, server: server) }
    }

    private func apply(_ server: [String: JSONValue]) {
        applying = true
        synced = SettingsSync.settings(server)
        applying = false
        // サーバーの値のうち読めないものは既定値になる。その既定値を基準にして、変更したと見なさないようにする
        base = SettingsSync.dictionary(synced)
        Self.store(base, "syncBase")
    }

    private func schedulePush() {
        guard local.syncs, let client, client.token != nil else { return }
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            try? await self.push(to: client, server: nil)
        }
    }

    private func push(to client: APIClient, server: [String: JSONValue]?) async throws {
        let current: [String: JSONValue] = if let server { server } else { try await client.clientSettings() }
        let sent = SettingsSync.dictionary(synced)
        var merged = SettingsSync.merge(base: base, local: sent, server: current)
        // サーバーは、保存済みのものより古い時刻の設定を受け付けない
        merged["last_synced_at"] = .number(max(Date.now.timeIntervalSince1970, (current["last_synced_at"]?.number ?? 0) + 0.001))
        try await client.putClientSettings(merged)
        if SettingsSync.dictionary(synced) == sent {
            apply(merged)
        } else {
            // 送っている間に端末で変えた項目は、次の送信に回す
            base = sent
            Self.store(base, "syncBase")
            schedulePush()
        }
    }

    // MARK: 書き出し・読み込み・初期化

    func export() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(SettingsSync.dictionary(synced))
    }

    /// WebUI で書き出したファイルも読める。
    func importSettings(_ data: Data) throws {
        synced = SettingsSync.settings(try JSONDecoder().decode([String: JSONValue].self, from: data))
    }

    func reset() {
        synced = ClientSettings()
        let syncs = local.syncs
        local = LocalSettings()
        local.syncs = syncs
    }
}

/// データ放送に渡す地域。値は本家と同じ「都道府県番号-0b地域符号」。
nonisolated enum DataBroadcastingArea {
    static let unset = "255-0b0"
    static let all: [(name: String, value: String)] = [
        ("未設定", "255-0b0"),
        ("西北海道", "2-0b000101101011"),
        ("東北海道", "1-0b000101101011"),
        ("青森県", "3-0b010001100111"),
        ("岩手県", "4-0b010111010100"),
        ("宮城県", "5-0b011101011000"),
        ("秋田県", "6-0b101011000110"),
        ("山形県", "7-0b111001001100"),
        ("福島県", "8-0b000110101110"),
        ("茨城県", "9-0b110001101001"),
        ("栃木県", "10-0b111000111000"),
        ("群馬県", "11-0b100110001011"),
        ("埼玉県", "12-0b011001001011"),
        ("千葉県", "13-0b000111000111"),
        ("東京都 (島部を除く)", "14-0b101010101100"),
        ("東京都島部 (伊豆・小笠原諸島)", "49-0b101010101100"),
        ("神奈川県", "15-0b010101101100"),
        ("新潟県", "16-0b010011001110"),
        ("富山県", "17-0b010100111001"),
        ("石川県", "18-0b011010100110"),
        ("福井県", "19-0b100100101101"),
        ("山梨県", "20-0b110101001010"),
        ("長野県", "21-0b100111010010"),
        ("岐阜県", "22-0b101001100101"),
        ("静岡県", "23-0b101001011010"),
        ("愛知県", "24-0b100101100110"),
        ("三重県", "25-0b001011011100"),
        ("滋賀県", "26-0b110011100100"),
        ("京都府", "27-0b010110011010"),
        ("大阪府", "28-0b110010110010"),
        ("兵庫県", "29-0b011001110100"),
        ("奈良県", "30-0b101010010011"),
        ("和歌山県", "31-0b001110010110"),
        ("鳥取県", "32-0b110100100011"),
        ("島根県", "33-0b001100011011"),
        ("岡山県", "34-0b001010110101"),
        ("広島県", "35-0b101100110001"),
        ("山口県", "36-0b101110011000"),
        ("徳島県", "37-0b111001100010"),
        ("香川県", "38-0b100110110100"),
        ("愛媛県", "39-0b000110011101"),
        ("高知県", "40-0b001011100011"),
        ("福岡県", "41-0b011000101101"),
        ("佐賀県", "42-0b100101011001"),
        ("長崎県", "43-0b101000101011"),
        ("熊本県", "44-0b100010100111"),
        ("大分県", "45-0b110010001101"),
        ("宮崎県", "46-0b110100011100"),
        ("鹿児島県 (南西諸島を除く)", "47-0b110101000101"),
        ("鹿児島県島部 (南西諸島の鹿児島県域)", "50-0b110101000101"),
        ("沖縄県", "48-0b001101110010"),
    ]

    /// web-bml の NVRAM に入れる値 (Base64 にした生のバイト列)。
    static func receiverInfo(zipCode: String, prefecture: String) -> [String: String] {
        var out: [String: String] = [:]
        let digits = zipCode.filter(\.isNumber)
        if digits.count == 7 { out["zipcode"] = Data(digits.utf8).base64EncodedString() }
        let parts = prefecture.components(separatedBy: "-0b")
        if prefecture != unset, parts.count == 2, let n = UInt8(parts[0]), let region = UInt16(parts[1], radix: 2) {
            out["prefecture"] = Data([n]).base64EncodedString()
            out["regioncode"] = Data([UInt8(region >> 8), UInt8(region & 0xFF)]).base64EncodedString()
        }
        return out
    }
}

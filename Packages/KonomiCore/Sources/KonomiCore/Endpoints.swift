import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// サーバーの各 API。パスは本家 server/app/routers の定義どおり。

public extension APIClient {
    // MARK: サーバー・アカウント

    func version() async throws -> VersionInformation { try await get("/version") }

    func login(username: String, password: String) async throws -> UserAccessToken {
        func enc(_ s: String) -> String {
            s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
        }
        let body = Data("username=\(enc(username))&password=\(enc(password))".utf8)
        return try decode(try await send(request("POST", "/users/token", body: body,
                                                  contentType: "application/x-www-form-urlencoded")))
    }

    func me() async throws -> User { try await get("/users/me") }

    func createUser(username: String, password: String) async throws -> User {
        try decode(try await json("POST", "/users", ["username": username, "password": password]))
    }

    func updateMe(username: String? = nil, password: String? = nil) async throws {
        var body: [String: String] = [:]
        if let username { body["username"] = username }
        if let password { body["password"] = password }
        try await json("PUT", "/users/me", body)
    }

    func uploadIcon(_ jpeg: Data) async throws {
        let m = Self.multipart(fields: [:], files: [("image", "icon.jpg", "image/jpeg", jpeg)])
        try await send(request("PUT", "/users/me/icon", body: m.body, contentType: m.contentType))
    }

    func deleteMe() async throws { try await call("DELETE", "/users/me") }

    func users() async throws -> [User] { try await get("/users") }

    func setAdmin(_ username: String, _ isAdmin: Bool) async throws {
        try await json("PUT", "/users/\(username)", ["is_admin": isAdmin])
    }

    func deleteUser(_ username: String) async throws { try await call("DELETE", "/users/\(username)") }

    func iconURL(for username: String? = nil) -> URL {
        url(username.map { "/users/\($0)/icon" } ?? "/users/me/icon")
    }

    func clientSettings() async throws -> [String: JSONValue] { try await get("/settings/client") }

    func putClientSettings(_ settings: [String: JSONValue]) async throws { try await json("PUT", "/settings/client", settings) }

    func serverSettings() async throws -> JSONValue { try await get("/settings/server") }

    func putServerSettings(_ settings: JSONValue) async throws { try await json("PUT", "/settings/server", settings) }

    /// Twitter と Bluesky のアカウントを組にする (両方へ同時に投稿できる)。
    func linkAccounts(twitterID: Int, blueskyID: Int) async throws {
        try await json("POST", "/users/me/account-links", ["twitter_account_id": twitterID, "bluesky_account_id": blueskyID])
    }

    func unlinkAccounts(_ linkID: Int) async throws { try await call("DELETE", "/users/me/account-links/\(linkID)") }

    // MARK: テレビ

    func channels() async throws -> LiveChannels { try await get("/channels") }

    func channel(_ id: String) async throws -> LiveChannel { try await get("/channels/\(id)") }

    func logoURL(_ channelID: String) -> URL { url("/channels/\(channelID)/logo") }

    func jikkyo(channelID: String) async throws -> JikkyoWebSocketInfo { try await get("/channels/\(channelID)/jikkyo") }

    func searchPrograms(_ condition: ProgramSearchCondition) async throws -> Programs {
        try decode(try await json("POST", "/programs/search", condition))
    }

    func timetable(start: Date, end: Date, type: ChannelType?, pinnedChannelIDs: [String] = []) async throws -> TimeTable {
        try await get("/programs/timetable", query: [
            "start_time": ServerDate.format(start), "end_time": ServerDate.format(end),
            "channel_type": type?.rawValue,
            "pinned_channel_ids": pinnedChannelIDs.isEmpty ? nil : pinnedChannelIDs.joined(separator: ","),
        ])
    }

    func toruRanking(channelType: ChannelType? = nil, genre: String? = nil, page: Int = 1) async throws -> Programs {
        try await get("/programs/toru-ranking", query: ["channel_type": channelType?.rawValue, "genre": genre, "page": String(page)])
    }

    func toruCounts() async throws -> [String: ToruCount] { try await get("/programs/toru-counts") }

    /// ライブストリーム (MPEG-TS) の URL。
    func liveStreamURL(displayChannelID: String, quality: String) -> URL {
        url("/streams/live/\(displayChannelID)/\(quality)/mpegts")
    }

    func liveEventsURL(displayChannelID: String, quality: String) -> URL {
        url("/streams/live/\(displayChannelID)/\(quality)/events")
    }

    func psiArchiveURL(displayChannelID: String, quality: String) -> URL {
        url("/streams/live/\(displayChannelID)/\(quality)/psi-archived-data")
    }

    // MARK: ビデオ

    func videos(order: VideoOrder = .desc, page: Int = 1) async throws -> RecordedPrograms {
        try await get("/videos", query: ["order": order.rawValue, "page": String(page)])
    }

    func videos(ids: [Int]) async throws -> RecordedPrograms {
        guard !ids.isEmpty else { return RecordedPrograms(total: 0, recordedPrograms: []) }
        return try await get("/videos", items: [URLQueryItem(name: "order", value: "ids")]
            + ids.map { URLQueryItem(name: "ids", value: String($0)) })
    }

    func searchVideos(_ query: String, order: VideoOrder = .desc, page: Int = 1) async throws -> RecordedPrograms {
        try await get("/videos/search", query: ["query": query, "order": order.rawValue, "page": String(page)])
    }

    func video(_ id: Int) async throws -> RecordedProgram { try await get("/videos/\(id)") }

    func deleteVideo(_ id: Int) async throws { try await call("DELETE", "/videos/\(id)") }

    func reanalyzeVideo(_ id: Int) async throws { try await call("POST", "/videos/\(id)/reanalyze") }

    func regenerateThumbnail(_ id: Int) async throws { try await call("POST", "/videos/\(id)/thumbnail/regenerate") }

    /// キャプチャを録画番組のサムネイルにする。
    func setThumbnail(_ videoID: Int, captureID: Int) async throws {
        try await json("PUT", "/videos/\(videoID)/thumbnail", ["capture_id": captureID])
    }

    func videoJikkyo(_ id: Int) async throws -> JikkyoComments { try await get("/videos/\(id)/jikkyo") }

    func thumbnailURL(_ videoID: Int) -> URL { url("/videos/\(videoID)/thumbnail") }

    func tiledThumbnailURL(_ videoID: Int) -> URL { url("/videos/\(videoID)/thumbnail/tiled") }

    func downloadURL(_ videoID: Int) -> URL { url("/videos/\(videoID)/download") }

    /// 録画番組の HLS。`master` には主音声と副音声の両方が入る。
    /// 副音声を別に読む master ではなく、両方の音声が入ったほうを使う。libVLC は master だと映像が出るまで 10 秒ほどかかる。
    func videoPlaylistURL(_ videoID: Int, quality: String, sessionID: String) -> URL {
        url("/streams/video/\(videoID)/\(quality)/playlist", query: ["session_id": sessionID])
    }

    func keepVideoStreamAlive(_ videoID: Int, quality: String, sessionID: String) async throws {
        try await call("PUT", "/streams/video/\(videoID)/\(quality)/keep-alive", query: ["session_id": sessionID])
    }

    func offlineStreamURL(_ videoID: Int, quality: String) -> URL {
        url("/streams/video/\(videoID)/\(quality)/offline-stream")
    }

    /// `query` を渡すとタイトルで探す。
    func seriesList(query: String = "", ascending: Bool = false, page: Int = 1) async throws -> SeriesList {
        try await get(query.isEmpty ? "/series" : "/series/search", query: [
            "query": query.isEmpty ? nil : query, "order": ascending ? "asc" : "desc", "page": String(page),
        ])
    }

    func series(_ id: Int) async throws -> Series { try await get("/series/\(id)") }

    // MARK: 録画予約

    func reservations() async throws -> Reservations { try await get("/recording/reservations") }

    func reservation(_ id: Int) async throws -> Reservation { try await get("/recording/reservations/\(id)") }

    func addReservation(programID: String, settings: RecordSettings) async throws {
        struct Body: Encodable {
            let program_id: String
            let record_settings: RecordSettings
        }
        try await json("POST", "/recording/reservations", Body(program_id: programID, record_settings: settings))
    }

    func updateReservation(_ id: Int, settings: RecordSettings) async throws -> Reservation {
        try decode(try await json("PUT", "/recording/reservations/\(id)", ["record_settings": settings]))
    }

    func deleteReservation(_ id: Int) async throws { try await call("DELETE", "/recording/reservations/\(id)") }

    func reservationConditions() async throws -> ReservationConditions { try await get("/recording/conditions") }

    func addReservationCondition(_ c: ProgramSearchCondition, settings: RecordSettings) async throws {
        struct Body: Encodable {
            let program_search_condition: ProgramSearchCondition
            let record_settings: RecordSettings
        }
        try await json("POST", "/recording/conditions", Body(program_search_condition: c, record_settings: settings))
    }

    func updateReservationCondition(_ id: Int, _ c: ProgramSearchCondition, settings: RecordSettings) async throws {
        struct Body: Encodable {
            let program_search_condition: ProgramSearchCondition
            let record_settings: RecordSettings
        }
        try await json("PUT", "/recording/conditions/\(id)", Body(program_search_condition: c, record_settings: settings))
    }

    func deleteReservationCondition(_ id: Int) async throws { try await call("DELETE", "/recording/conditions/\(id)") }

    func recordSettingsPresets() async throws -> RecordSettingsPresets { try await get("/recording/presets") }

    /// EDCB の既定のプリセット。読めなければアプリの既定値。
    func defaultRecordSettings() async -> RecordSettings {
        (try? await recordSettingsPresets().presets.first { $0.id == 0 })?.recordSettings ?? RecordSettings()
    }

    // MARK: キャプチャ

    /// `date` (yyyy-MM-dd) を渡すと、その日のキャプチャだけを読む。
    func captures(_ q: CaptureQuery, cursor: String? = nil, date: String? = nil, limit: Int = 100) async throws -> Captures {
        var items = q.items + [URLQueryItem(name: "order", value: q.order.rawValue), URLQueryItem(name: "limit", value: String(limit))]
        if let cursor { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let date { items.append(URLQueryItem(name: "date", value: date)) }
        return try await get("/captures", items: items)
    }

    func captureSections(_ q: CaptureQuery) async throws -> CaptureSections {
        try await get("/captures/sections", items: q.items
            + [URLQueryItem(name: "axis", value: q.order.usesBroadcastDate ? "BroadcastAt" : "CapturedAt")])
    }

    func captureChannels() async throws -> [CaptureChannel] { try await get("/captures/channels") }

    func capture(_ id: Int) async throws -> CaptureDetail { try await get("/captures/\(id)") }

    func capturePrograms(cursor: String? = nil, limit: Int = 60, query: String = "", hasRecording: Bool? = nil,
                         ascending: Bool = false) async throws -> CapturePrograms {
        try await get("/captures/programs", query: [
            "cursor": cursor, "limit": String(limit), "query": query.isEmpty ? nil : query,
            "has_recorded_program": hasRecording.map(String.init), "order": ascending ? "BroadcastAtAsc" : "BroadcastAtDesc",
        ])
    }

    func captureProgram(_ id: Int) async throws -> CaptureProgram { try await get("/captures/programs/\(id)") }

    func captureTags() async throws -> [CaptureTag] { try await get("/captures/tags") }

    func createCaptureTag(_ name: String) async throws -> CaptureTag {
        try decode(try await json("POST", "/captures/tags", ["name": name]))
    }

    func renameCaptureTag(_ id: Int, _ name: String) async throws { try await json("PUT", "/captures/tags/\(id)", ["name": name]) }

    func deleteCaptureTag(_ id: Int) async throws { try await call("DELETE", "/captures/tags/\(id)") }

    func setFavorite(_ ids: [Int], _ favorite: Bool) async throws {
        try await json(favorite ? "POST" : "DELETE", "/captures/favorites", ["capture_ids": ids])
    }

    func setTag(_ tagID: Int, on ids: [Int], _ add: Bool) async throws {
        try await json(add ? "POST" : "DELETE", "/captures/tags/\(tagID)/items", ["capture_ids": ids])
    }

    @discardableResult
    func deleteCaptures(_ ids: [Int]) async throws -> CaptureDeleteResult {
        try decode(try await json("DELETE", "/captures", ["capture_ids": ids]))
    }

    func captureImageURL(_ c: Capture) -> URL { url("/captures/\(c.id)/image", query: ["hash": c.fileHash]) }

    func uploadCapture(_ image: Data, filename: String, mime: String = "image/jpeg", modifiedAt: Date? = nil) async throws {
        let m = Self.multipart(fields: modifiedAt.map { ["file_modified_at": String($0.timeIntervalSince1970 * 1000)] } ?? [:],
                               files: [("image", filename, mime, image)])
        try await send(request("POST", "/captures", body: m.body, contentType: m.contentType))
    }

    // MARK: 連携

    /// ニコニコの認証画面の URL。連携後は `origin` + `/settings/jikkyo` に戻る (アプリでは独自スキームを渡す)。
    func niconicoAuthURL(origin: String) async throws -> URL {
        struct R: Decodable { let authorization_url: String }
        var req = request("GET", "/niconico/auth")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        let r: R = try decode(try await send(req))
        guard let u = URL(string: r.authorization_url) else { throw APIError.invalidServerURL }
        return u
    }

    func niconicoLogout() async throws { try await call("DELETE", "/niconico/logout") }

    func twitterLogout(_ screenName: String) async throws { try await call("DELETE", "/twitter/accounts/\(screenName)") }

    func twitterCookieLogin(cookiesTXT: String) async throws {
        try await json("POST", "/twitter/auth", ["cookies_txt": cookiesTXT])
    }

    func blueskyLogin(handle: String, appPassword: String) async throws {
        try await json("POST", "/bluesky/auth", ["handle": handle, "app_password": appPassword])
    }

    func blueskyLogout(_ handle: String) async throws { try await call("DELETE", "/bluesky/accounts/\(handle)") }

    func searchTweets(screenName: String, query: String, cursor: TimelineCursor? = nil) async throws -> TimelineTweetsResult {
        try await get("/twitter/accounts/\(screenName)/search", query: [
            "query": query, "search_type": "Latest", "cursor_id": cursor?.id, "cursor_type": cursor?.type,
        ])
    }

    func timeline(screenName: String, cursor: TimelineCursor? = nil) async throws -> TimelineTweetsResult {
        try await get("/twitter/accounts/\(screenName)/timeline", query: ["cursor_id": cursor?.id, "cursor_type": cursor?.type])
    }

    func blueskySearch(handle: String, query: String, cursor: TimelineCursor? = nil) async throws -> TimelineTweetsResult {
        try await get("/bluesky/accounts/\(handle)/search", query: ["query": query, "cursor_id": cursor?.id])
    }

    func blueskyTimeline(handle: String, cursor: TimelineCursor? = nil) async throws -> TimelineTweetsResult {
        try await get("/bluesky/accounts/\(handle)/timeline", query: ["cursor_id": cursor?.id])
    }

    /// サーバー側の Twitter のブラウザーを、パネルを開いている間だけ動かし続ける (10 秒ごとに呼ぶ)。
    func twitterKeepAlive(_ screenName: String) async throws {
        try await call("POST", "/twitter/accounts/\(screenName)/keep-alive")
    }

    func setTwitterAction(_ action: String, on tweetID: String, screenName: String, _ on: Bool) async throws -> SocialActionResult {
        try decode(try await send(request(on ? "PUT" : "DELETE", "/twitter/accounts/\(screenName)/tweets/\(tweetID)/\(action)")))
    }

    func setBlueskyAction(_ action: String, on postID: String, handle: String, _ on: Bool) async throws -> SocialActionResult {
        var r = request(on ? "PUT" : "DELETE", "/bluesky")
        r.url = url(segments: ["bluesky", "accounts", handle, "posts", postID, action])
        return try decode(try await send(r))
    }

    /// Twitter の動画は直接再生できないので、サーバーに中継してもらう。
    func twitterVideoURL(_ original: String) -> URL { url("/twitter/video-proxy", query: ["url": original]) }

    func postTweet(screenName: String, text: String, images: [Data], replyTo: String? = nil) async throws -> PostTweetResult {
        var fields = ["tweet": text]
        if let replyTo { fields["in_reply_to_status_id"] = replyTo }
        let m = Self.multipart(fields: fields,
                               files: images.enumerated().map { ("images", "capture\($0.offset).jpg", "image/jpeg", $0.element) })
        return try decode(try await send(request("POST", "/twitter/accounts/\(screenName)/tweets", body: m.body,
                                                  contentType: m.contentType)))
    }

    func postBluesky(handle: String, text: String, images: [Data], replyTo: ReplyThread.State? = nil) async throws -> PostTweetResult {
        var fields = ["post": text]
        if let r = replyTo {
            fields["reply_root_uri"] = r.rootURI
            fields["reply_root_cid"] = r.rootCID
            fields["reply_parent_uri"] = r.parentURI
            fields["reply_parent_cid"] = r.parentCID
        }
        let m = Self.multipart(fields: fields,
                               files: images.enumerated().map { ("images", "capture\($0.offset).jpg", "image/jpeg", $0.element) })
        return try decode(try await send(request("POST", "/bluesky/accounts/\(handle)/posts", body: m.body,
                                                  contentType: m.contentType)))
    }

    // MARK: メンテナンス

    func updateDatabase() async throws { try await call("POST", "/maintenance/update-database") }

    func runMaintenance(_ task: MaintenanceTask) async throws { try await call("POST", "/maintenance/\(task.rawValue)/run") }

    func maintenanceStatus(_ task: MaintenanceTask) async throws -> MaintenanceTaskStatus {
        try await get("/maintenance/\(task.rawValue)/status")
    }

    func restartServer() async throws { try await call("POST", "/maintenance/restart") }

    func shutdownServer() async throws { try await call("POST", "/maintenance/shutdown") }
}

/// タイムラインや検索の続きの位置。
public struct TimelineCursor: Sendable, Hashable {
    public var id: String
    /// Top / Bottom / Gap / ShowMore
    public var type: String

    public init(id: String, type: String) {
        self.id = id
        self.type = type
    }

    public init(_ c: TimelineTweetsResult.LoadMoreCursor) {
        id = c.cursorID
        type = c.cursorType == "Older" ? "Bottom" : c.cursorType
    }
}

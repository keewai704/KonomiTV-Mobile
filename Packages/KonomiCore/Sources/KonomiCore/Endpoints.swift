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

    func clientSettings() async throws -> Data { try await send(request("GET", "/settings/client")) }

    func putClientSettings(_ json: Data) async throws { try await send(request("PUT", "/settings/client", body: json)) }

    func serverSettings() async throws -> Data { try await send(request("GET", "/settings/server")) }

    func putServerSettings(_ json: Data) async throws { try await send(request("PUT", "/settings/server", body: json)) }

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
        var c = URLComponents(url: url("/videos"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "order", value: "ids")] + ids.map { URLQueryItem(name: "ids", value: String($0)) }
        var r = request("GET", "/videos")
        r.url = c.url
        return try decode(try await send(r))
    }

    func searchVideos(_ query: String, order: VideoOrder = .desc, page: Int = 1) async throws -> RecordedPrograms {
        try await get("/videos/search", query: ["query": query, "order": order.rawValue, "page": String(page)])
    }

    func video(_ id: Int) async throws -> RecordedProgram { try await get("/videos/\(id)") }

    func deleteVideo(_ id: Int) async throws { try await call("DELETE", "/videos/\(id)") }

    func reanalyzeVideo(_ id: Int) async throws { try await call("POST", "/videos/\(id)/reanalyze") }

    func regenerateThumbnail(_ id: Int) async throws { try await call("POST", "/videos/\(id)/thumbnail/regenerate") }

    func videoJikkyo(_ id: Int) async throws -> JikkyoComments { try await get("/videos/\(id)/jikkyo") }

    func thumbnailURL(_ videoID: Int) -> URL { url("/videos/\(videoID)/thumbnail") }

    func tiledThumbnailURL(_ videoID: Int) -> URL { url("/videos/\(videoID)/thumbnail/tiled") }

    func downloadURL(_ videoID: Int) -> URL { url("/videos/\(videoID)/download") }

    func videoPlaylistURL(_ videoID: Int, quality: String, sessionID: String) -> URL {
        url("/streams/video/\(videoID)/\(quality)/playlist", query: ["session_id": sessionID])
    }

    func keepVideoStreamAlive(_ videoID: Int, quality: String, sessionID: String) async throws {
        try await call("PUT", "/streams/video/\(videoID)/\(quality)/keep-alive", query: ["session_id": sessionID])
    }

    func offlineStreamURL(_ videoID: Int, quality: String) -> URL {
        url("/streams/video/\(videoID)/\(quality)/offline-stream")
    }

    func series(page: Int = 1) async throws -> SeriesList { try await get("/series", query: ["page": String(page)]) }

    func searchSeries(_ query: String) async throws -> SeriesList { try await get("/series/search", query: ["query": query]) }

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

    // MARK: キャプチャ

    func captures(favoritesOnly: Bool = false, cursor: String? = nil, limit: Int = 60, tagID: Int? = nil,
                  programID: Int? = nil, query: String? = nil) async throws -> Captures {
        try await get("/captures", query: [
            "cursor": cursor, "limit": String(limit), "order": "CapturedAtDesc",
            "is_favorite": favoritesOnly ? "true" : nil,
            "tag_ids": tagID.map(String.init),
            "capture_program_id": programID.map(String.init),
            "query": (query?.isEmpty ?? true) ? nil : query,
        ])
    }

    func capturePrograms(cursor: String? = nil, limit: Int = 30) async throws -> CapturePrograms {
        try await get("/captures/programs", query: ["cursor": cursor, "limit": String(limit)])
    }

    func captureTags() async throws -> [CaptureTag] { try await get("/captures/tags") }

    func createCaptureTag(_ name: String) async throws -> CaptureTag {
        try decode(try await json("POST", "/captures/tags", ["name": name]))
    }

    func deleteCaptureTag(_ id: Int) async throws { try await call("DELETE", "/captures/tags/\(id)") }

    func setFavorite(_ ids: [Int], _ favorite: Bool) async throws {
        try await json(favorite ? "POST" : "DELETE", "/captures/favorites", ["capture_ids": ids])
    }

    func setTag(_ tagID: Int, on ids: [Int], _ add: Bool) async throws {
        try await json(add ? "POST" : "DELETE", "/captures/tags/\(tagID)/items", ["capture_ids": ids])
    }

    func deleteCaptures(_ ids: [Int]) async throws { try await json("DELETE", "/captures", ["capture_ids": ids]) }

    func captureImageURL(_ c: Capture) -> URL { url("/captures/\(c.id)/image", query: ["hash": c.fileHash]) }

    func uploadCapture(_ jpeg: Data, filename: String) async throws {
        let m = Self.multipart(fields: [:], files: [("image", filename, "image/jpeg", jpeg)])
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

    func searchTweets(screenName: String, query: String) async throws -> TimelineTweetsResult {
        try await get("/twitter/accounts/\(screenName)/search", query: ["query": query, "search_type": "Latest"])
    }

    func timeline(screenName: String) async throws -> TimelineTweetsResult {
        try await get("/twitter/accounts/\(screenName)/timeline")
    }

    func blueskySearch(handle: String, query: String) async throws -> TimelineTweetsResult {
        try await get("/bluesky/accounts/\(handle)/search", query: ["query": query])
    }

    func blueskyTimeline(handle: String) async throws -> TimelineTweetsResult {
        try await get("/bluesky/accounts/\(handle)/timeline")
    }

    func postTweet(screenName: String, text: String, images: [Data]) async throws -> PostTweetResult {
        let m = Self.multipart(fields: ["tweet": text],
                               files: images.enumerated().map { ("images", "capture\($0.offset).jpg", "image/jpeg", $0.element) })
        return try decode(try await send(request("POST", "/twitter/accounts/\(screenName)/tweets", body: m.body,
                                                  contentType: m.contentType)))
    }

    func postBluesky(handle: String, text: String, images: [Data]) async throws -> PostTweetResult {
        let m = Self.multipart(fields: ["post": text],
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

    func logURL(_ type: String) -> URL { url("/maintenance/logs/\(type)") }
}

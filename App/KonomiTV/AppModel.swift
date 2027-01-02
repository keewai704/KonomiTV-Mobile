import Foundation
import KonomiCore
import Observation
import SwiftUI

/// 接続先サーバー・ログイン状態・サーバーの情報をまとめて持つ。
@Observable
final class AppModel {
    enum Phase: Equatable { case setup, connecting, ready }

    private(set) var phase: Phase = .setup
    private(set) var client: APIClient?
    private(set) var version: VersionInformation?
    private(set) var user: User?
    var connectionError: String?
    /// 全画面で再生中の番組。
    var playing: PlaybackItem? {
        didSet { if playing?.id != oldValue?.id { playerMinimized = false } }
    }
    /// ピクチャ・イン・ピクチャの間はプレーヤーを隠し、アプリのほかの画面を使えるようにする。
    var playerMinimized = false
    /// アカウントと設定のシート。
    var showsAccount = false
    let settings = AppSettings()
    /// 画面の下に短く出す知らせ。
    private(set) var toast: String?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    /// 録画番組を削除したときに増やし、一覧を読み直させる。
    var libraryVersion = 0
    /// 次に開く録画番組の再生を始める位置 (キャプチャの場面から再生するとき)。
    @ObservationIgnored private var startPosition: Double?

    private static let serverKey = "serverURL"

    init() {
        if let s = UserDefaults.standard.string(forKey: Self.serverKey), let url = URL(string: s) {
            client = APIClient(baseURL: url, token: KeychainStore.token(for: s))
            phase = .connecting
            Task { await refresh() }
        }
    }

    var serverURL: URL? { client?.baseURL }
    var isLoggedIn: Bool { user != nil }
    var isAdmin: Bool { user?.isAdmin ?? false }
    var isEDCB: Bool { version?.isEDCB ?? false }
    /// 新しい版のサーバーが出ていれば、その版。
    var serverUpdate: String? {
        version.flatMap { v in v.latestVersion.flatMap { v.version.contains("-dev") || v.isAtLeast($0) ? nil : $0 } }
    }

    func show(_ message: String) {
        withAnimation { toast = message }
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { withAnimation { toast = nil } }
        }
    }

    /// 録画番組を `position` 秒の場面から再生する。
    func play(_ video: RecordedProgram, at position: Double) {
        startPosition = max(position, 0)
        playing = .video(video)
    }

    func takeStartPosition() -> Double? {
        defer { startPosition = nil }
        return startPosition
    }

    /// 入力された URL のサーバーにつなぎ、版を確かめてから保存する。
    func connect(to input: String) async throws {
        guard let url = APIClient.normalizedServerURL(input) else { throw APIError.invalidServerURL }
        let c = APIClient(baseURL: url, token: KeychainStore.token(for: url.absoluteString))
        version = try await c.version()
        client = c
        UserDefaults.standard.set(url.absoluteString, forKey: Self.serverKey)
        user = try? await c.me()
        if user != nil { await settings.pull(from: c) }
        connectionError = nil
        phase = .ready
    }

    /// 起動時や復帰時にサーバーの状態を読み直す。
    func refresh() async {
        guard let client else { phase = .setup; return }
        do {
            version = try await client.version()
            connectionError = nil
        } catch {
            connectionError = error.localizedDescription
        }
        do {
            user = try await client.me()
            await settings.pull(from: client)
        } catch APIError.unauthorized {
            user = nil
        } catch {}
        phase = .ready
    }

    func login(username: String, password: String) async throws {
        guard var c = client else { return }
        let t = try await c.login(username: username, password: password)
        c.token = t.accessToken
        KeychainStore.setToken(t.accessToken, for: c.baseURL.absoluteString)
        client = c
        user = try await c.me()
        await settings.pull(from: c)
    }

    func register(username: String, password: String) async throws {
        guard let c = client else { return }
        _ = try await c.createUser(username: username, password: password)
        try await login(username: username, password: password)
    }

    func logout() {
        guard var c = client else { return }
        KeychainStore.setToken(nil, for: c.baseURL.absoluteString)
        c.token = nil
        client = c
        user = nil
        settings.attach(nil)
    }

    func reloadUser() async {
        guard let client else { return }
        user = try? await client.me()
    }

    /// 接続先を忘れて最初の画面に戻る。
    func forgetServer() {
        logout()
        UserDefaults.standard.removeObject(forKey: Self.serverKey)
        client = nil
        version = nil
        phase = .setup
    }
}

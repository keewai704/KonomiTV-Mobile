import Foundation
import KonomiCore
import Observation
import UIKit

/// 保存した録画番組。セグメントと HLS プレイリストを番組ごとのフォルダーに置く。
nonisolated struct OfflineItem: Codable, Identifiable, Hashable, Sendable {
    enum State: String, Codable, Sendable { case waiting, downloading, done, failed }

    var program: RecordedProgram
    var quality: String
    var state: State
    var progress: Double
    var bytes: Int
    var error: String?
    var id: Int { program.id }

    /// 画質の API のパスを表示用に直す (`1080p-hevc-24fps` → 1080p HEVC 24fps)。
    var qualityLabel: String {
        let base = VideoQuality.encoded.first { quality == $0.rawValue || quality.hasPrefix($0.rawValue + "-") }
        return [base?.label ?? quality, quality.contains("-hevc") ? "HEVC" : nil, quality.hasSuffix("-24fps") ? "24fps" : nil]
            .compactMap { $0 }.joined(separator: " ")
    }
}

@Observable
final class OfflineVideoStore {
    static let shared = OfflineVideoStore()

    private(set) var items: [OfflineItem] = []
    @ObservationIgnored private var tasks: [Int: OfflineDownload] = [:]

    static let root: URL = {
        let u = URL.applicationSupportDirectory.appending(path: "Offline", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        var v = u
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? v.setResourceValues(rv)
        return u
    }()

    /// システムが継続タスクの進み具合を出す場所。
    static var progressPlace: String { UIDevice.current.userInterfaceIdiom == .pad ? "ロック画面" : "Dynamic Island とロック画面" }

    private static var indexURL: URL { root.appending(path: "index.json") }

    init() {
        if let d = try? Data(contentsOf: Self.indexURL), let v = try? APIClient.decoder.decode([OfflineItem].self, from: d) {
            // 前回の起動中に途切れたものは失敗として残す
            items = v.map { i in
                var i = i
                if i.state == .downloading || i.state == .waiting { i.state = .failed; i.error = "途中で中断されました" }
                return i
            }
        }
    }

    func folder(for id: Int) -> URL { Self.root.appending(path: "\(id)", directoryHint: .isDirectory) }
    /// 保存済みの番組のファイル (セグメントを順につないだ MPEG-TS)。libVLC でそのまま再生できる。
    func fileURL(for id: Int) -> URL? {
        guard items.first(where: { $0.id == id })?.state == .done else { return nil }
        return folder(for: id).appending(path: "video.ts")
    }

    var totalBytes: Int { items.reduce(0) { $0 + $1.bytes } }

    /// アプリを離れても保存を続けられるか。最後に保存を始めたときの結果。
    private(set) var continuesInBackground = true
    /// 今回まとめて進めている番組。1 つずつ順に保存し、全部終わるまでを 1 つの継続タスクにする。
    @ObservationIgnored private var batch: [Int] = []
    @ObservationIgnored private var active: Int?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var client: APIClient?
    @ObservationIgnored private lazy var background = OfflineBackgroundTask { [weak self] in self?.interruptAll() }

    func download(_ program: RecordedProgram, client: APIClient?, quality: String) {
        guard let client, !items.contains(where: { $0.id == program.id && $0.state != .failed }) else { return }
        items.removeAll { $0.id == program.id }
        items.insert(OfflineItem(program: program, quality: quality, state: .waiting, progress: 0, bytes: 0), at: 0)
        enqueue(program.id, client: client)
    }

    func retry(_ id: Int, client: APIClient?) {
        guard let client, items.contains(where: { $0.id == id && $0.state == .failed }) else { return }
        update(id) { $0.state = .waiting; $0.error = nil; $0.progress = 0; $0.bytes = 0 }
        enqueue(id, client: client)
    }

    private func enqueue(_ id: Int, client: APIClient) {
        self.client = client
        batch.removeAll { $0 == id }
        batch.append(id)
        save()
        startNext()
        if let s = status { continuesInBackground = background.begin(s) }
        report()
    }

    /// 待っている番組のうち、先に頼まれたものから始める。なければ継続タスクを終える。
    private func startNext() {
        guard active == nil else { return }
        if let client, let id = batch.first(where: { id in items.contains { $0.id == id && $0.state == .waiting } }) {
            active = id
            startedAt = nil
            start(id, client: client)
        } else if !batch.isEmpty {
            let ok = batch.allSatisfy { id in items.contains { $0.id == id && $0.state == .done } }
            batch = []
            background.end(success: ok)
        }
    }

    private func start(_ id: Int, client: APIClient) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let folder = folder(for: id)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var request = URLRequest(url: client.offlineStreamURL(id, quality: item.quality))
        request.timeoutInterval = 600
        if let t = client.token { request.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        let d = OfflineDownload(folder: folder, duration: item.program.recordedVideo.duration) { [weak self] download, event in
            Task { @MainActor in
                // 中止してすぐ同じ番組を保存し直したとき、前の通信の知らせを混ぜない
                guard let self, self.tasks[id] === download else { return }
                self.handle(id, event)
            }
        }
        tasks[id] = d
        d.start(request)
    }

    private func handle(_ id: Int, _ event: OfflineDownload.Event) {
        switch event {
        case .started:
            startedAt = .now
            update(id) { $0.state = .downloading }
        case .progress(let p, let bytes):
            update(id) { $0.progress = p; $0.bytes = bytes }
        case .finished(let bytes):
            update(id) { $0.state = .done; $0.progress = 1; $0.bytes = bytes }
            finish(id)
        case .failed(let message):
            update(id) { $0.state = .failed; $0.error = message }
            finish(id)
        }
        report()
    }

    private func finish(_ id: Int) {
        tasks[id] = nil
        if active == id { active = nil }
        save()
        startNext()
    }

    func delete(_ id: Int) {
        tasks[id]?.cancel()
        items.removeAll { $0.id == id }
        batch.removeAll { $0 == id }
        try? FileManager.default.removeItem(at: folder(for: id))
        if batch.isEmpty { background.end(success: false) }
        finish(id)
        report()
    }

    /// Dynamic Island から中止されたか、システムが継続を打ち切った。
    private func interruptAll() {
        for id in batch {
            tasks[id]?.cancel()
            tasks[id] = nil
            guard items.contains(where: { $0.id == id && ($0.state == .waiting || $0.state == .downloading) }) else { continue }
            update(id) { $0.state = .failed; $0.error = "途中で中止されました"; $0.progress = 0; $0.bytes = 0 }
            try? FileManager.default.removeItem(at: folder(for: id))
        }
        active = nil
        batch = []
        background.end(success: false)
        save()
    }

    private func report() { if let s = status { background.update(s) } }

    /// Dynamic Island に出す内容。
    private var status: OfflineBackgroundTask.Status? {
        guard let id = active ?? batch.first, let item = items.first(where: { $0.id == id }) else { return nil }
        let done = batch.reduce(0.0) { sum, id in
            guard let i = items.first(where: { $0.id == id }) else { return sum }
            return sum + (i.state == .done || i.state == .failed ? 1 : i.progress)
        }
        let parts = [
            batch.count > 1 ? "\((batch.firstIndex(of: id) ?? 0) + 1)/\(batch.count) 番組目" : nil,
            item.state == .downloading ? "\(Int(item.progress * 100))%" : "保存の準備中",
            remainingTime(item).map { "残り約 \($0)" },
        ]
        return .init(title: item.program.title.withoutProgramMarks, subtitle: parts.compactMap { $0 }.joined(separator: "・"),
                     fraction: done / Double(max(batch.count, 1)))
    }

    /// 保存の速さから見積もった残り時間。始めてすぐは当てにならないので出さない。
    func remainingTime(_ item: OfflineItem) -> String? {
        guard item.id == active, item.state == .downloading, item.progress > 0.02, let startedAt else { return nil }
        let elapsed = Date.now.timeIntervalSince(startedAt)
        guard elapsed > 10 else { return nil }
        return Format.duration(max(60, elapsed / item.progress * (1 - item.progress)))
    }

    private func update(_ id: Int, _ f: (inout OfflineItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        f(&items[i])
    }

    private func save() {
        if let d = try? APIClient.encoder.encode(items) { try? d.write(to: Self.indexURL, options: .atomic) }
    }
}

/// 1 番組分のダウンロード。受信したそばからセグメントを 1 つの MPEG-TS ファイルに書き足す。
nonisolated final class OfflineDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case started
        case progress(Double, Int)
        case finished(Int)
        case failed(String)
    }

    private let folder: URL
    private let duration: Double
    private let report: @Sendable (OfflineDownload, Event) -> Void
    private let lock = NSLock()
    private var parser = OfflineStreamParser()
    private var remuxer = RecordedStreamRemuxer()
    private var file: FileHandle?
    private var elapsed = 0.0
    private var bytes = 0
    private var failed = false
    private var session: URLSession?

    init(folder: URL, duration: Double, report: @escaping @Sendable (OfflineDownload, Event) -> Void) {
        self.folder = folder
        self.duration = max(duration, 1)
        self.report = report
    }

    func start(_ request: URLRequest) {
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        session = s
        s.dataTask(with: request).resume()
    }

    func cancel() {
        lock.withLock { failed = true }
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async
        -> URLSession.ResponseDisposition {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            fail(http.statusCode == 409 ? "録画中の番組は保存できません。" : "サーバーがエラーを返しました (\(http.statusCode))。")
            return .cancel
        }
        report(self, .started)
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !failed else { return }
        do {
            for e in try parser.feed(data) {
                switch e {
                case .metadata:
                    break
                case .segment(let index, let d, let raw):
                    let payload = remuxer.remux(raw, sequence: index)
                    if file == nil {
                        let url = folder.appending(path: "video.ts")
                        FileManager.default.createFile(atPath: url.path, contents: nil)
                        file = try FileHandle(forWritingTo: url)
                    }
                    try file?.write(contentsOf: payload)
                    elapsed += d
                    bytes += payload.count
                    report(self, .progress(min(elapsed / duration, 0.99), bytes))
                case .end:
                    try file?.close()
                    file = nil
                    report(self, .finished(bytes))
                }
            }
        } catch {
            failed = true
            report(self, .failed(error.localizedDescription))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let finished = parser.isFinished, alreadyFailed = failed
        lock.unlock()
        session.finishTasksAndInvalidate()
        if !finished && !alreadyFailed {
            fail(error?.localizedDescription ?? "通信が途中で切れました。")
        }
    }

    private func fail(_ message: String) {
        lock.withLock { failed = true }
        report(self, .failed(message))
    }
}

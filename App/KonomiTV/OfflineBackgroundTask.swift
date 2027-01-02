import BackgroundTasks
import Foundation

/// アプリを離れてもオフライン保存を続けるための、システムの継続タスク。
/// 進み具合は Dynamic Island とロック画面にシステムが出し、そこから中止もできる。何番組あっても 1 つにまとめる。
final class OfflineBackgroundTask {
    struct Status: Equatable {
        var title: String
        var subtitle: String
        /// 全体のうち終わった割合 (0〜1)。
        var fraction: Double
    }

    private var task: BGContinuedProcessingTask?
    private var identifier: String?
    private var status = Status(title: "", subtitle: "", fraction: 0)
    /// システムか利用者が止めたとき。
    private let onExpire: () -> Void

    init(onExpire: @escaping () -> Void) { self.onExpire = onExpire }

    /// 保存を始める操作の中で呼ぶ。受け付けられなければ false (保存はアプリを開いている間だけ進む)。
    func begin(_ s: Status) -> Bool {
        status = s
        guard identifier == nil else { return true }
        // ハンドラーは取り消せず、同じ ID の二重登録は落ちるので、毎回新しい ID で申請の直前に登録する
        let id = "\(Bundle.main.bundleIdentifier ?? "").offline.\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            guard let task = task as? BGContinuedProcessingTask else { return }
            guard let self, self.identifier == id else { task.setTaskCompleted(success: true); return }
            self.attach(task)
        }
        guard registered else { return false }
        do {
            try BGTaskScheduler.shared.submit(BGContinuedProcessingTaskRequest(identifier: id, title: s.title, subtitle: s.subtitle))
            identifier = id
            return true
        } catch {
            return false
        }
    }

    func update(_ s: Status) {
        guard identifier != nil else { return }
        let old = status
        status = s
        guard let task else { return }
        task.progress.completedUnitCount = Int64(s.fraction * 1000)
        if old.title != s.title || old.subtitle != s.subtitle { task.updateTitle(s.title, subtitle: s.subtitle) }
    }

    func end(success: Bool) {
        guard let id = identifier else { return }
        identifier = nil
        if let task {
            if success { task.progress.completedUnitCount = task.progress.totalUnitCount }
            task.setTaskCompleted(success: success)
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
        }
        task = nil
    }

    private func attach(_ t: BGContinuedProcessingTask) {
        task = t
        t.progress.totalUnitCount = 1000
        t.progress.completedUnitCount = Int64(status.fraction * 1000)
        t.updateTitle(status.title, subtitle: status.subtitle)
        t.expirationHandler = { @Sendable [weak self] in
            Task { @MainActor in
                guard let self, self.task != nil else { return }
                self.onExpire()
            }
        }
    }
}

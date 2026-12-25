// ASTRA 0.2 — finite user-started background work; never persistent or silent.
@preconcurrency import BackgroundTasks
import Foundation

@MainActor final class AstraBackgroundRun {
    private var job: BGContinuedProcessingTask?
    private var identifier: String?
    private var timeout: Task<Void, Never>?
    private var completion: (() -> Void)?
    private var ready: ((Bool) -> Void)?
    var running: Bool { job != nil }
    // Resigning an IPA may change its bundle id; fall back to the short foreground
    // task lease if the permitted identifier no longer matches. No hidden keepalive.
    func request(onReady: @escaping (Bool) -> Void, onExpire: @escaping () -> Void) {
        guard let bundle = Bundle.main.bundleIdentifier, identifier == nil else { onReady(false); return }
        let prefix = bundle + ".astra."
        let allowed = Bundle.main.object(forInfoDictionaryKey:"BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        guard allowed.contains(prefix + "*") else { onReady(false); return }
        let id = prefix + UUID().uuidString
        identifier = id
        completion = onExpire
        ready = onReady
        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, self.identifier == id, let work = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false); return
                }
                self.timeout?.cancel()
                self.job = work
                work.progress.totalUnitCount = 1
                work.progress.completedUnitCount = 0
                work.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, self.identifier == id else { return }
                        let callback = self.completion
                        self.finish(success:false)
                        callback?()
                    }
                }
                let callback = self.ready
                self.ready = nil
                callback?(true)
            }
        }
        guard ok else { finish(success:false); onReady(false); return }
        let request = BGContinuedProcessingTaskRequest(identifier:id, title:"ASTRA", subtitle:"Đang chuẩn bị phiên điều khiển")
        request.strategy = .fail
        timeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(8)) } catch { return }
            guard let self, self.identifier == id, self.job == nil else { return }
            let callback = self.ready
            self.finish(success:false); callback?(false)
        }
        Task { [weak self] in
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
                guard let self, self.identifier == id else {
                    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:id); return
                }
            } catch {
                guard let self, self.identifier == id else { return }
                let callback = self.ready
                self.finish(success:false); callback?(false)
            }
        }
    }
    func update(done: Int, total: Int) {
        guard let job else { return }
        job.progress.totalUnitCount = Int64(max(1,total))
        job.progress.completedUnitCount = Int64(min(done,total))
        job.updateTitle("ASTRA", subtitle: "Đã phân tích \(done)/\(total) ảnh · Chạm để quản lý phiên")
    }
    func finish(success: Bool) {
        timeout?.cancel(); timeout = nil
        completion = nil; ready = nil
        if let job {
            self.job = nil
            job.expirationHandler = nil
            if success { job.progress.completedUnitCount = job.progress.totalUnitCount }
            job.setTaskCompleted(success:success)
        } else if let identifier { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:identifier) }
        identifier = nil
    }
}

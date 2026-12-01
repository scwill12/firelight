import Foundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(BackgroundTasks) && !targetEnvironment(macCatalyst)
import BackgroundTasks
#endif

/// Lets a sync check carry on after the phone locks, and carry on later if the system cuts it off.
///
/// Three things, each a different promise from iOS:
///
/// - **A continued processing task** (iOS 26), asked for when the listener starts a check. The system
///   shows its progress and lets the work go on in the background. It can be refused or taken back, so
///   nothing depends on it.
/// - **A short grace period** whenever a check is running, so the clip in hand can be saved when the
///   app is backgrounded.
/// - **A processing task** the system runs when it chooses, usually while charging, which carries on
///   the queued checks from their saved progress. This is also how a check started by the
///   "check after a download" setting runs when the app is not open.
///
/// Because a check saves its progress after every clip, losing any of these costs time, not work.
@MainActor
public final class BackgroundSync {
    public static let queueTaskID = "com.colewilliams.firelight.syncQueue"
    public static let continuedPrefix = "com.colewilliams.firelight.syncCheck"

    private unowned let controller: X4ReadAlongController
    #if canImport(BackgroundTasks) && !targetEnvironment(macCatalyst)
    private var continued: BGTask?
    #endif
    #if canImport(UIKit)
    private var grace: UIBackgroundTaskIdentifier = .invalid
    #endif

    public init(controller: X4ReadAlongController) {
        self.controller = controller
    }

    /// Registers the system's launch handlers. Must run before the app finishes launching, once.
    public func register() {
        #if canImport(BackgroundTasks) && !targetEnvironment(macCatalyst)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.queueTaskID, using: nil) { [weak self] task in
            let box = TaskBox(task)
            Task { @MainActor in self?.runQueue(box.task) }
        }
        if #available(iOS 26.0, *) {
            BGTaskScheduler.shared.register(
                forTaskWithIdentifier: Self.continuedPrefix + ".*", using: nil
            ) { [weak self] task in
                let box = TaskBox(task)
                Task { @MainActor in self?.attachContinued(box.task) }
            }
        }
        #endif
        controller.backgroundHooks = X4ReadAlongController.BackgroundHooks(
            begin: { [weak self] title in self?.begin(title: title) },
            report: { [weak self] done, total, subtitle in self?.report(done: done, total: total, subtitle: subtitle) },
            end: { [weak self] success in self?.end(success: success) },
            scheduleLater: { [weak self] in self?.scheduleQueue() }
        )
    }

    // MARK: - From the controller

    private func begin(title: String) {
        #if canImport(UIKit)
        if grace == .invalid {
            grace = UIApplication.shared.beginBackgroundTask(withName: "Firelight sync check") { [weak self] in
                // The grace period is up; the check's saved progress is what carries on.
                Task { @MainActor in self?.endGrace() }
            }
        }
        #endif
        #if canImport(BackgroundTasks) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            let request = BGContinuedProcessingTaskRequest(
                identifier: Self.continuedPrefix + "." + UUID().uuidString,
                title: L("Checking the sync"),
                subtitle: title
            )
            request.strategy = .queue
            // The system may decline, or be unable to start it; the check runs in the foreground either way.
            try? BGTaskScheduler.shared.submit(request)
        }
        #endif
    }

    private func report(done: Int, total: Int, subtitle: String) {
        #if canImport(BackgroundTasks) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
            task.progress.totalUnitCount = Int64(max(total, 1))
            task.progress.completedUnitCount = Int64(min(done, max(total, 1)))
            task.updateTitle(L("Checking the sync"), subtitle: subtitle)
        }
        #endif
    }

    private func end(success: Bool) {
        endGrace()
        #if canImport(BackgroundTasks) && !targetEnvironment(macCatalyst)
        continued?.setTaskCompleted(success: success)
        continued = nil
        #endif
    }

    private func endGrace() {
        #if canImport(UIKit)
        if grace != .invalid {
            UIApplication.shared.endBackgroundTask(grace)
            grace = .invalid
        }
        #endif
    }

    /// Ask the system for time later to carry on whatever is queued.
    private func scheduleQueue() {
        #if canImport(BackgroundTasks) && !targetEnvironment(macCatalyst)
        guard !controller.queuedChecks.isEmpty else { return }
        let request = BGProcessingTaskRequest(identifier: Self.queueTaskID)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    // MARK: - From the system

    #if canImport(BackgroundTasks) && !targetEnvironment(macCatalyst)
    /// The system's processing slot: carry on the queue from its saved progress.
    private func runQueue(_ task: BGTask) {
        let box = TaskBox(task)
        task.expirationHandler = { [weak self] in
            // The system wants the time back. The check keeps its place and is asked for again below.
            Task { @MainActor in self?.controller.cancelSyncCheck(byListener: false) }
        }
        Task { @MainActor in
            await controller.runQueueToCompletion()
            let done = controller.queuedChecks.isEmpty
            if !done { scheduleQueue() }
            box.task.setTaskCompleted(success: done)
        }
    }

    /// The system has agreed to let a check the listener started continue in the background.
    @available(iOS 26.0, *)
    private func attachContinued(_ task: BGTask) {
        continued = task
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.controller.cancelSyncCheck(byListener: false) }
        }
        // Normally the check is already running; if the app was woken for this, run the queue.
        if case .running = controller.syncCheck { return }
        let box = TaskBox(task)
        Task { @MainActor in
            await controller.runQueueToCompletion()
            box.task.setTaskCompleted(success: controller.queuedChecks.isEmpty)
            if continued === box.task { continued = nil }
        }
    }

    /// The system's task objects are not `Sendable`; they are only ever touched on the main actor.
    private struct TaskBox: @unchecked Sendable {
        let task: BGTask
        init(_ task: BGTask) { self.task = task }
    }
    #endif
}

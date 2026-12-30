//
//  DownloadQueue.swift
//  Aidoku
//
//  Created by Skitty on 5/13/22.
//

import AidokuRunner
@preconcurrency import BackgroundTasks
import Foundation
import UIKit

// stores queued and active downloads
// creates a downloadtask for every source
// only one chapter per source is downloaded at a time
actor DownloadQueue {
    private let cache: DownloadCache
    private var onCompletion: (() -> Void)?

    private(set) var queue: [String: [Download]] = [:] // all queued downloads stored under source id
    private var tasks: [String: DownloadTask] = [:] // tasks for each source
    private var progressBlocks: [ChapterIdentifier: (Int, Int) -> Void] = [:]

    private var paused = false
    private var userPaused = false
    private var totalDownloads: Int = 0
    private var completedDownloads: Int = 0
    private var bgTask: ProgressReporting?
    private var backgroundTaskRequestSubmitted = false
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private var sendCancelNotification = true

    private static let taskIdentifier = (Bundle.main.bundleIdentifier ?? "") + ".download"

    init(cache: DownloadCache, onCompletion: (() -> Void)? = nil) {
        self.cache = cache
        self.onCompletion = onCompletion
    }

    func setOnCompletion(_ onCompletion: (() -> Void)?) {
        self.onCompletion = onCompletion
    }

    func start() async {
        paused = false

        guard !queue.isEmpty else { return }

        await initAndResumeTasks()
        await activateBackgroundExecution()
    }

    /// Keep downloads running while the app is in the background.
    func activateBackgroundExecution() async {
        guard !queue.isEmpty, !paused, AppSettings.downloads.background.get() else { return }

        await beginBackgroundTaskAssertion()

#if !targetEnvironment(simulator)
        if #available(iOS 26.0, *), !ProcessInfo.processInfo.isMacCatalystApp {
            guard bgTask == nil, !backgroundTaskRequestSubmitted else { return }

            let request = BGContinuedProcessingTaskRequest(
                identifier: Self.taskIdentifier,
                title: NSLocalizedString("DOWNLOADING"),
                subtitle: NSLocalizedString("PROCESSING_QUEUE")
            )
            do {
                try await BGTaskScheduler.shared.submit(request: request)
                backgroundTaskRequestSubmitted = true
            } catch {
                LogManager.logger.error("Failed to start background downloading: \(error)")
            }
        }
#endif
    }

    private func initAndResumeTasks() async {
        for (sourceKey, downloads) in queue {
            if tasks[sourceKey] == nil {
                let task = DownloadTask(id: sourceKey, cache: cache, downloads: downloads)
                await task.setDelegate(delegate: self)
                tasks[sourceKey] = task
            }
            await tasks[sourceKey]?.resume()
        }
    }

    func resume() async {
        userPaused = false
        await start()
    }

    /// Resume downloads that were only interrupted by the system or by the network, not by the user.
    func resumeIfNeeded() async {
        guard !queue.isEmpty, !userPaused else { return }
        if AppSettings.downloads.downloadOnlyOnWifi.get(), Reachability.getConnectionType() != .wifi {
            return
        }
        if paused {
            await resume()
        } else {
            await initAndResumeTasks()
            await activateBackgroundExecution()
        }
    }

    func pause(userInitiated: Bool = true) async {
        paused = true
        if userInitiated {
            userPaused = true
        }
        await endBackgroundTaskAssertion()
        cancelPendingBackgroundTaskRequest()

        if #available(iOS 26.0, *) {
            if let task = bgTask as? BGContinuedProcessingTask {
                task.updateTitle(
                    NSLocalizedString("DOWNLOADING"),
                    subtitle: NSLocalizedString("PAUSED")
                )
            }
        }

        await withTaskGroup(of: Void.self) { group in
            for task in tasks.values {
                group.addTask { await task.pause() }
            }
        }
    }

    @discardableResult
    func add(chapters: [AidokuRunner.Chapter], manga: AidokuRunner.Manga, autoStart: Bool = true) async -> [Download] {
        var downloads: [Download] = []
        for chapter in chapters {
            let identifier = ChapterIdentifier(
                sourceKey: manga.sourceKey,
                mangaKey: manga.key,
                chapterKey: chapter.key
            )
            guard !(await cache.isChapterDownloaded(identifier: identifier)) else {
                continue
            }

            // create tmp directory so we know it's queued
            let tmpDirectory = cache.tmpDirectory(for: identifier)
            tmpDirectory.removeItem() // remove in case it exists from a previous failed download
            tmpDirectory.createDirectory()

            let download = Download.from(manga: manga, chapter: chapter)
            downloads.append(download)
            if queue[manga.sourceKey] == nil {
                queue[manga.sourceKey] = [download]
            } else {
                queue[manga.sourceKey]?.append(download)
                await tasks[manga.sourceKey]?.add(download: download)
            }
        }
        totalDownloads += downloads.count
        bgTask?.progress.totalUnitCount = Int64(totalDownloads)
        if autoStart {
            await start()
        }
        saveQueueState()
        return downloads
    }

    func cancelDownload(for chapter: ChapterIdentifier) async {
        if let task = tasks[chapter.sourceKey] {
            await task.cancel(chapter: chapter)
        } else {
            // no longer in queue but the tmp download directory still exists, so we should remove it
            cache.tmpDirectory(for: chapter).removeItem()
        }
        saveQueueState()
    }

    func cancelDownloads(for chapters: [ChapterIdentifier]) async {
        // disable individual download cancelled notifications
        sendCancelNotification = false
        defer { sendCancelNotification = true }
        for chapter in chapters {
            if let task = tasks[chapter.sourceKey] {
                await task.cancel(chapter: chapter)
            } else {
                cache.tmpDirectory(for: chapter).removeItem()
            }
            if let queueItem = queue[chapter.sourceKey]?.firstIndex(where: {
                $0.chapterIdentifier == chapter
            }) {
                queue[chapter.sourceKey]?.remove(at: queueItem)
            }
        }
        NotificationCenter.default.post(name: .downloadsCancelled, object: chapters)
        saveQueueState()
        await finishIfQueueEmpty()
    }

    func cancelDownloads(for manga: MangaIdentifier) async {
        if let task = tasks[manga.sourceKey] {
            await task.cancel(manga: manga)
        } else {
            cache.directory(for: manga)
                .contentsIncludingHidden
                .filter {
                    $0.lastPathComponent.hasPrefix(DownloadCache.tmpDirectoryPrefix)
                        && !cache.hasFailureMarker(inTmpDirectory: $0)
                }
                .forEach { $0.removeItem() }
        }
        saveQueueState()
    }

    func cancelAll() async {
        sendCancelNotification = false
        defer { sendCancelNotification = true }
        for task in tasks {
            await task.value.cancel()
        }
        queue = [:]
        NotificationCenter.default.post(name: .downloadsCancelled, object: nil)
        saveQueueState()
        await finishIfQueueEmpty()
    }

    // register callback for download progress change
    func onProgress(for chapter: ChapterIdentifier, block: @escaping (Int, Int) -> Void) {
        progressBlocks[chapter] = block
    }

    func removeProgressBlock(for chapter: ChapterIdentifier) {
        progressBlocks.removeValue(forKey: chapter)
    }

    func saveQueueState() {
        let queueData = try? JSONEncoder().encode(queue)
        UserDefaults.standard.set(queueData, forKey: "Data.downloadQueueState")
    }

    private func restoreQueueState() {
        guard
            queue.isEmpty,
            let queueData = UserDefaults.standard.data(forKey: "Data.downloadQueueState"),
            let queueState = try? JSONDecoder().decode([String: [Download]].self, from: queueData)
        else {
            return
        }
        queue = queueState
    }

    func loadQueueState() async {
        guard
            let queueData = UserDefaults.standard.data(forKey: "Data.downloadQueueState"),
            let queueState = try? JSONDecoder().decode([String: [Download]].self, from: queueData)
        else {
            return
        }
        queue = queueState
        guard !queue.isEmpty else { return }
        if AppSettings.downloads.downloadOnlyOnWifi.get(), Reachability.getConnectionType() != .wifi {
            paused = true
            NotificationCenter.default.post(name: .downloadsPaused, object: nil)
        } else {
            await start()
        }
    }

    func hasQueuedDownloads() -> Bool {
        !queue.isEmpty
    }

    func isRunning() async -> Bool {
        for task in tasks where await task.value.running {
            return true
        }
        return false
    }
}

extension DownloadQueue {
    private func setBackgroundTask(_ task: ProgressReporting?) {
        bgTask = task
        totalDownloads = queue.values.reduce(0) { $0 + $1.count }
        completedDownloads = 0
        bgTask?.progress.totalUnitCount = Int64(totalDownloads)
    }

#if !targetEnvironment(simulator)
    nonisolated static func registerBackgroundTaskHandler() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { @Sendable task in
            if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
                Task { @Sendable in
                    await DownloadManager.shared.handleBackgroundTask(task)
                }
            } else {
                task.setTaskCompleted(success: false)
            }
        }
    }

    @available(iOS 26.0, *)
    func handleBackgroundTask(_ task: BGContinuedProcessingTask) async {
        restoreQueueState()
        backgroundTaskRequestSubmitted = false
        task.expirationHandler = { [weak self, weak task] in
            guard let task else { return }
            Task { @Sendable in
                await self?.expireBackgroundTask(task)
            }
        }
        setBackgroundTask(task)
        await initAndResumeTasks()

        // wait until downloads complete, pause, or are taken over by another task
        while !queue.isEmpty, !paused, (bgTask as? BGContinuedProcessingTask) === task {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }

        guard (bgTask as? BGContinuedProcessingTask) === task else { return }
        task.expirationHandler = nil
        setBackgroundTask(nil)
        if queue.isEmpty {
            await endBackgroundTaskAssertion()
        }
        task.setTaskCompleted(success: true)
    }

    @available(iOS 26.0, *)
    private func expireBackgroundTask(_ task: BGContinuedProcessingTask) async {
        guard (bgTask as? BGContinuedProcessingTask) === task else { return }
        task.expirationHandler = nil
        setBackgroundTask(nil)
        await pause(userInitiated: false)
        NotificationCenter.default.post(name: .downloadsPaused, object: nil)
        task.setTaskCompleted(success: false)
    }
#endif

    private func beginBackgroundTaskAssertion() async {
        guard backgroundTaskId == .invalid else { return }
        let id = await MainActor.run {
            UIApplication.shared.beginBackgroundTask(withName: "AidokuDownloads") { [weak self] in
                Task { @Sendable in
                    await self?.backgroundTaskAssertionExpired()
                }
            }
        }
        if id != .invalid {
            backgroundTaskId = id
        }
    }

    private func backgroundTaskAssertionExpired() async {
        let id = backgroundTaskId
        backgroundTaskId = .invalid
        if id != .invalid {
            await MainActor.run {
                UIApplication.shared.endBackgroundTask(id)
            }
        }
        guard !paused else { return }
        await pause(userInitiated: false)
        NotificationCenter.default.post(name: .downloadsPaused, object: nil)
    }

    private func endBackgroundTaskAssertion() async {
        let id = backgroundTaskId
        guard id != .invalid else { return }
        backgroundTaskId = .invalid
        await MainActor.run {
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private func cancelPendingBackgroundTaskRequest() {
#if !targetEnvironment(simulator)
        guard backgroundTaskRequestSubmitted, bgTask == nil else { return }
        backgroundTaskRequestSubmitted = false
        if #available(iOS 26.0, *) {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
        }
#endif
    }

    private func finishIfQueueEmpty() async {
        guard queue.isEmpty else { return }
        await endBackgroundTaskAssertion()
        cancelPendingBackgroundTaskRequest()
    }
}

// MARK: - Task Delegate
extension DownloadQueue: DownloadTaskDelegate {
    func taskCancelled(task: DownloadTask) async {
        await taskFinished(task: task)
    }

    func taskPaused(task _: DownloadTask) async {}

    func taskFinished(task: DownloadTask) async {
        tasks.removeValue(forKey: task.id)
        queue.removeValue(forKey: task.id)
        saveQueueState()
        await finishIfQueueEmpty()
    }

    func downloadFinished(download: Download) async {
        await downloadCancelled(download: download)
        progressBlocks.removeValue(forKey: download.chapterIdentifier)
        onCompletion?()
        NotificationCenter.default.post(name: .downloadFinished, object: download)
    }

    func downloadFailed(download: Download) async {
        await downloadCancelled(download: download)
        progressBlocks.removeValue(forKey: download.chapterIdentifier)
        onCompletion?()
        NotificationCenter.default.post(name: .downloadFailed, object: download)
    }

    func downloadCancelled(download: Download) async {
        var sourceDownloads = queue[download.chapterIdentifier.sourceKey] ?? []
        sourceDownloads.removeAll { $0 == download }
        if sourceDownloads.isEmpty {
            queue.removeValue(forKey: download.chapterIdentifier.sourceKey)
        } else {
            queue[download.chapterIdentifier.sourceKey] = sourceDownloads
        }
        saveQueueState()
        progressBlocks.removeValue(forKey: download.chapterIdentifier)
        if sendCancelNotification {
            NotificationCenter.default.post(name: .downloadCancelled, object: download)
        }

        completedDownloads += 1
        bgTask?.progress.completedUnitCount = Int64(completedDownloads)

        if #available(iOS 26.0, *) {
            if !paused, let task = bgTask as? BGContinuedProcessingTask {
                task.updateTitle(
                    NSLocalizedString("DOWNLOADING"),
                    subtitle: String(format: NSLocalizedString("%i_OF_%i"), completedDownloads, totalDownloads)
                )
            }
        }
    }

    func downloadProgressChanged(download: Download) async {
        if let index = queue[download.chapterIdentifier.sourceKey]?.firstIndex(where: { $0 == download }) {
            queue[download.chapterIdentifier.sourceKey]?[index] = download
        }
        if let block = progressBlocks[download.chapterIdentifier] {
            block(download.progress, download.total)
        }
        NotificationCenter.default.post(name: .downloadProgressed, object: download)
    }
}

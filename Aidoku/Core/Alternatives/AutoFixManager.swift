//
//  AutoFixManager.swift
//  Aidoku
//

import AidokuRunner
import Combine
import UIKit
import UserNotifications

struct AutoFixResult: Identifiable {
    let target: AlternativeTarget
    let candidate: AlternativeCandidate
    let originalSourceName: String?

    var id: String {
        target.id
    }
}

@MainActor
final class AutoFixManager: ObservableObject {
    static let shared = AutoFixManager()

    @Published private(set) var isScanning = false
    @Published private(set) var hasScanned = false
    @Published private(set) var results: [AutoFixResult] = []
    @Published private(set) var scannedCount = 0
    @Published private(set) var totalCount = 0
    @Published private(set) var applyingIDs: Set<String> = []

    private var scanTask: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private init() {}
}

extension AutoFixManager {
    func startScan() {
        guard !isScanning else { return }
        scanTask?.cancel()
        results = []
        applyingIDs = []
        scannedCount = 0
        totalCount = 0
        hasScanned = false
        isScanning = true
        beginBackgroundTask()
        scanTask = Task { [weak self] in
            await self?.performScan()
        }
    }

    func apply(_ result: AutoFixResult) async {
        guard !applyingIDs.contains(result.id) else { return }
        applyingIDs.insert(result.id)
        defer { applyingIDs.remove(result.id) }

        let toSeries: [MangaIdentifier: AidokuRunner.Manga?] = [
            result.target.manga.identifier: result.candidate.manga
        ]
        await MangaManager.shared.migrate(
            copy: false,
            fromSeries: [result.target.manga],
            toSeries: toSeries
        )
        NotificationCenter.default.post(name: .updateLibrary, object: nil)
        NotificationCenter.default.post(name: .updateHistory, object: nil)
        results.removeAll { $0.id == result.id }
    }
}

extension AutoFixManager {
    private func performScan() async {
        defer {
            isScanning = false
            if !Task.isCancelled {
                hasScanned = true
            }
            finishBackgroundTask()
        }

        let libraryManga: [AidokuRunner.Manga] = await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.getLibraryManga(context: context)
                .compactMap { $0.manga?.toNewManga() }
                .filter { $0.sourceKey != LocalSourceRunner.sourceKey }
        }
        guard !Task.isCancelled else { return }
        totalCount = libraryManga.count
        guard !libraryManga.isEmpty else { return }

        let sourceInfos = await SourceManager.shared.getSourceInfos(includeDisabled: true)
        var sourceNames: [String: String] = [:]
        for info in sourceInfos {
            sourceNames[info.sourceId] = info.name
        }

        let maxConcurrent = 3
        await withTaskGroup(of: AutoFixResult?.self) { group in
            let initialCount = min(maxConcurrent, libraryManga.count)
            for index in 0..<initialCount {
                let manga = libraryManga[index]
                group.addTask {
                    await Self.scan(manga: manga, sourceNames: sourceNames)
                }
            }

            var nextIndex = initialCount
            while let result = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    return
                }
                scannedCount += 1
                if let result {
                    results.append(result)
                    results.sort {
                        $0.target.manga.title.localizedCaseInsensitiveCompare($1.target.manga.title) == .orderedAscending
                    }
                }
                if nextIndex < libraryManga.count {
                    let manga = libraryManga[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await Self.scan(manga: manga, sourceNames: sourceNames)
                    }
                }
            }
        }

        guard !Task.isCancelled else { return }
        if !results.isEmpty {
            await postNotification(count: results.count)
        }
    }

    private nonisolated static func scan(
        manga: AidokuRunner.Manga,
        sourceNames: [String: String]
    ) async -> AutoFixResult? {
        let source = await SourceManager.shared.source(for: manga.sourceKey)
        let reason: AlternativeTarget.Reason
        if let source {
            do {
                _ = try await source.getMangaUpdate(
                    manga: manga,
                    needsDetails: true,
                    needsChapters: false
                )
                return nil
            } catch {
                if Task.isCancelled {
                    return nil
                }
                reason = .sourceFailing
            }
        } else {
            reason = .sourceMissing
        }

        let target = AlternativeTarget(manga: manga, reason: reason)
        let candidates = await AlternativesManager.shared.findAlternatives(for: target)
        guard let candidate = candidates.first(where: { $0.score >= AlternativesManager.minimumAutoFixScore }) else {
            return nil
        }
        return AutoFixResult(
            target: target,
            candidate: candidate,
            originalSourceName: sourceNames[manga.sourceKey]
        )
    }

    private func postNotification(count: Int) async {
        let granted = await NotificationManager.shared.requestAuthorization()
        guard granted else { return }

        let content = UNMutableNotificationContent()
        content.title = NSLocalizedString("AUTOFIX_NOTIFICATION_TITLE")
        if count == 1 {
            content.body = NSLocalizedString("AUTOFIX_NOTIFICATION_BODY_ONE")
        } else {
            content.body = String(format: NSLocalizedString("AUTOFIX_NOTIFICATION_BODY_MANY"), count)
        }
        content.sound = .default
        content.threadIdentifier = "autoFix"
        content.userInfo = ["autoFix": true]

        let request = UNNotificationRequest(
            identifier: "autoFix.\(Int(Date.now.timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    private func beginBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "AutoFixLibrary") { [weak self] in
            Task { @MainActor in
                self?.scanTask?.cancel()
                self?.finishBackgroundTask()
            }
        }
    }

    private func finishBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }
}

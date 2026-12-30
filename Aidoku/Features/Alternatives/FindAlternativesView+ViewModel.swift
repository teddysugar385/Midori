//
//  FindAlternativesView+ViewModel.swift
//  Aidoku
//

import AidokuRunner
import Combine
import SwiftUI

extension FindAlternativesView {
    @MainActor
    class ViewModel: ObservableObject {
        struct TargetResult: Identifiable {
            let target: AlternativeTarget
            let originalSourceName: String
            var candidates: [AlternativeCandidate]?

            var id: String {
                target.id
            }
        }

        @Published var results: [TargetResult] = []
        @Published var applyingTargetID: String?

        private var started = false

        func start(targets: [AlternativeTarget]) async {
            guard !started else { return }
            started = true

            results = targets.map { target in
                let sourceName = SourceManager.shared.store.source(for: target.manga.sourceKey)?.name
                    ?? target.manga.sourceKey
                return TargetResult(target: target, originalSourceName: sourceName, candidates: nil)
            }

            await searchPendingTargets()
        }

        private func searchPendingTargets() async {
            let pendingTargets = results.filter { $0.candidates == nil }.map(\.target)
            guard !pendingTargets.isEmpty else { return }

            let maxConcurrentTargets = 2
            await withTaskGroup(of: (String, [AlternativeCandidate]).self) { group in
                let initialCount = min(maxConcurrentTargets, pendingTargets.count)
                for target in pendingTargets.prefix(initialCount) {
                    group.addTask {
                        let candidates = await AlternativesManager.shared.findAlternatives(for: target)
                        return (target.id, candidates)
                    }
                }

                var nextIndex = initialCount
                while let (targetID, candidates) = await group.next() {
                    if let index = results.firstIndex(where: { $0.id == targetID }) {
                        results[index].candidates = candidates
                    }
                    if nextIndex < pendingTargets.count {
                        let target = pendingTargets[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            let candidates = await AlternativesManager.shared.findAlternatives(for: target)
                            return (target.id, candidates)
                        }
                    }
                }
            }
        }

        func apply(target: AlternativeTarget, candidate: AlternativeCandidate) async {
            guard applyingTargetID == nil else { return }
            applyingTargetID = target.id
            defer { applyingTargetID = nil }

            let appDelegate = UIApplication.shared.appDelegate
            appDelegate?.showLoadingIndicator()

            let toSeries: [MangaIdentifier: AidokuRunner.Manga?] = [
                target.manga.identifier: candidate.manga
            ]
            await MangaManager.shared.migrate(
                copy: false,
                fromSeries: [target.manga],
                toSeries: toSeries
            )
            NotificationCenter.default.post(name: .updateLibrary, object: nil)
            NotificationCenter.default.post(name: .updateHistory, object: nil)

            await appDelegate?.hideLoadingIndicator()
            results.removeAll { $0.id == target.id }
        }
    }
}

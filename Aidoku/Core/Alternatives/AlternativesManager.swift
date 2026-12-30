//
//  AlternativesManager.swift
//  Aidoku
//

import AidokuRunner
import Foundation

struct AlternativeTarget: Identifiable, Hashable {
    enum Reason: Hashable {
        case manual
        case sourceMissing
        case sourceFailing
    }

    let manga: AidokuRunner.Manga
    let reason: Reason

    var id: String {
        "\(manga.sourceKey).\(manga.key)"
    }
}

struct AlternativeCandidate: Identifiable, Equatable {
    let manga: AidokuRunner.Manga
    let sourceName: String
    let score: Double

    var id: String {
        "\(manga.sourceKey).\(manga.key)"
    }

    var matchPercent: Int {
        Int((score * 100).rounded())
    }
}

actor AlternativesManager {
    static let shared = AlternativesManager()

    static let minimumAutoFixScore = 0.5

    private let maxConcurrentSourceSearches = 3
    private let maxResultsPerSource = 5
    private let maxCandidates = 40
    private let minimumSimilarity = 0.4

    private struct SourcePreferences {
        let languages: Set<String>
        let prefersNsfw: Bool
    }

    private struct SearchSource: Sendable {
        let source: AidokuRunner.Source
        let languageMatch: Bool
        let contentMatch: Bool
    }
}

extension AlternativesManager {
    func findAlternatives(for target: AlternativeTarget) async -> [AlternativeCandidate] {
        let title = target.manga.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return [] }

        let allSources = await SourceManager.shared.getLoadedSources(sorted: true)
        let otherSources = allSources.filter { $0.key != target.manga.sourceKey }
        guard !otherSources.isEmpty else { return [] }

        let preferences = await preferences(for: target)
        let searchSources = otherSources.map { source in
            let sourceLanguages = Set(Self.sourceLanguages(for: source).map { SourceLanguage.normalized($0) })
            let languageMatch = !preferences.languages.isEmpty
                && !sourceLanguages.isEmpty
                && !sourceLanguages.isDisjoint(with: preferences.languages)
            let contentMatch = (source.contentRating != .safe) == preferences.prefersNsfw
            return SearchSource(source: source, languageMatch: languageMatch, contentMatch: contentMatch)
        }

        var candidatesById: [String: AlternativeCandidate] = [:]

        await withTaskGroup(of: [AlternativeCandidate].self) { group in
            let initialCount = min(maxConcurrentSourceSearches, searchSources.count)
            for searchSource in searchSources.prefix(initialCount) {
                group.addTask {
                    await self.search(source: searchSource, original: target.manga, title: title)
                }
            }

            var nextIndex = initialCount
            while let sourceCandidates = await group.next() {
                for candidate in sourceCandidates {
                    if let existing = candidatesById[candidate.id] {
                        if candidate.score > existing.score {
                            candidatesById[candidate.id] = candidate
                        }
                    } else {
                        candidatesById[candidate.id] = candidate
                    }
                }

                if nextIndex < searchSources.count {
                    let searchSource = searchSources[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await self.search(source: searchSource, original: target.manga, title: title)
                    }
                }
            }
        }

        if Task.isCancelled {
            return []
        }

        return Array(
            candidatesById.values
                .sorted { lhs, rhs in
                    if lhs.score != rhs.score {
                        return lhs.score > rhs.score
                    }
                    return lhs.manga.title.localizedCaseInsensitiveCompare(rhs.manga.title) == .orderedAscending
                }
                .prefix(maxCandidates)
        )
    }

    func loadLibraryTargets(identifiers: [MangaIdentifier]) async -> [AlternativeTarget] {
        await CoreDataManager.shared.container.performBackgroundTask { context in
            identifiers.compactMap { identifier in
                CoreDataManager.shared.getManga(mangaId: identifier, context: context)
                    .map { AlternativeTarget(manga: $0.toNewManga(), reason: .manual) }
            }
        }
    }
}

extension AlternativesManager {
    private func search(
        source searchSource: SearchSource,
        original: AidokuRunner.Manga,
        title: String
    ) async -> [AlternativeCandidate] {
        if Task.isCancelled {
            return []
        }
        let source = searchSource.source
        let result = try? await source.getSearchMangaList(query: title, page: 1, filters: [])
        guard let entries = result?.entries, !entries.isEmpty else {
            return []
        }

        var candidates: [AlternativeCandidate] = []
        for manga in entries {
            if Task.isCancelled {
                return []
            }
            if manga.sourceKey == original.sourceKey && manga.key == original.key {
                continue
            }
            let similarity = Self.baseSimilarity(original: original, candidate: manga)
            guard similarity >= minimumSimilarity else { continue }

            var score = similarity
            if searchSource.languageMatch {
                score += 0.06
            }
            if searchSource.contentMatch {
                score += 0.04
            }
            score = min(score, 1)

            candidates.append(
                AlternativeCandidate(
                    manga: manga,
                    sourceName: source.name,
                    score: score
                )
            )
        }
        return Array(candidates.sorted { $0.score > $1.score }.prefix(maxResultsPerSource))
    }

    private func preferences(for target: AlternativeTarget) async -> SourcePreferences {
        if let originalSource = await SourceManager.shared.source(for: target.manga.sourceKey) {
            let languages = Set(Self.sourceLanguages(for: originalSource).map { SourceLanguage.normalized($0) })
            return SourcePreferences(
                languages: languages,
                prefersNsfw: originalSource.contentRating != .safe
            )
        }
        let languages = Set(AppSettings.browse.languages.get().map { SourceLanguage.normalized($0) })
        return SourcePreferences(
            languages: languages,
            prefersNsfw: target.manga.contentRating == .nsfw
        )
    }

    private static func sourceLanguages(for source: AidokuRunner.Source) -> [String] {
        let selected = source.getSelectedLanguages()
        return selected.isEmpty ? source.languages : selected
    }
}

extension AlternativesManager {
    static func baseSimilarity(original: AidokuRunner.Manga, candidate: AidokuRunner.Manga) -> Double {
        let titleSimilarity = textSimilarity(original.title, candidate.title)
        guard titleSimilarity > 0 else { return 0 }

        if let authorSimilarity = authorSimilarity(original: original.authors, candidate: candidate.authors) {
            if authorSimilarity > 0 {
                return min(1, titleSimilarity * 0.75 + authorSimilarity * 0.25)
            }
            return titleSimilarity * 0.6
        }
        return titleSimilarity
    }

    private static func authorSimilarity(original: [String]?, candidate: [String]?) -> Double? {
        let originalAuthors = normalizedAuthors(original)
        let candidateAuthors = normalizedAuthors(candidate)
        guard !originalAuthors.isEmpty, !candidateAuthors.isEmpty else {
            return nil
        }

        var best: Double = 0
        for lhs in originalAuthors {
            for rhs in candidateAuthors {
                best = max(best, textSimilarity(lhs, rhs))
            }
        }
        let originalJoined = originalAuthors.joined(separator: " ")
        let candidateJoined = candidateAuthors.joined(separator: " ")
        best = max(best, textSimilarity(originalJoined, candidateJoined))
        return best
    }

    private static func normalizedAuthors(_ authors: [String]?) -> [String] {
        var seen = Set<String>()
        return (authors ?? []).compactMap { author in
            let normalized = normalizeText(author)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { return nil }
            return normalized
        }
    }

    static func textSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let left = normalizeText(lhs)
        let right = normalizeText(rhs)
        if left.isEmpty || right.isEmpty {
            return 0
        }
        if left == right {
            return 1
        }

        let maxLength = max(left.count, right.count)
        let distance = levenshteinDistance(left, right)
        let levenshtein = 1 - Double(distance) / Double(maxLength)

        let leftTokens = Set(left.split(separator: " ").map(String.init))
        let rightTokens = Set(right.split(separator: " ").map(String.init))
        let overlap: Double = if leftTokens.isEmpty || rightTokens.isEmpty {
            0
        } else {
            Double(leftTokens.intersection(rightTokens).count) / Double(max(leftTokens.count, rightTokens.count))
        }

        var containment: Double = 0
        if left.contains(right) || right.contains(left) {
            containment = Double(min(left.count, right.count)) / Double(maxLength) * 0.95
        }

        return min(1, max(levenshtein, max(overlap, containment)))
    }

    static func normalizeText(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: nil)
        var cleaned = ""
        cleaned.reserveCapacity(folded.count)
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                cleaned.unicodeScalars.append(scalar)
            } else {
                cleaned.append(" ")
            }
        }
        return cleaned.split(separator: " ").joined(separator: " ")
    }

    private static func levenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        if left.isEmpty {
            return right.count
        }
        if right.isEmpty {
            return left.count
        }

        var previous = Array(0...right.count)
        var current = [Int](repeating: 0, count: right.count + 1)
        for i in 1...left.count {
            current[0] = i
            for j in 1...right.count {
                let cost = left[i - 1] == right[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[right.count]
    }
}

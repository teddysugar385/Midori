//
//  SuggestionManager.swift
//  Aidoku
//

import AidokuRunner
import Foundation
import UserNotifications

struct Suggestion: Codable, Hashable, Identifiable {
    let sourceKey: String
    let sourceName: String
    let mangaKey: String
    let title: String
    let cover: String?
    let authors: [String]?
    let description: String?
    let tags: [String]
    let contentRating: UInt8
    let score: Double

    var id: String {
        "\(sourceKey).\(mangaKey)"
    }

    var isNsfw: Bool {
        contentRating == AidokuRunner.ContentRating.nsfw.rawValue
    }

    var manga: AidokuRunner.Manga {
        AidokuRunner.Manga(
            sourceKey: sourceKey,
            key: mangaKey,
            title: title,
            cover: cover,
            authors: authors,
            description: description,
            tags: tags,
            contentRating: AidokuRunner.ContentRating(rawValue: contentRating) ?? .unknown
        )
    }
}

struct SuggestionSnapshot: Codable {
    let suggestions: [Suggestion]
    let profileTags: [String]
    let updatedAt: Date
}

actor SuggestionManager {
    static let shared = SuggestionManager()

    enum RefreshResult {
        case success(SuggestionSnapshot)
        case insufficientHistory
    }

    private struct SourceFetch {
        let source: AidokuRunner.Source
        let entries: [AidokuRunner.Manga]
    }

    private let cacheKey = "Suggestions.cache"
    private let maxSourceResults = 20
    private let maxResults = 160
    private let maxConcurrentSources = 3
    private let maxProfileTags = 10
    private static let historySampleLimit = 50

    func loadCachedSnapshot() -> SuggestionSnapshot? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey) else {
            return nil
        }
        return try? JSONDecoder().decode(SuggestionSnapshot.self, from: data)
    }

    func refresh() async -> RefreshResult {
        let profile = await buildTasteProfile()
        guard !profile.isEmpty else {
            return .insufficientHistory
        }

        let sources = await getEligibleSources()
        let fetched = await fetchCandidates(from: sources, profileTags: profile.map(\.tag))
        let snapshot = buildSnapshot(from: fetched, profile: profile)
        save(snapshot)

        if !snapshot.suggestions.isEmpty {
            await postNotificationIfNeeded(count: snapshot.suggestions.count)
        }
        return .success(snapshot)
    }
}

extension SuggestionManager {
    // Build a local taste profile from the tags of library manga and recently read history.
    private func buildTasteProfile() async -> [(tag: String, count: Int)] {
        let excluded = Set(AppSettings.suggestions.excludedGenres.get().map(Self.normalizeTag))
        let counts: [String: Int] = await CoreDataManager.shared.container.performBackgroundTask { context in
            var counts: [String: Int] = [:]

            for libraryObject in CoreDataManager.shared.getLibraryManga(context: context) {
                for tag in libraryObject.manga?.tags ?? [] {
                    counts[tag, default: 0] += 1
                }
            }

            let history = CoreDataManager.shared.getRecentHistory(
                limit: Self.historySampleLimit,
                offset: 0,
                context: context
            )
            var seenHistory = Set<String>()
            for historyObject in history {
                let key = "\(historyObject.sourceId).\(historyObject.mangaId)"
                guard seenHistory.insert(key).inserted else { continue }
                let mangaObject = historyObject.chapter?.manga ?? CoreDataManager.shared.getManga(
                    mangaId: .init(sourceKey: historyObject.sourceId, mangaKey: historyObject.mangaId),
                    context: context
                )
                for tag in mangaObject?.tags ?? [] {
                    counts[tag, default: 0] += 1
                }
            }
            return counts
        }

        return counts
            .filter { element in
                let trimmed = element.key.trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.isEmpty && !excluded.contains(Self.normalizeTag(trimmed))
            }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value {
                    return lhs.value > rhs.value
                }
                return lhs.key.localizedCaseInsensitiveCompare(rhs.key) == .orderedAscending
            }
            .prefix(maxProfileTags)
            .map { (tag: $0.key, count: $0.value) }
    }

    private func getEligibleSources() async -> [AidokuRunner.Source] {
        var sources = await SourceManager.shared.getLoadedSources(sorted: true)

        if AppSettings.suggestions.includeDisabledSources.get() {
            let loadedKeys = Set(sources.map(\.key))
            let disabledKeys = AppSettings.browse.disabledSources.get().subtracting(loadedKeys)
            if !disabledKeys.isEmpty {
                let sourceData: [SourceObjectData] = await CoreDataManager.shared.container
                    .performBackgroundTask { context in
                        CoreDataManager.shared.getSources(context: context)
                            .map { $0.toData() }
                            .filter { disabledKeys.contains($0.id) }
                    }
                for data in sourceData {
                    if let source = await data.toNewSource() {
                        sources.append(source)
                    }
                }
            }
        }

        let contentRatings = AppSettings.browse.contentRatings.get()
        let selectedLanguages = AppSettings.browse.languages.get()
        let excludeNsfw = AppSettings.suggestions.excludeNsfw.get()

        return sources.filter { source in
            if !contentRatings.contains(source.contentRating) {
                return false
            }
            if excludeNsfw && source.contentRating != .safe {
                return false
            }
            if !selectedLanguages.isEmpty {
                let selected = source.getSelectedLanguages()
                let sourceLanguages = selected.isEmpty ? source.languages : selected
                if !sourceLanguages.isEmpty && !sourceLanguages.contains(where: { selectedLanguages.contains($0) }) {
                    return false
                }
            }
            return true
        }
    }

    private func fetchCandidates(
        from sources: [AidokuRunner.Source],
        profileTags: [String]
    ) async -> [SourceFetch] {
        guard !sources.isEmpty else {
            return []
        }

        var results: [SourceFetch] = []
        await withTaskGroup(of: SourceFetch.self) { group in
            let initialCount = min(maxConcurrentSources, sources.count)
            for source in sources.prefix(initialCount) {
                group.addTask {
                    await self.fetchSourceCandidates(from: source, profileTags: profileTags)
                }
            }

            var nextIndex = initialCount
            while let result = await group.next() {
                if !result.entries.isEmpty {
                    results.append(result)
                }
                if nextIndex < sources.count {
                    let source = sources[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await self.fetchSourceCandidates(from: source, profileTags: profileTags)
                    }
                }
            }
        }
        return results
    }

    private func fetchSourceCandidates(
        from source: AidokuRunner.Source,
        profileTags: [String]
    ) async -> SourceFetch {
        let availableFilters = (try? await source.getSearchFilters()) ?? []
        var filters: [FilterValue] = []

        if let sortFilter = preferredSortFilter(from: availableFilters) {
            filters.append(sortFilter)
        }
        for tag in profileTags {
            if let tagFilter = matchingTagFilter(for: source, tag: tag, filters: availableFilters) {
                filters.append(tagFilter)
                break
            }
        }

        let result = try? await source.getSearchMangaList(query: nil, page: 1, filters: filters)
        let entries = Array((result?.entries ?? []).prefix(maxSourceResults))
        return SourceFetch(source: source, entries: entries)
    }

    private func preferredSortFilter(from filters: [AidokuRunner.Filter]) -> FilterValue? {
        let keywords = ["updated", "newest", "recent", "latest", "popularity", "popular", "rating", "score"]
        for filter in filters {
            guard case let .sort(_, options, _) = filter.value else { continue }
            for keyword in keywords {
                if let index = options.firstIndex(where: { $0.lowercased().contains(keyword) }) {
                    return .sort(.init(id: filter.id, index: index, ascending: false))
                }
            }
            return nil
        }
        return nil
    }

    private func matchingTagFilter(
        for source: AidokuRunner.Source,
        tag: String,
        filters: [AidokuRunner.Filter]
    ) -> FilterValue? {
        if let filter = source.matchingGenreFilter(for: tag) {
            return filter
        }

        let normalized = Self.normalizeTag(tag)
        for filter in filters {
            switch filter.value {
                case let .multiselect(value):
                    if let index = value.options.firstIndex(where: { Self.normalizeTag($0) == normalized }) {
                        let id = value.ids?[safe: index] ?? value.options[index]
                        return .multiselect(id: filter.id, included: [id], excluded: [])
                    }
                case let .select(value):
                    if let index = value.options.firstIndex(where: { Self.normalizeTag($0) == normalized }) {
                        let id = value.ids?[safe: index] ?? value.options[index]
                        return .select(id: filter.id, value: id)
                    }
                default:
                    continue
            }
        }
        return nil
    }

    private func buildSnapshot(
        from fetched: [SourceFetch],
        profile: [(tag: String, count: Int)]
    ) -> SuggestionSnapshot {
        let excluded = Set(AppSettings.suggestions.excludedGenres.get().map(Self.normalizeTag))
        let excludeNsfw = AppSettings.suggestions.excludeNsfw.get()
        var suggestions: [Suggestion] = []
        var seenKeys = Set<String>()

        for fetch in fetched {
            let source = fetch.source
            for manga in fetch.entries {
                let id = "\(source.key).\(manga.key)"
                guard seenKeys.insert(id).inserted else { continue }

                let tags = manga.tags ?? []
                if excludeNsfw && manga.contentRating == .nsfw {
                    continue
                }
                if tags.contains(where: { excluded.contains(Self.normalizeTag($0)) }) {
                    continue
                }

                suggestions.append(
                    Suggestion(
                        sourceKey: source.key,
                        sourceName: source.name,
                        mangaKey: manga.key,
                        title: manga.title,
                        cover: manga.cover,
                        authors: manga.authors,
                        description: manga.description,
                        tags: tags,
                        contentRating: manga.contentRating.rawValue,
                        score: score(tags: tags, profile: profile)
                    )
                )
            }
        }

        suggestions.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        return SuggestionSnapshot(
            suggestions: Array(suggestions.prefix(maxResults)),
            profileTags: profile.map(\.tag),
            updatedAt: Date()
        )
    }

    private func score(tags: [String], profile: [(tag: String, count: Int)]) -> Double {
        let tagSet = Set(tags.map(Self.normalizeTag))
        var weight = 0
        var totalWeight = 0
        for (index, element) in profile.enumerated() {
            let positionWeight = profile.count - index
            totalWeight += positionWeight
            if tagSet.contains(Self.normalizeTag(element.tag)) {
                weight += positionWeight
            }
        }
        guard totalWeight > 0 else { return 0 }
        let relevance = Double(weight) / Double(totalWeight)
        return relevance * relevance
    }

    private func save(_ snapshot: SuggestionSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: cacheKey)
    }

    private func postNotificationIfNeeded(count: Int) async {
        guard count > 0, AppSettings.suggestions.notifications.get() else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional
        else { return }

        let content = UNMutableNotificationContent()
        content.title = NSLocalizedString("SUGGESTIONS_READY")
        content.body = String(format: NSLocalizedString("SUGGESTIONS_READY_TEXT"), count)
        content.sound = .default
        content.threadIdentifier = "suggestions"
        content.userInfo = ["suggestions": true]

        let request = UNNotificationRequest(
            identifier: "suggestions.\(Int(Date.now.timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }

    private static func normalizeTag(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

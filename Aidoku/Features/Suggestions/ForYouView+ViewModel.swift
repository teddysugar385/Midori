//
//  ForYouView+ViewModel.swift
//  Aidoku
//

import AidokuRunner
import Combine
import Foundation

extension ForYouView {
    @MainActor
    class ViewModel: ObservableObject {
        enum RatingFilter {
            case all
            case sfw
            case nsfw
        }

        struct SourceFilterOption: Identifiable, Hashable {
            let key: String
            let name: String

            var id: String { key }
        }

        static let pageSize = 30

        @Published var enabled = AppSettings.suggestions.enabled.get()
        @Published var snapshot: SuggestionSnapshot?
        @Published var loading = false
        @Published var insufficientHistory = false
        @Published var selectedTags: Set<String> = []
        @Published var ratingFilter: RatingFilter = .all
        @Published var selectedSources: Set<String> = []
        @Published var visibleCount = pageSize
        @Published var bookmarkedKeys: Set<String> = []
        @Published var sourceCache: [String: AidokuRunner.Source] = [:]

        private var hasLoaded = false

        var suggestions: [Suggestion] {
            snapshot?.suggestions ?? []
        }

        var availableTags: [String] {
            var counts: [String: Int] = [:]
            var display: [String: String] = [:]
            for suggestion in suggestions {
                for tag in suggestion.tags {
                    let key = tag.lowercased()
                    counts[key, default: 0] += 1
                    display[key] = display[key] ?? tag
                }
            }
            return counts
                .sorted { lhs, rhs in
                    if lhs.value != rhs.value {
                        return lhs.value > rhs.value
                    }
                    return lhs.key < rhs.key
                }
                .prefix(8)
                .compactMap { display[$0.key] }
        }

        var availableSources: [SourceFilterOption] {
            var names: [String: String] = [:]
            for suggestion in suggestions where names[suggestion.sourceKey] == nil {
                names[suggestion.sourceKey] = suggestion.sourceName
            }
            return names
                .map { SourceFilterOption(key: $0.key, name: $0.value) }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }

        var hasNsfwSuggestions: Bool {
            suggestions.contains(where: \.isNsfw)
        }

        var filteredSuggestions: [Suggestion] {
            let normalizedSelectedTags = Set(selectedTags.map { $0.lowercased() })
            return suggestions.filter { suggestion in
                if ratingFilter == .sfw && suggestion.isNsfw {
                    return false
                }
                if ratingFilter == .nsfw && !suggestion.isNsfw {
                    return false
                }
                if !selectedSources.isEmpty && !selectedSources.contains(suggestion.sourceKey) {
                    return false
                }
                if !normalizedSelectedTags.isEmpty {
                    let tags = Set(suggestion.tags.map { $0.lowercased() })
                    if !tags.contains(where: { normalizedSelectedTags.contains($0) }) {
                        return false
                    }
                }
                return true
            }
        }

        var pagedSuggestions: [Suggestion] {
            Array(filteredSuggestions.prefix(visibleCount))
        }

        var hasMore: Bool {
            visibleCount < filteredSuggestions.count
        }
    }
}

extension ForYouView.ViewModel {
    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        hasLoaded = true

        enabled = AppSettings.suggestions.enabled.get()
        guard enabled else { return }

        if let cached = await SuggestionManager.shared.loadCachedSnapshot() {
            apply(cached)
            await loadBookmarks()
            await loadSources()
        } else {
            await refresh()
        }
    }

    func refresh() async {
        guard !loading else { return }
        guard AppSettings.suggestions.enabled.get() else {
            enabled = false
            snapshot = nil
            return
        }

        loading = true
        defer { loading = false }

        switch await SuggestionManager.shared.refresh() {
            case .success(let snapshot):
                insufficientHistory = false
                apply(snapshot)
                await loadBookmarks()
                await loadSources()
            case .insufficientHistory:
                insufficientHistory = true
                snapshot = nil
        }
    }

    func settingsChanged() async {
        let newValue = AppSettings.suggestions.enabled.get()
        let wasEnabled = enabled
        enabled = newValue

        guard newValue else {
            snapshot = nil
            insufficientHistory = false
            return
        }

        if !wasEnabled || (snapshot == nil && !insufficientHistory) {
            hasLoaded = true
            if let cached = await SuggestionManager.shared.loadCachedSnapshot() {
                apply(cached)
                await loadBookmarks()
                await loadSources()
            } else {
                await refresh()
            }
        }
    }

    private func apply(_ snapshot: SuggestionSnapshot) {
        self.snapshot = snapshot
        visibleCount = Self.pageSize
        pruneFilters(for: snapshot)
    }

    private func pruneFilters(for snapshot: SuggestionSnapshot) {
        let sourceKeys = Set(snapshot.suggestions.map(\.sourceKey))
        selectedSources = selectedSources.intersection(sourceKeys)

        let tags = Set(snapshot.suggestions.flatMap(\.tags).map { $0.lowercased() })
        selectedTags = selectedTags.filter { tags.contains($0.lowercased()) }

        if ratingFilter == .nsfw && !snapshot.suggestions.contains(where: \.isNsfw) {
            ratingFilter = .all
        }
    }

    func toggleTag(_ tag: String) {
        if selectedTags.contains(tag) {
            selectedTags.remove(tag)
        } else {
            selectedTags.insert(tag)
        }
        visibleCount = Self.pageSize
    }

    func toggleSource(_ sourceKey: String) {
        if selectedSources.contains(sourceKey) {
            selectedSources.remove(sourceKey)
        } else {
            selectedSources.insert(sourceKey)
        }
        visibleCount = Self.pageSize
    }

    func toggleRatingFilter(_ filter: RatingFilter) {
        ratingFilter = ratingFilter == filter ? .all : filter
        visibleCount = Self.pageSize
    }

    func loadMore() {
        guard hasMore else { return }
        visibleCount += Self.pageSize
    }

    func loadBookmarks() async {
        guard let snapshot else { return }
        let identifiers: [MangaIdentifier] = snapshot.suggestions.map {
            MangaIdentifier(sourceKey: $0.sourceKey, mangaKey: $0.mangaKey)
        }
        let keys: Set<String> = await CoreDataManager.shared.container.performBackgroundTask { context in
            var result = Set<String>()
            for identifier in identifiers where CoreDataManager.shared.hasLibraryManga(
                mangaId: identifier,
                context: context
            ) {
                result.insert("\(identifier.sourceKey).\(identifier.mangaKey)")
            }
            return result
        }
        bookmarkedKeys = keys
    }

    func loadSources() async {
        var cache: [String: AidokuRunner.Source] = [:]
        for sourceKey in Set(suggestions.map(\.sourceKey)) {
            if let source = await SourceManager.shared.source(for: sourceKey) {
                cache[sourceKey] = source
            }
        }
        sourceCache = cache
    }
}

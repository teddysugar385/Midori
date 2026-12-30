//
//  ForYouView.swift
//  Aidoku
//

import AidokuRunner
import SwiftUI

struct ForYouView: View {
    @StateObject private var viewModel = ViewModel()

    @EnvironmentObject private var path: NavigationCoordinator

    var body: some View {
        GeometryReader { geometry in
            content(width: geometry.size.width)
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(NSLocalizedString("FOR_YOU"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await viewModel.refresh()
                    }
                } label: {
                    if viewModel.loading {
                        ProgressView()
                            .progressViewStyle(.circular)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(viewModel.loading || !viewModel.enabled)
                .accessibilityLabel(NSLocalizedString("REFRESH"))
            }
        }
        .task {
            await viewModel.loadIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .init(AppSettings.suggestions.enabled.key))) { _ in
            Task {
                await viewModel.settingsChanged()
            }
        }
    }
}

extension ForYouView {
    @ViewBuilder
    private func content(width: CGFloat) -> some View {
        if !viewModel.enabled {
            unavailableState(
                title: NSLocalizedString("FOR_YOU_DISABLED_TITLE"),
                text: NSLocalizedString("FOR_YOU_DISABLED_TEXT")
            )
        } else if viewModel.loading && viewModel.snapshot == nil {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.insufficientHistory {
            unavailableState(
                title: NSLocalizedString("FOR_YOU_EMPTY_TITLE"),
                text: NSLocalizedString("FOR_YOU_EMPTY_TEXT")
            )
        } else if viewModel.suggestions.isEmpty {
            unavailableState(
                title: NSLocalizedString("FOR_YOU_NO_RESULTS_TITLE"),
                text: NSLocalizedString("FOR_YOU_NO_RESULTS_TEXT")
            )
        } else {
            ScrollView {
                VStack(spacing: 12) {
                    quickFilters
                    if viewModel.filteredSuggestions.isEmpty {
                        unavailableState(
                            title: NSLocalizedString("FOR_YOU_FILTER_EMPTY_TITLE"),
                            text: NSLocalizedString("FOR_YOU_FILTER_EMPTY_TEXT")
                        )
                        .frame(minHeight: 300)
                    } else {
                        grid(width: width)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .refreshable {
                await viewModel.refresh()
            }
        }
    }

    private func unavailableState(title: String, text: String) -> some View {
        UnavailableView(
            title,
            systemImage: "sparkles",
            description: Text(text)
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var quickFilters: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(
                        title: NSLocalizedString("SFW"),
                        isSelected: viewModel.ratingFilter == .sfw
                    ) {
                        viewModel.toggleRatingFilter(.sfw)
                    }
                    if viewModel.hasNsfwSuggestions && !AppSettings.suggestions.excludeNsfw.get() {
                        chip(
                            title: NSLocalizedString("NSFW"),
                            isSelected: viewModel.ratingFilter == .nsfw
                        ) {
                            viewModel.toggleRatingFilter(.nsfw)
                        }
                    }
                    Divider()
                        .frame(height: 20)
                    ForEach(viewModel.availableTags, id: \.self) { tag in
                        chip(
                            title: tag,
                            isSelected: viewModel.selectedTags.contains(tag)
                        ) {
                            viewModel.toggleTag(tag)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            if viewModel.availableSources.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(viewModel.availableSources) { source in
                            chip(
                                title: source.name,
                                isSelected: viewModel.selectedSources.contains(source.key)
                            ) {
                                viewModel.toggleSource(source.key)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private func chip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout)
                .lineLimit(1)
                .padding(.vertical, 6)
                .padding(.horizontal, 12)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background(
                    isSelected
                        ? Color.accentColor
                        : Color(uiColor: .secondarySystemBackground)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func grid(width: CGFloat) -> some View {
        let perRow = OldMangaCollectionViewController.getGridItemsPerRow(
            containerWidth: width,
            isLandscape: Self.isLandscape,
            layout: AppSettings.appearance.layout.get()
        )
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: HomeGridView.spacing),
            count: max(1, perRow)
        )
        return VStack(spacing: 12) {
            LazyVGrid(columns: columns, spacing: HomeGridView.spacing) {
                ForEach(viewModel.pagedSuggestions) { suggestion in
                    mangaItem(suggestion)
                }
            }
            if viewModel.hasMore {
                ProgressView()
                    .padding(.vertical, 8)
                    .onAppear {
                        viewModel.loadMore()
                    }
            }
        }
        .padding(.horizontal)
    }

    private func mangaItem(_ suggestion: Suggestion) -> some View {
        let source = viewModel.sourceCache[suggestion.sourceKey]
        return Button {
            path.push(
                MangaViewController(
                    source: source,
                    manga: suggestion.manga,
                    parent: path.rootViewController
                )
            )
        } label: {
            MangaGridItem(
                source: source,
                title: suggestion.title,
                coverImage: suggestion.cover ?? "",
                bookmarked: viewModel.bookmarkedKeys.contains(suggestion.id)
            )
        }
        .buttonStyle(MangaGridButtonStyle())
    }

    private static var isLandscape: Bool {
        let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        let orientation = if #available(iOS 16.0, *) {
            scene?.effectiveGeometry.interfaceOrientation
        } else {
            scene?.interfaceOrientation
        }
        return orientation?.isLandscape ?? false
    }
}

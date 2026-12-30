//
//  FindAlternativesView.swift
//  Aidoku
//

import AidokuRunner
import SwiftUI

struct FindAlternativesView: View {
    let targets: [AlternativeTarget]

    @StateObject private var viewModel = ViewModel()
    @State private var pendingSelection: PendingSelection?

    @EnvironmentObject private var path: NavigationCoordinator

    struct PendingSelection: Identifiable {
        let target: AlternativeTarget
        let originalSourceName: String
        let candidate: AlternativeCandidate

        var id: String {
            "\(target.id).\(candidate.id)"
        }
    }

    var body: some View {
        List {
            ForEach(viewModel.results) { result in
                Section {
                    if let candidates = result.candidates {
                        if candidates.isEmpty {
                            Text(NSLocalizedString("ALTERNATIVES_NONE"))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(candidates) { candidate in
                                candidateRow(
                                    target: result.target,
                                    originalSourceName: result.originalSourceName,
                                    candidate: candidate
                                )
                            }
                        }
                    } else {
                        HStack(spacing: 10) {
                            ProgressView()
                                .progressViewStyle(.circular)
                            Text(NSLocalizedString("ALTERNATIVES_SEARCHING"))
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.target.manga.title)
                            .font(.subheadline.weight(.semibold))
                            .textCase(nil)
                        Text(result.originalSourceName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(NSLocalizedString("ALTERNATIVES"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.start(targets: targets)
        }
        .alert(
            NSLocalizedString("ALTERNATIVES_CONFIRM_TITLE"),
            isPresented: Binding(
                get: { pendingSelection != nil },
                set: { if !$0 { pendingSelection = nil } }
            ),
            presenting: pendingSelection
        ) { selection in
            Button(NSLocalizedString("CANCEL"), role: .cancel) {
                pendingSelection = nil
            }
            Button(NSLocalizedString("REPLACE")) {
                migrate(selection: selection)
            }
        } message: { selection in
            Text(confirmMessage(selection: selection))
        }
    }
}

extension FindAlternativesView {
    private func candidateRow(
        target: AlternativeTarget,
        originalSourceName: String,
        candidate: AlternativeCandidate
    ) -> some View {
        let source = SourceManager.shared.store.source(for: candidate.manga.sourceKey)
        return Button {
            pendingSelection = PendingSelection(
                target: target,
                originalSourceName: originalSourceName,
                candidate: candidate
            )
        } label: {
            HStack(spacing: 12) {
                MangaCoverView(
                    source: source,
                    coverImage: candidate.manga.cover ?? "",
                    width: 46,
                    height: 66
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(candidate.manga.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if let authors = candidate.manga.authors, !authors.isEmpty {
                        Text(authors.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 5) {
                        SourceIconView(
                            sourceId: candidate.manga.sourceKey,
                            imageUrl: source?.imageUrl,
                            iconSize: 16
                        )
                        Text(candidate.sourceName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Text(String(format: NSLocalizedString("ALTERNATIVES_SCORE"), candidate.matchPercent))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SelectHighlightButtonStyle())
        .disabled(viewModel.applyingTargetID != nil)
    }

    private func confirmMessage(selection: PendingSelection) -> String {
        String(
            format: NSLocalizedString("ALTERNATIVES_CONFIRM_TEXT"),
            selection.target.manga.title,
            selection.originalSourceName,
            selection.candidate.manga.title,
            selection.candidate.sourceName
        )
    }

    private func migrate(selection: PendingSelection) {
        pendingSelection = nil
        Task {
            await viewModel.apply(target: selection.target, candidate: selection.candidate)
            if viewModel.results.isEmpty {
                path.dismiss()
            }
        }
    }
}

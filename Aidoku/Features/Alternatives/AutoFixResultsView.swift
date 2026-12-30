//
//  AutoFixResultsView.swift
//  Aidoku
//

import AidokuRunner
import SwiftUI

struct AutoFixResultsView: View {
    @ObservedObject private var manager = AutoFixManager.shared
    @State private var pendingResult: AutoFixResult?

    var body: some View {
        Group {
            if manager.results.isEmpty && manager.hasScanned && !manager.isScanning {
                UnavailableView(
                    NSLocalizedString("AUTOFIX_NO_FIXES"),
                    systemImage: "checkmark.circle",
                    description: Text(NSLocalizedString("AUTOFIX_NO_FIXES_TEXT"))
                )
            } else {
                List {
                    if manager.isScanning {
                        Section {
                            HStack(spacing: 12) {
                                ProgressView()
                                    .progressViewStyle(.circular)
                                Text(scanningText)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !manager.results.isEmpty {
                        Section {
                            ForEach(manager.results) { result in
                                row(for: result)
                            }
                        } header: {
                            Text(NSLocalizedString("AUTOFIX_FOUND"))
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle(NSLocalizedString("AUTOFIX_LIBRARY"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    manager.startScan()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(manager.isScanning)
                .accessibilityLabel(NSLocalizedString("REFRESH"))
            }
        }
        .task {
            if !manager.hasScanned && !manager.isScanning && manager.results.isEmpty {
                manager.startScan()
            }
        }
        .alert(
            NSLocalizedString("ALTERNATIVES_CONFIRM_TITLE"),
            isPresented: Binding(
                get: { pendingResult != nil },
                set: { if !$0 { pendingResult = nil } }
            ),
            presenting: pendingResult
        ) { result in
            Button(NSLocalizedString("CANCEL"), role: .cancel) {
                pendingResult = nil
            }
            Button(NSLocalizedString("REPLACE")) {
                pendingResult = nil
                Task {
                    await manager.apply(result)
                }
            }
        } message: { result in
            Text(confirmMessage(for: result))
        }
    }
}

extension AutoFixResultsView {
    private var scanningText: String {
        if manager.totalCount > 0 {
            return String(
                format: NSLocalizedString("AUTOFIX_SCANNING"),
                manager.scannedCount,
                manager.totalCount
            )
        }
        return NSLocalizedString("AUTOFIX_PREPARING")
    }

    private func row(for result: AutoFixResult) -> some View {
        let originalSource = SourceManager.shared.store.source(for: result.target.manga.sourceKey)
        let candidateSource = SourceManager.shared.store.source(for: result.candidate.manga.sourceKey)
        let isApplying = manager.applyingIDs.contains(result.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    MangaCoverView(
                        source: originalSource,
                        coverImage: result.target.manga.cover ?? "",
                        width: 44,
                        height: 62
                    )
                    Text(result.target.manga.title)
                        .font(.footnote.weight(.medium))
                        .lineLimit(2)
                    Text(result.originalSourceName ?? result.target.manga.sourceKey)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                    .padding(.top, 24)

                VStack(alignment: .leading, spacing: 4) {
                    MangaCoverView(
                        source: candidateSource,
                        coverImage: result.candidate.manga.cover ?? "",
                        width: 44,
                        height: 62
                    )
                    Text(result.candidate.manga.title)
                        .font(.footnote.weight(.medium))
                        .lineLimit(2)
                    HStack(spacing: 4) {
                        SourceIconView(
                            sourceId: result.candidate.manga.sourceKey,
                            imageUrl: candidateSource?.imageUrl,
                            iconSize: 16
                        )
                        Text(result.candidate.sourceName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                Text(reasonText(for: result.target.reason))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: NSLocalizedString("ALTERNATIVES_SCORE"), result.candidate.matchPercent))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                Button {
                    pendingResult = result
                } label: {
                    if isApplying {
                        ProgressView()
                            .progressViewStyle(.circular)
                    } else {
                        Text(NSLocalizedString("APPLY"))
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!manager.applyingIDs.isEmpty)
            }
        }
        .padding(.vertical, 2)
    }

    private func reasonText(for reason: AlternativeTarget.Reason) -> String {
        switch reason {
            case .sourceMissing:
                return NSLocalizedString("AUTOFIX_SOURCE_MISSING")
            case .sourceFailing:
                return NSLocalizedString("AUTOFIX_SOURCE_FAILING")
            case .manual:
                return ""
        }
    }

    private func confirmMessage(for result: AutoFixResult) -> String {
        String(
            format: NSLocalizedString("ALTERNATIVES_CONFIRM_TEXT"),
            result.target.manga.title,
            result.originalSourceName ?? result.target.manga.sourceKey,
            result.candidate.manga.title,
            result.candidate.sourceName
        )
    }
}

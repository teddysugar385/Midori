//
//  ExcludedGenresView.swift
//  Aidoku
//

import SwiftUI

struct ExcludedGenresView: View {
    @State private var allGenres: [String] = []
    @State private var excluded: Set<String> = []

    var body: some View {
        List {
            Section {
                if allGenres.isEmpty {
                    Text(NSLocalizedString("EXCLUDED_GENRES_EMPTY"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(allGenres, id: \.self) { genre in
                        Button {
                            toggle(genre)
                        } label: {
                            HStack {
                                Text(genre)
                                Spacer()
                                if isExcluded(genre) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(.primary)
                    }
                }
            } footer: {
                Text(NSLocalizedString("EXCLUDED_GENRES_TEXT"))
            }
        }
        .navigationTitle(NSLocalizedString("EXCLUDED_GENRES"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddPrompt()
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .task {
            await loadGenres()
        }
    }
}

extension ExcludedGenresView {
    func loadGenres() async {
        excluded = Set(AppSettings.suggestions.excludedGenres.get())

        let tags: [String] = await CoreDataManager.shared.container.performBackgroundTask { context in
            var result: [String] = []
            for libraryObject in CoreDataManager.shared.getLibraryManga(context: context) {
                result += libraryObject.manga?.tags ?? []
            }
            let history = CoreDataManager.shared.getRecentHistory(limit: 200, offset: 0, context: context)
            for historyObject in history {
                let mangaObject = historyObject.chapter?.manga ?? CoreDataManager.shared.getManga(
                    mangaId: .init(sourceKey: historyObject.sourceId, mangaKey: historyObject.mangaId),
                    context: context
                )
                result += mangaObject?.tags ?? []
            }
            return result
        }

        var seen = Set<String>()
        var combined: [String] = []
        for tag in tags + excluded.sorted() {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            combined.append(trimmed)
        }
        allGenres = combined.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func isExcluded(_ genre: String) -> Bool {
        let normalized = genre.lowercased()
        return excluded.contains(where: { $0.lowercased() == normalized })
    }

    func toggle(_ genre: String) {
        if isExcluded(genre) {
            let normalized = genre.lowercased()
            excluded = excluded.filter { $0.lowercased() != normalized }
        } else {
            excluded.insert(genre)
        }
        save()
    }

    func save() {
        AppSettings.suggestions.excludedGenres.set(
            excluded.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        )
    }

    func showAddPrompt() {
        var alertTextField: UITextField?
        UIApplication.shared.appDelegate?.presentAlert(
            title: NSLocalizedString("ADD_GENRE"),
            message: NSLocalizedString("ADD_GENRE_TEXT"),
            actions: [
                UIAlertAction(title: NSLocalizedString("CANCEL"), style: .cancel),
                UIAlertAction(title: NSLocalizedString("OK"), style: .default) { _ in
                    guard
                        let text = alertTextField?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                        !text.isEmpty
                    else { return }
                    addGenre(text)
                }
            ],
            textFieldHandlers: [
                { textField in
                    textField.placeholder = NSLocalizedString("GENRE_NAME")
                    textField.autocorrectionType = .no
                    textField.returnKeyType = .done
                    alertTextField = textField
                }
            ],
            textFieldDisablesLastActionWhenEmpty: true
        )
    }

    func addGenre(_ genre: String) {
        if !allGenres.contains(where: { $0.localizedCaseInsensitiveCompare(genre) == .orderedSame }) {
            allGenres.append(genre)
            allGenres.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
        excluded.insert(genre)
        save()
    }
}

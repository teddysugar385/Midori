//
//  SuggestionsSettings.swift
//  Aidoku
//

struct SuggestionsSettings: Sendable {
    var keys: [any SettingsDefault] {
        [
            enabled,
            excludeNsfw,
            includeDisabledSources,
            notifications,
            excludedGenres
        ]
    }

    let enabled = SettingsKey<Bool>("Suggestions.enabled", default: true)
    let excludeNsfw = SettingsKey<Bool>("Suggestions.excludeNsfw", default: false)
    let includeDisabledSources = SettingsKey<Bool>("Suggestions.includeDisabledSources", default: false)
    let notifications = SettingsKey<Bool>("Suggestions.notifications", default: false)
    let excludedGenres = SettingsKey<[String]>("Suggestions.excludedGenres", default: [])
}

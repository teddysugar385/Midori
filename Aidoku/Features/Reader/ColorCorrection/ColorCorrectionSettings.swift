//
//  ColorCorrectionSettings.swift
//  Aidoku
//

import Foundation

struct ColorCorrectionSettings: Codable, Hashable {
    var brightness: Double = 0
    var contrast: Double = 1
    var invertColors = false
    var grayscale = false
    var warmTint: Double = 0

    static let brightnessRange: ClosedRange<Double> = -0.5...0.5
    static let contrastRange: ClosedRange<Double> = 0.5...1.5
    static let warmTintRange: ClosedRange<Double> = 0...1

    var isDefault: Bool {
        abs(brightness) < 0.0001
            && abs(contrast - 1) < 0.0001
            && !invertColors
            && !grayscale
            && abs(warmTint) < 0.0001
    }
}

enum ColorCorrectionStore {
    /// Settings page key used to open the color correction screen.
    static let pageKey = "Reader.colorCorrection"

    private enum Keys {
        static let brightness = "Reader.colorFilter.brightness"
        static let contrast = "Reader.colorFilter.contrast"
        static let invert = "Reader.colorFilter.invert"
        static let grayscale = "Reader.colorFilter.grayscale"
        static let warmTint = "Reader.colorFilter.warmTint"
    }

    private static func overrideKey(for mangaId: MangaIdentifier) -> String {
        "Reader.colorFilter.override.\(mangaId)"
    }

    // MARK: - Global Settings

    static func globalSettings() -> ColorCorrectionSettings {
        let defaults = UserDefaults.standard
        var settings = ColorCorrectionSettings()
        if defaults.object(forKey: Keys.brightness) != nil {
            settings.brightness = defaults.double(forKey: Keys.brightness)
        }
        if defaults.object(forKey: Keys.contrast) != nil {
            settings.contrast = defaults.double(forKey: Keys.contrast)
        }
        settings.invertColors = defaults.bool(forKey: Keys.invert)
        settings.grayscale = defaults.bool(forKey: Keys.grayscale)
        if defaults.object(forKey: Keys.warmTint) != nil {
            settings.warmTint = defaults.double(forKey: Keys.warmTint)
        }
        return settings
    }

    static func setGlobalSettings(_ settings: ColorCorrectionSettings) {
        let defaults = UserDefaults.standard
        defaults.set(settings.brightness, forKey: Keys.brightness)
        defaults.set(settings.contrast, forKey: Keys.contrast)
        defaults.set(settings.invertColors, forKey: Keys.invert)
        defaults.set(settings.grayscale, forKey: Keys.grayscale)
        defaults.set(settings.warmTint, forKey: Keys.warmTint)
        postChange()
    }

    // MARK: - Per-Manga Override

    static func overrideSettings(for mangaId: MangaIdentifier) -> ColorCorrectionSettings? {
        guard let data = UserDefaults.standard.data(forKey: overrideKey(for: mangaId)) else {
            return nil
        }
        return try? JSONDecoder().decode(ColorCorrectionSettings.self, from: data)
    }

    static func hasOverride(for mangaId: MangaIdentifier) -> Bool {
        overrideSettings(for: mangaId) != nil
    }

    static func setOverride(_ settings: ColorCorrectionSettings?, for mangaId: MangaIdentifier) {
        let defaults = UserDefaults.standard
        if let settings, let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: overrideKey(for: mangaId))
        } else {
            defaults.removeObject(forKey: overrideKey(for: mangaId))
        }
        postChange()
    }

    static func effectiveSettings(for mangaId: MangaIdentifier?) -> ColorCorrectionSettings {
        if let mangaId, let override = overrideSettings(for: mangaId) {
            return override
        }
        return globalSettings()
    }

    private static func postChange() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .readerColorCorrection, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .readerColorCorrection, object: nil)
            }
        }
    }
}

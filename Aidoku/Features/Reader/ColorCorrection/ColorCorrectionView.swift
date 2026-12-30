//
//  ColorCorrectionView.swift
//  Aidoku
//

import SwiftUI

struct ColorCorrectionView: View {
    let mangaId: MangaIdentifier?
    let previewImage: UIImage?

    @State private var settings: ColorCorrectionSettings
    @State private var overrideEnabled: Bool
    @State private var previewSource: UIImage?
    @State private var previewOutput: UIImage?

    private struct PreviewRequest: Hashable {
        let settings: ColorCorrectionSettings
        let sourceReady: Bool
    }

    init(mangaId: MangaIdentifier?, previewImage: UIImage?) {
        self.mangaId = mangaId
        self.previewImage = previewImage
        if let mangaId, let override = ColorCorrectionStore.overrideSettings(for: mangaId) {
            _settings = State(initialValue: override)
            _overrideEnabled = State(initialValue: true)
        } else {
            _settings = State(initialValue: ColorCorrectionStore.globalSettings())
            _overrideEnabled = State(initialValue: false)
        }
    }

    var body: some View {
        List {
            if mangaId != nil {
                Section {
                    Toggle(NSLocalizedString("COLOR_CORRECTION_OVERRIDE"), isOn: $overrideEnabled)
                        .onChange(of: overrideEnabled) { enabled in
                            overrideChanged(enabled)
                        }
                    if overrideEnabled {
                        Button(NSLocalizedString("RESET_TO_GLOBAL")) {
                            overrideEnabled = false
                        }
                    }
                } footer: {
                    Text(NSLocalizedString("COLOR_CORRECTION_OVERRIDE_TEXT"))
                }
            }

            Section(NSLocalizedString("COLOR_CORRECTION_PREVIEW")) {
                preview
            }

            Section {
                sliderRow(
                    title: NSLocalizedString("BRIGHTNESS"),
                    value: $settings.brightness,
                    range: ColorCorrectionSettings.brightnessRange
                )
                sliderRow(
                    title: NSLocalizedString("CONTRAST"),
                    value: $settings.contrast,
                    range: ColorCorrectionSettings.contrastRange
                )
                Toggle(NSLocalizedString("INVERT_COLORS"), isOn: $settings.invertColors)
                Toggle(NSLocalizedString("GRAYSCALE"), isOn: $settings.grayscale)
                sliderRow(
                    title: NSLocalizedString("WARM_BOOK_TINT"),
                    value: $settings.warmTint,
                    range: ColorCorrectionSettings.warmTintRange
                )
            }
        }
        .navigationTitle(NSLocalizedString("COLOR_CORRECTION"))
        .onChange(of: settings) { newValue in
            save(newValue)
        }
        .task {
            guard previewSource == nil else { return }
            let image = previewImage
            let source = await Task.detached(priority: .userInitiated) {
                Self.makePreviewSource(from: image)
            }.value
            previewSource = source
        }
        .task(id: PreviewRequest(settings: settings, sourceReady: previewSource != nil)) {
            guard let source = previewSource else { return }
            if settings.isDefault {
                previewOutput = source
                return
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled else { return }
            let currentSettings = settings
            let rendered = await Task.detached(priority: .userInitiated) {
                ColorCorrectionRenderer.shared.filteredImage(source, settings: currentSettings)
            }.value
            guard !Task.isCancelled else { return }
            previewOutput = rendered
        }
    }

    @ViewBuilder
    private var preview: some View {
        if let image = previewOutput ?? previewSource {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 320)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel(NSLocalizedString("COLOR_CORRECTION_PREVIEW"))
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 160)
        }
    }

    private func sliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: 0.01)
        }
        .padding(.vertical, 2)
    }
}

extension ColorCorrectionView {
    private func save(_ newSettings: ColorCorrectionSettings) {
        if let mangaId, overrideEnabled {
            ColorCorrectionStore.setOverride(newSettings, for: mangaId)
        } else {
            ColorCorrectionStore.setGlobalSettings(newSettings)
        }
    }

    private func overrideChanged(_ enabled: Bool) {
        guard let mangaId else { return }
        if enabled {
            ColorCorrectionStore.setOverride(settings, for: mangaId)
        } else {
            ColorCorrectionStore.setOverride(nil, for: mangaId)
            let global = ColorCorrectionStore.globalSettings()
            if settings != global {
                settings = global
            }
        }
    }

    private static func makePreviewSource(from image: UIImage?) -> UIImage {
        if let image, let downsampled = downsample(image, maxDimension: 700) {
            return downsampled
        }
        return makeSamplePage()
    }

    private static func downsample(_ image: UIImage, maxDimension: CGFloat) -> UIImage? {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }

        let ratio = min(1, maxDimension / max(pixelWidth, pixelHeight))
        let targetSize = CGSize(
            width: max(1, floor(image.size.width * ratio)),
            height: max(1, floor(image.size.height * ratio))
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    private static func makeSamplePage() -> UIImage {
        let size = CGSize(width: 420, height: 560)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cgContext = context.cgContext

            UIColor(white: 0.97, alpha: 1).setFill()
            cgContext.fill(CGRect(origin: .zero, size: size))

            UIColor(white: 0.12, alpha: 1).setFill()
            cgContext.fill(CGRect(x: 28, y: 32, width: 240, height: 28))
            UIColor(white: 0.45, alpha: 1).setFill()
            cgContext.fill(CGRect(x: 28, y: 72, width: 150, height: 12))

            let swatchSize: CGFloat = 74
            let tones: [CGFloat] = [0.05, 0.35, 0.65, 0.95]
            for (index, tone) in tones.enumerated() {
                let rect = CGRect(
                    x: 28 + CGFloat(index) * (swatchSize + 12),
                    y: 112,
                    width: swatchSize,
                    height: 74
                )
                UIColor(white: tone, alpha: 1).setFill()
                cgContext.fill(rect)
            }

            UIColor(red: 0.85, green: 0.35, blue: 0.3, alpha: 1).setFill()
            cgContext.fillEllipse(in: CGRect(x: 28, y: 206, width: 60, height: 60))
            UIColor(red: 0.25, green: 0.5, blue: 0.85, alpha: 1).setFill()
            cgContext.fillEllipse(in: CGRect(x: 100, y: 206, width: 60, height: 60))

            var lineY: CGFloat = 300
            let lineWidths: [CGFloat] = [364, 350, 364, 310, 364, 270, 340]
            for (index, width) in lineWidths.enumerated() {
                UIColor(white: index % 3 == 2 ? 0.4 : 0.22, alpha: 1).setFill()
                cgContext.fill(CGRect(x: 28, y: lineY, width: width, height: 13))
                lineY += 28
            }
        }
    }
}

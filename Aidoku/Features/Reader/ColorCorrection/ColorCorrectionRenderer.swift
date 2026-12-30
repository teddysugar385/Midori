//
//  ColorCorrectionRenderer.swift
//  Aidoku
//

import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

final class ColorCorrectionRenderer {
    static let shared = ColorCorrectionRenderer()

    private final class CachedResult {
        let source: UIImage
        let output: UIImage

        init(source: UIImage, output: UIImage) {
            self.source = source
            self.output = output
        }

        var cost: Int {
            let width = output.cgImage?.width ?? Int(output.size.width * output.scale)
            let height = output.cgImage?.height ?? Int(output.size.height * output.scale)
            return width * height * 4
        }
    }

    private let context = CIContext(options: [.useSoftwareRenderer: false])
    private let cache = NSCache<NSString, CachedResult>()

    private init() {
        cache.countLimit = 6
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    /// Applies the color correction settings to an image using Core Image.
    /// Returns the original image when the settings are default or rendering fails.
    func filteredImage(_ image: UIImage, settings: ColorCorrectionSettings) -> UIImage {
        guard !settings.isDefault, let cgImage = image.cgImage else {
            return image
        }

        let key = cacheKey(for: image, settings: settings)
        if let cached = cache.object(forKey: key) {
            return cached.output
        }

        guard let outputCGImage = applyFilters(to: cgImage, settings: settings) else {
            return image
        }

        let result = UIImage(cgImage: outputCGImage, scale: image.scale, orientation: image.imageOrientation)
        let entry = CachedResult(source: image, output: result)
        cache.setObject(entry, forKey: key, cost: entry.cost)
        return result
    }

    private func applyFilters(to cgImage: CGImage, settings: ColorCorrectionSettings) -> CGImage? {
        let input = CIImage(cgImage: cgImage)

        let controls = CIFilter.colorControls()
        controls.inputImage = input
        controls.brightness = Float(settings.brightness)
        controls.contrast = Float(settings.contrast)
        controls.saturation = settings.grayscale ? 0 : 1
        guard var output = controls.outputImage else {
            return nil
        }

        if settings.invertColors {
            let invert = CIFilter.colorInvert()
            invert.inputImage = output
            guard let inverted = invert.outputImage else {
                return nil
            }
            output = inverted
        }

        if settings.warmTint > 0.0001 {
            let warm = CGFloat(settings.warmTint)
            let matrix = CIFilter.colorMatrix()
            matrix.inputImage = output
            matrix.rVector = CIVector(x: 1, y: 0, z: 0, w: 0)
            matrix.gVector = CIVector(x: 0, y: 1 - 0.04 * warm, z: 0, w: 0)
            matrix.bVector = CIVector(x: 0, y: 0, z: 1 - 0.16 * warm, w: 0)
            matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            matrix.biasVector = CIVector(x: 0.05 * warm, y: 0.02 * warm, z: 0, w: 0)
            guard let tinted = matrix.outputImage else {
                return nil
            }
            output = tinted
        }

        let extent = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        return context.createCGImage(output, from: extent, format: .RGBA8, colorSpace: colorSpace)
    }

    private func cacheKey(for image: UIImage, settings: ColorCorrectionSettings) -> NSString {
        let identity = ObjectIdentifier(image).hashValue
        let invert = settings.invertColors ? 1 : 0
        let grayscale = settings.grayscale ? 1 : 0
        let key = "\(identity)-\(settings.brightness.bitPattern)-\(settings.contrast.bitPattern)"
            + "-\(invert)-\(grayscale)-\(settings.warmTint.bitPattern)"
        return key as NSString
    }
}

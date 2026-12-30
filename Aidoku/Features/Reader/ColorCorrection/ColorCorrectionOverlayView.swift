//
//  ColorCorrectionOverlayView.swift
//  Aidoku
//

import CoreImage
import UIKit

/// A lightweight overlay used in Low Power Mode instead of filtering page pixels with Core Image.
final class ColorCorrectionOverlayView: UIView {
    private let invertView = UIView()
    private let grayscaleView = UIView()
    private let contrastView = UIView()
    private let warmView = UIView()
    private let brightnessView = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isUserInteractionEnabled = false
        backgroundColor = .clear

        invertView.backgroundColor = .white
        invertView.layer.compositingFilter = CIFilter(name: "CIDifferenceBlendMode")

        grayscaleView.backgroundColor = UIColor(white: 0.5, alpha: 1)
        grayscaleView.layer.compositingFilter = CIFilter(name: "CISaturationBlendMode")

        let overlays = [invertView, grayscaleView, contrastView, warmView, brightnessView]
        for overlay in overlays {
            overlay.isUserInteractionEnabled = false
            overlay.translatesAutoresizingMaskIntoConstraints = false
            addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.topAnchor.constraint(equalTo: topAnchor),
                overlay.leadingAnchor.constraint(equalTo: leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: trailingAnchor),
                overlay.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }

        apply(settings: ColorCorrectionSettings())
    }

    func apply(settings: ColorCorrectionSettings) {
        guard !settings.isDefault else {
            isHidden = true
            return
        }
        isHidden = false

        invertView.isHidden = !settings.invertColors
        grayscaleView.isHidden = !settings.grayscale

        if settings.contrast < 1 {
            contrastView.isHidden = false
            contrastView.backgroundColor = UIColor(white: 0.5, alpha: CGFloat((1 - settings.contrast) * 0.35))
        } else {
            contrastView.isHidden = true
        }

        if settings.warmTint > 0.0001 {
            warmView.isHidden = false
            warmView.backgroundColor = UIColor(
                red: 1,
                green: 0.8,
                blue: 0.5,
                alpha: CGFloat(settings.warmTint * 0.18)
            )
        } else {
            warmView.isHidden = true
        }

        if settings.brightness > 0.0001 {
            brightnessView.isHidden = false
            brightnessView.backgroundColor = UIColor(white: 1, alpha: CGFloat(settings.brightness * 0.45))
        } else if settings.brightness < -0.0001 {
            brightnessView.isHidden = false
            brightnessView.backgroundColor = UIColor(white: 0, alpha: CGFloat(-settings.brightness * 0.45))
        } else {
            brightnessView.isHidden = true
        }
    }
}

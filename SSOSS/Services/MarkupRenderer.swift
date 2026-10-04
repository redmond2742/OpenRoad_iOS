//
//  MarkupRenderer.swift
//  SSOSS
//

import CoreGraphics
import ImageIO
import UIKit
import SSOSSKit

/// Draws the shapes onto a copy of the photograph.
///
/// The only place in the app where an annotation and a photograph are combined,
/// and it always produces a *new* file. Nothing here can write over the frame
/// the processing pass cut from the video.
enum MarkupRenderer {

    /// The one colour markup is drawn in.
    ///
    /// Not configurable, deliberately. Red on a street scene is unambiguous, and
    /// a palette would invite meaning to attach to the colours — which is what
    /// tags are for, and they already travel in the manifest.
    static let strokeColor = UIColor.systemRed

    /// Load an image, draw its shapes on it, and hand back the result.
    ///
    /// - Parameter maxPixel: decode no larger than this on the long edge. Pass
    ///   zero for full size. A 4K frame decoded whole is about 50 MB, and an
    ///   export walks hundreds of them, so the caller usually has a size in
    ///   mind already.
    nonisolated static func render(
        contentsOf url: URL, annotations: [MarkupAnnotation], maxPixel: Double = 0
    ) -> UIImage? {
        guard let image = decode(url, maxPixel: maxPixel) else { return nil }
        guard !annotations.isEmpty else { return image }
        return draw(annotations, on: image)
    }

    /// Draw onto an image already in memory.
    nonisolated static func draw(
        _ annotations: [MarkupAnnotation], on image: UIImage
    ) -> UIImage {
        guard !annotations.isEmpty else { return image }

        let size = image.size
        // `scale: 1` so the output is exactly the pixel dimensions of the input.
        // The default would multiply by the screen's scale factor and silently
        // treble the size of every exported frame.
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true

        let width = max(size.width, size.height)
        let lineWidth = PhotoMarkup.lineWidth(forImageOfLongEdge: width)

        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            image.draw(in: CGRect(origin: .zero, size: size))

            let cg = context.cgContext
            cg.setStrokeColor(strokeColor.cgColor)
            cg.setLineWidth(lineWidth)
            // A red line over a red brake light or a red sign would disappear.
            // The shadow keeps the shape readable over anything.
            cg.setShadow(
                offset: .zero, blur: lineWidth,
                color: UIColor.black.withAlphaComponent(0.55).cgColor
            )

            for annotation in annotations {
                let scaled = annotation.rect.scaled(
                    width: size.width, height: size.height
                )
                let rect = CGRect(
                    x: scaled.x, y: scaled.y, width: scaled.width, height: scaled.height
                )
                switch annotation.shape {
                case .rectangle: cg.stroke(rect)
                case .ellipse: cg.strokeEllipse(in: rect)
                }
            }
        }
    }

    /// Decode a JPEG, optionally downsampled, without loading the full frame
    /// when a smaller one will do. Mirrors `DiskImage`'s loading exactly.
    nonisolated static func decode(_ url: URL, maxPixel: Double) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }

        if maxPixel > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary
            ) {
                return UIImage(cgImage: thumb)
            }
        }

        guard let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return UIImage(cgImage: full)
    }
}

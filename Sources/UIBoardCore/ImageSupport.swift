import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageCodec {
    static func decode(_ data: Data) throws -> CGImage {
        guard
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw UIBoardError.imageDecodeFailed
        }
        return image
    }

    /// The pixels decoded into memory once, in the image's own color space so a re-export keeps its tagging.
    /// Crops of a lazily decoded PNG share no cache: every draw of any crop re-decodes the whole file, which froze
    /// a 20-frame review for seconds per click. Falls back to the lazy image if no bitmap context fits.
    static func decoded(_ image: CGImage) -> CGImage {
        guard let space = image.colorSpace, let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    /// Every pixel black: what idevice-tools returns for a phone whose screen is off. Drawn into 8-bit gray, so
    /// any color space (Display P3 from iPhones), alpha or bit depth works; ~3 ms for an iPhone 11 screen.
    /// Fails open: if no context fits, the image counts as not black and goes through.
    static func isAllBlack(_ image: CGImage) -> Bool {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn && pixels.allSatisfy { $0 == 0 }
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw UIBoardError.imageEncodeFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw UIBoardError.imageEncodeFailed
        }
        return data as Data
    }
}

enum BoardComposer {
    static let gapColor: UInt32 = 0xE5E5EA

    static func compose(_ images: [CGImage]) -> CGImage? {
        if images.count == 1 { return images[0] }
        let sizes = images.map { CGSize(width: $0.width, height: $0.height) }
        let board = BoardLayout.size(for: sizes)
        guard let context = CGContext(
            data: nil,
            width: Int(board.width),
            height: Int(board.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(AnnotationDrawing.cgColor(gapColor))
        context.fill(CGRect(origin: .zero, size: board))
        for (image, offset) in zip(images, BoardLayout.offsets(for: sizes)) {
            let flippedY = board.height - offset.y - CGFloat(image.height)
            context.draw(image, in: CGRect(x: offset.x, y: flippedY, width: CGFloat(image.width), height: CGFloat(image.height)))
        }
        return context.makeImage()
    }

    /// Every frame with its marks drawn, laid out as one board: annotated.png, and the top of a copied sheet.
    static func annotated(_ review: Review) -> CGImage? {
        var frames: [CGImage] = []
        for index in review.frames.indices {
            let frame = review.frames[index].image
            guard let image = AnnotationDrawing.render(runtime: frame, marks: review.marks, frame: index, highlight: nil) else {
                return nil
            }
            frames.append(image)
        }
        return compose(frames)
    }
}

enum AnnotationDrawing {
    static func render(runtime: CGImage, marks: [Mark], frame: Int = 0, highlight: Int?) -> CGImage? {
        let width = runtime.width
        let height = runtime.height
        guard width > 0, height > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let imageBounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.interpolationQuality = .high
        context.draw(runtime, in: imageBounds)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)

        draw(marks, frame: frame, highlight: highlight, size: imageBounds.size, shrink: 1, in: context)
        return context.makeImage()
    }

    /// Expects a top-left origin context where 1 unit = 1 image pixel.
    static func draw(
        _ marks: [Mark],
        frame: Int,
        highlight: Int?,
        size: CGSize,
        shrink: CGFloat,
        in context: CGContext
    ) {
        context.saveGState()
        defer { context.restoreGState() }

        let shortEdge = min(size.width, size.height)
        let fullLineWidth = max(3, round(shortEdge * 0.004))
        let fullLeaderWidth = max(2, round(fullLineWidth * 0.75))
        let fullBadgeDiameter = round(shortEdge * 0.05)
        let fullFontSize = round(fullBadgeDiameter * 0.52)
        let fullPinRadius = round(shortEdge * 0.012)
        let fullPinOffset = round(shortEdge * 0.089)

        let baseLineWidth = fullLineWidth * shrink
        let baseLeaderWidth = fullLeaderWidth * shrink
        let badgeDiameter = fullBadgeDiameter * shrink
        let fontSize = fullFontSize * shrink
        let pinRadius = fullPinRadius * shrink
        let pinOffset = fullPinOffset * shrink

        for (index, mark) in marks.enumerated() where mark.frame == frame {
            let color = cgColor(Palette.rgb(at: index))
            let markLineWidth = highlight == index ? baseLineWidth * 2 : baseLineWidth
            let desiredBadgeCenter: CGPoint

            context.setStrokeColor(color)
            context.setLineWidth(markLineWidth)

            if mark.isPin {
                let pinCenter = mark.rect.origin
                desiredBadgeCenter = CGPoint(x: pinCenter.x + pinOffset, y: pinCenter.y - pinOffset)
                let badgeCenter = clamp(
                    desiredBadgeCenter,
                    diameter: badgeDiameter,
                    width: size.width,
                    height: size.height
                )
                drawLeader(
                    in: context,
                    from: pinCenter,
                    pinRadius: pinRadius,
                    to: badgeCenter,
                    badgeRadius: badgeDiameter / 2,
                    color: color,
                    lineWidth: highlight == index ? baseLeaderWidth * 2 : baseLeaderWidth
                )
                context.strokeEllipse(in: CGRect(
                    x: pinCenter.x - pinRadius,
                    y: pinCenter.y - pinRadius,
                    width: pinRadius * 2,
                    height: pinRadius * 2
                ))
                drawBadge(
                    in: context,
                    center: badgeCenter,
                    diameter: badgeDiameter,
                    lineWidth: baseLineWidth,
                    color: color,
                    number: index + 1,
                    fontSize: fontSize
                )
            } else {
                desiredBadgeCenter = mark.rect.origin
                context.stroke(mark.rect)
                drawBadge(
                    in: context,
                    center: clamp(
                        desiredBadgeCenter,
                        diameter: badgeDiameter,
                        width: size.width,
                        height: size.height
                    ),
                    diameter: badgeDiameter,
                    lineWidth: baseLineWidth,
                    color: color,
                    number: index + 1,
                    fontSize: fontSize
                )
            }
        }
    }

    static func cgColor(_ rgb: UInt32) -> CGColor {
        CGColor(
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            components: [
                CGFloat((rgb >> 16) & 0xFF) / 255,
                CGFloat((rgb >> 8) & 0xFF) / 255,
                CGFloat(rgb & 0xFF) / 255,
                1,
            ]
        )!
    }

    private static func clamp(_ point: CGPoint, diameter: CGFloat, width: CGFloat, height: CGFloat) -> CGPoint {
        let radius = diameter / 2
        return CGPoint(
            x: min(max(point.x, radius), width - radius),
            y: min(max(point.y, radius), height - radius)
        )
    }

    private static func drawLeader(
        in context: CGContext,
        from pin: CGPoint,
        pinRadius: CGFloat,
        to badge: CGPoint,
        badgeRadius: CGFloat,
        color: CGColor,
        lineWidth: CGFloat
    ) {
        let dx = badge.x - pin.x
        let dy = badge.y - pin.y
        let distance = hypot(dx, dy)
        guard distance > pinRadius + badgeRadius else { return }
        let unit = CGPoint(x: dx / distance, y: dy / distance)
        context.saveGState()
        context.setStrokeColor(color)
        context.setLineWidth(lineWidth)
        context.move(to: CGPoint(x: pin.x + unit.x * pinRadius, y: pin.y + unit.y * pinRadius))
        context.addLine(to: CGPoint(x: badge.x - unit.x * badgeRadius, y: badge.y - unit.y * badgeRadius))
        context.strokePath()
        context.restoreGState()
    }

    /// Expects a top-left origin context, like the board drawing above.
    static func drawBadge(
        in context: CGContext,
        center: CGPoint,
        diameter: CGFloat,
        lineWidth: CGFloat,
        color: CGColor,
        number: Int,
        fontSize: CGFloat
    ) {
        let rect = CGRect(
            x: center.x - diameter / 2,
            y: center.y - diameter / 2,
            width: diameter,
            height: diameter
        )
        context.saveGState()
        context.setFillColor(color)
        context.fillEllipse(in: rect)
        context.setStrokeColor(CGColor(gray: 1, alpha: 1))
        context.setLineWidth(lineWidth)
        context.strokeEllipse(in: rect)

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(number), attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(
            x: center.x - bounds.midX,
            y: center.y + bounds.midY
        )
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

import CoreGraphics
import CoreText
import Foundation

/// The whole review as one image: the annotated board, then a legend with each mark's badge and note under it.
/// Chat apps paste either the image or the text from the clipboard, never both, so the notes live in the pixels.
enum SheetDrawing {
    private static let ink: UInt32 = 0x1C1C1E

    private struct Row {
        let text: CTFramesetter
        let textHeight: CGFloat
        let height: CGFloat
    }

    static func render(_ review: Review) -> CGImage? {
        guard let board = BoardComposer.annotated(review) else { return nil }
        guard !review.marks.isEmpty else { return board }

        // Chat AIs shrink images to a fixed long edge; sizing the legend by the long edge keeps its text
        // the same size after that shrink, however many frames the board has.
        let boardSize = CGSize(width: board.width, height: board.height)
        let fontSize = max(16, (max(boardSize.width, boardSize.height) * 0.016).rounded())
        let badge = (fontSize * 1.5).rounded()
        let padding = fontSize
        let gap = (fontSize * 0.6).rounded()
        let rule = max(1, (fontSize * 0.08).rounded())
        let width = max(boardSize.width, fontSize * 20)   // a tiny screenshot still gets a readable column
        let textWidth = width - padding * 2 - badge - gap
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let lineHeight = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let textInset = max(0, ((badge - lineHeight) / 2).rounded())   // first line centered on the badge
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): AnnotationDrawing.cgColor(ink),
        ]

        let rows = review.marks.map { mark in
            let note = mark.note.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = CTFramesetterCreateWithAttributedString(NSAttributedString(string: note, attributes: attributes))
            let fit = CTFramesetterSuggestFrameSizeWithConstraints(
                text, CFRange(), nil, CGSize(width: textWidth, height: .greatestFiniteMagnitude), nil
            )
            let textHeight = ceil(fit.height)
            return Row(text: text, textHeight: textHeight, height: max(badge, textInset + textHeight))
        }
        let legend = rule + padding * 2 + rows.map(\.height).reduce(0, +) + gap * CGFloat(rows.count - 1)
        let height = boardSize.height + legend

        guard let context = CGContext(
            data: nil,
            width: Int(width),
            height: Int(height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // CoreGraphics draws bottom-up; `top` below counts down from the top edge of the sheet.
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(board, in: CGRect(x: 0, y: height - boardSize.height, width: boardSize.width, height: boardSize.height))
        context.setFillColor(AnnotationDrawing.cgColor(BoardComposer.gapColor))
        context.fill(CGRect(x: 0, y: height - boardSize.height - rule, width: width, height: rule))

        var top = boardSize.height + rule + padding
        for (index, row) in rows.enumerated() {
            let textRect = CGRect(x: padding + badge + gap, y: height - top - textInset - row.textHeight,
                                  width: textWidth, height: row.textHeight)
            context.textMatrix = .identity   // not part of the graphics state: the badge below flips it
            CTFrameDraw(CTFramesetterCreateFrame(row.text, CFRange(), CGPath(rect: textRect, transform: nil), nil), context)

            context.saveGState()
            context.translateBy(x: 0, y: height)
            context.scaleBy(x: 1, y: -1)
            AnnotationDrawing.drawBadge(
                in: context,
                center: CGPoint(x: padding + badge / 2, y: top + badge / 2),
                diameter: badge,
                lineWidth: rule,
                color: AnnotationDrawing.cgColor(Palette.rgb(at: index)),
                number: index + 1,
                fontSize: (badge * 0.52).rounded()
            )
            context.restoreGState()
            top += row.height + gap
        }
        return context.makeImage()
    }
}

import CoreGraphics
import Foundation
import XCTest
@testable import UIBoardCore

final class SheetTests: XCTestCase {
    private let white = solidImage(width: 1080, height: 2400, rgb: 0xFFFFFF)

    func testSheetIsTheAnnotatedBoardWithALegendUnderIt() throws {
        let review = Review(runtime: white, marks: [
            Mark(rect: CGRect(x: 96, y: 412, width: 888, height: 180), note: "标题被截断，应完整显示一行"),
            Mark(rect: CGRect(x: 540, y: 1200, width: 0, height: 0), note: "Icon should use the theme color"),
        ])
        let sheet = try XCTUnwrap(AnnotationRenderer.sheet(review))
        let board = try XCTUnwrap(BoardComposer.annotated(review))

        XCTAssertEqual(sheet.width, board.width)
        XCTAssertGreaterThan(sheet.height, board.height)
        XCTAssertEqual(try bytes(sheet.cropping(to: CGRect(x: 0, y: 0, width: board.width, height: board.height))),
                       try bytes(board))

        let legend = try legendPixels(sheet, below: board.height)
        XCTAssertTrue(legend.contains(Palette.rgb(at: 0)), "badge #1 is drawn in mark #1's color")
        XCTAssertTrue(legend.contains(Palette.rgb(at: 1)), "badge #2 is drawn in mark #2's color")
        XCTAssertTrue(legend.contains(0xFFFFFF), "legend background is white")
    }

    func testLegendGrowsWithNotesAndLongNotesWrap() throws {
        let short = "Spacing is too large"
        let long = String(repeating: "按钮和上方卡片之间的间距太大，应与列表其他项对齐。", count: 6)
        func height(_ notes: [String]) throws -> Int {
            let marks = notes.enumerated().map { Mark(rect: CGRect(x: 10 + $0.offset * 20, y: 10, width: 10, height: 10), note: $0.element) }
            return try XCTUnwrap(AnnotationRenderer.sheet(Review(runtime: white, marks: marks))).height
        }
        let one = try height([short])
        XCTAssertGreaterThan(try height([short, short, short]), one)
        XCTAssertGreaterThan(try height([long]), one)
    }

    func testMultiFrameSheetKeepsTheWholeBoardWidth() throws {
        let review = Review(frames: [Frame(image: white), Frame(image: white)], marks: [
            Mark(rect: CGRect(x: 100, y: 100, width: 200, height: 200), note: "A", frame: 0),
            Mark(rect: CGRect(x: 100, y: 100, width: 200, height: 200), note: "B", frame: 1),
        ])
        let sheet = try XCTUnwrap(AnnotationRenderer.sheet(review))
        XCTAssertEqual(CGFloat(sheet.width), BoardLayout.size(for: review.frames.map(\.size)).width)
    }

    func testTinyScreenshotGetsAReadableLegendColumn() throws {
        let tiny = solidImage(width: 120, height: 80, rgb: 0xFFFFFF)
        let review = Review(runtime: tiny, marks: [Mark(rect: CGRect(x: 10, y: 10, width: 50, height: 30), note: "Too tight")])
        let sheet = try XCTUnwrap(AnnotationRenderer.sheet(review))
        XCTAssertGreaterThan(sheet.width, tiny.width)
        let board = try XCTUnwrap(BoardComposer.annotated(review))
        XCTAssertEqual(try bytes(sheet.cropping(to: CGRect(x: 0, y: 0, width: board.width, height: board.height))),
                       try bytes(board), "the board stays at the top left")
    }

    func testWithoutMarksTheSheetIsJustTheBoard() throws {
        let sheet = try XCTUnwrap(AnnotationRenderer.sheet(Review(runtime: white)))
        XCTAssertEqual(sheet.width, white.width)
        XCTAssertEqual(sheet.height, white.height)
    }

    // MARK: Helpers

    /// Opaque RGB of every pixel at or below row `top` (top-left origin).
    private func legendPixels(_ image: CGImage, below top: Int) throws -> Set<UInt32> {
        let legend = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: image.height - top)))
        let raw = try bytes(legend)
        var colors = Set<UInt32>()
        for i in stride(from: 0, to: raw.count, by: 4) where raw[i + 3] == 255 {
            let red = UInt32(raw[i]) << 16
            let green = UInt32(raw[i + 1]) << 8
            colors.insert(red | green | UInt32(raw[i + 2]))
        }
        return colors
    }

    private func bytes(_ image: CGImage?) throws -> [UInt8] {
        let image = try XCTUnwrap(image)
        var raw = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &raw, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return raw
    }
}

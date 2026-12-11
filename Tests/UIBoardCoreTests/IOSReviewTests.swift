import CoreGraphics
import Foundation
import XCTest
@testable import UIBoardCore

/// review.md for iOS frames: `source: ios`, `device`, `scale` and `- pt:`; and their way back in.
final class IOSReviewTests: XCTestCase {
    private let created = Date(timeIntervalSince1970: 1_796_959_800)   // 2026-12-11T11:30:00+08:00
    private let phone = DeviceFacts(serial: "iPhone12,1", model: "Carl’s iPhone", source: .ios, scale: 2)

    override func setUp() {
        super.setUp()
        oldTimeZone = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "Asia/Shanghai")!
    }

    override func tearDown() {
        NSTimeZone.default = oldTimeZone
        super.tearDown()
    }

    private var oldTimeZone = NSTimeZone.default

    func testSingleIOSFrameMatchesGolden() throws {
        let review = Review(runtime: solidImage(width: 828, height: 1792), facts: phone, marks: [
            Mark(rect: CGRect(x: 100, y: 240, width: 628, height: 96), note: "按钮标题文字偏左，未居中对齐。"),
            Mark(rect: CGRect(x: 415, y: 897, width: 0, height: 0), note: "图标偏大。"),
        ])
        XCTAssertEqual(Data(ReviewMarkdown.render(review, created: created, hits: []).utf8),
                       try fixture("golden-review-ios", extension: "md"))
    }

    func testAndroidIOSAndPastedFramesMixInOneBoardMatchingGolden() throws {
        let review = Review(frames: [
            Frame(image: solidImage(width: 1080, height: 2400),
                  facts: DeviceFacts(serial: "37091JEHN", model: "Pixel_7", densityDpi: 420)),
            Frame(image: solidImage(width: 1080, height: 2340),
                  facts: DeviceFacts(serial: "iPhone17,3", model: "iPhone 16 (测试机)", source: .ios, scale: 2.88)),
            Frame(image: solidImage(width: 100, height: 200)),
        ], marks: [
            Mark(rect: CGRect(x: 96, y: 412, width: 888, height: 180), note: "Android 上偏高。", frame: 0),
            Mark(rect: CGRect(x: 288, y: 576, width: 144, height: 72), note: "iOS 上偏高。", frame: 1),
            Mark(rect: CGRect(x: 50, y: 60, width: 0, height: 0), note: "贴图没有设备信息。", frame: 2),
        ])
        XCTAssertEqual(Data(ReviewMarkdown.render(review, created: created, hits: [[], [], []]).utf8),
                       try fixture("golden-review-mixed", extension: "md"))
    }

    func testDeviceAndScaleLinesFollowWhatIsKnown() {
        func frontmatter(_ facts: DeviceFacts) -> [String] {
            let review = Review(runtime: solidImage(width: 828, height: 1792), facts: facts,
                                marks: [Mark(rect: CGRect(x: 10, y: 20, width: 30, height: 40), note: "n")])
            return ReviewMarkdown.render(review, created: created, hits: []).components(separatedBy: "\n")
                .filter { ["source:", "device:", "scale:", "- pt:", "- dp:"].contains(where: $0.hasPrefix) }
        }
        XCTAssertEqual(frontmatter(DeviceFacts(serial: "", model: "My_iPhone", source: .ios, scale: 3)),
                       ["source: ios", "device: My_iPhone", "scale: 3", "- pt: 3.3,6.7,10.0,13.3"])   // no `_` → space
        XCTAssertEqual(frontmatter(DeviceFacts(serial: "iPad14,1", source: .ios, scale: 2.61)),
                       ["source: ios", "device: iPad14,1", "scale: 2.61", "- pt: 3.8,7.7,11.5,15.3"])
        XCTAssertEqual(frontmatter(DeviceFacts(serial: "", source: .ios)), ["source: ios"])           // no scale, no pt
        XCTAssertEqual(frontmatter(DeviceFacts(serial: "", model: "Pixel_7", densityDpi: 320)),
                       ["source: adb", "device: Pixel 7", "- dp: 5.0,10.0,15.0,20.0"])
    }

    func testIOSFactsSurviveExportAndImport() throws {
        let workspace = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let cases = [
            phone,
            DeviceFacts(serial: "iPhone17,3", model: "iPhone 16 (测试机)", source: .ios, scale: 2.88),   // parens in the name
            DeviceFacts(serial: "iPhone12,1", source: .ios),                                             // size not in the table
            DeviceFacts(serial: "", model: "Carl’s iPhone", source: .ios, scale: 2),
        ]
        for facts in cases {
            let review = Review(frames: [
                Frame(image: solidImage(width: 828, height: 1792), facts: facts),
                Frame(image: solidImage(width: 100, height: 200), facts: DeviceFacts(serial: "s", model: "Pixel 7", densityDpi: 420)),
            ], marks: [Mark(rect: CGRect(x: 10, y: 20, width: 30, height: 40), note: "n")])
            let exported = try ReviewExporter.export(review, workspace: workspace, now: created)
            let single = try ReviewExporter.export(Review(runtime: review.runtime, facts: facts, marks: review.marks),
                                                   workspace: workspace, now: created)

            let loaded = try ReviewImporter.load(exported)
            let loadedSingle = try ReviewImporter.load(single)

            XCTAssertEqual(loaded.frames[1].facts, review.frames[1].facts)
            XCTAssertEqual(loaded.frames[0].facts?.source, .ios)
            XCTAssertEqual(loaded.frames[0].facts?.scale, facts.scale)
            XCTAssertEqual(loadedSingle.facts?.scale, facts.scale)
            // A name without a ProductType reads back as the serial; what matters is that the text is unchanged.
            for (directory, again) in [(exported, loaded), (single, loadedSingle)] {
                let reexported = try ReviewExporter.export(again, workspace: workspace, now: created)
                XCTAssertEqual(try text(reexported), try text(directory))
            }
        }
        let withParens = try ReviewImporter.load(try ReviewExporter.export(
            Review(runtime: solidImage(width: 828, height: 1792), facts: cases[1], marks: []), workspace: workspace, now: created))
        XCTAssertEqual(withParens.facts, cases[1])
    }

    func testImporterRejectsBadScaleAndIgnoresUnknownSources() throws {
        let workspace = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let review = Review(runtime: solidImage(width: 828, height: 1792), facts: phone,
                            marks: [Mark(rect: CGRect(x: 1, y: 2, width: 0, height: 0), note: "pin")])
        for bad in ["abc", "0", "-2", "inf", "nan"] {
            let exported = try ReviewExporter.export(review, workspace: workspace, now: created)
            try replace("scale: 2\n", with: "scale: \(bad)\n", in: exported)
            XCTAssertThrowsError(try ReviewImporter.load(exported), bad) { error in
                guard case .importFailed = error as? UIBoardError else { return XCTFail("\(bad): \(error)") }
            }
        }
        let future = try ReviewExporter.export(review, workspace: workspace, now: created)
        try replace("source: ios\n", with: "source: web\n", in: future)
        let loaded = try ReviewImporter.load(future)
        XCTAssertNil(loaded.facts)
        XCTAssertEqual(loaded.marks, review.marks)
    }

    // MARK: Helpers

    private func text(_ directory: URL) throws -> String {
        try String(contentsOf: directory.appendingPathComponent("review.md"), encoding: .utf8)
    }

    private func replace(_ old: String, with new: String, in directory: URL) throws {
        let url = directory.appendingPathComponent("review.md")
        let markdown = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(markdown.contains(old), "review.md has no “\(old)”")
        try markdown.replacingOccurrences(of: old, with: new).write(to: url, atomically: true, encoding: .utf8)
    }
}

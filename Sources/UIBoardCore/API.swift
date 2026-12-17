import CoreGraphics
import Foundation

public enum ImageIngest {
    public static func decode(_ data: Data) throws -> CGImage {
        try ImageCodec.decode(data)
    }

    public static func png(_ image: CGImage) throws -> Data {
        try ImageCodec.png(image)
    }
}

public enum AnnotationRenderer {
    public static func render(runtime: CGImage, marks: [Mark], frame: Int = 0, highlight: Int?) -> CGImage? {
        AnnotationDrawing.render(runtime: runtime, marks: marks, frame: frame, highlight: highlight)
    }

    public static func draw(_ marks: [Mark], frame: Int, highlight: Int?, size: CGSize, shrink: CGFloat, in context: CGContext) {
        AnnotationDrawing.draw(marks, frame: frame, highlight: highlight, size: size, shrink: shrink, in: context)
    }

    /// The annotated board with a legend of every note under it: the whole review in one image, for the clipboard.
    /// Without marks it is just the board.
    public static func sheet(_ review: Review) -> CGImage? {
        SheetDrawing.render(review)
    }
}

public enum BoardLayout {
    public static func gap(for sizes: [CGSize]) -> CGFloat {
        round((sizes.map(\.width).max() ?? 0) * 0.06)
    }

    public static func offsets(for sizes: [CGSize]) -> [CGPoint] {
        let gap = gap(for: sizes)
        var x: CGFloat = 0
        return sizes.map { size in
            defer { x += size.width + gap }
            return CGPoint(x: x, y: 0)
        }
    }

    public static func size(for sizes: [CGSize]) -> CGSize {
        let width = sizes.map(\.width).reduce(0, +) + gap(for: sizes) * CGFloat(max(sizes.count - 1, 0))
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }
}

public enum Crop {
    public static func rect(for mark: Mark, in size: CGSize) -> CGRect {
        let pad = round(size.width * 0.1)
        let imageBounds = CGRect(origin: .zero, size: size)
        return mark.rect.insetBy(dx: -pad, dy: -pad).intersection(imageBounds)
    }
}

public enum ReviewMarkdown {
    public static func render(_ review: Review, created: Date, hits: [[ViewHit]]) -> String {
        MarkdownRenderer.render(review, created: created, hits: hits)
    }
}

public enum ReviewExporter {
    public static func export(_ review: Review, workspace: URL, now: Date) throws -> URL {
        try Exporter.export(review, workspace: workspace, now: now)
    }

    /// Rewrites an existing review folder in place: same path, old contents swapped out in one step.
    public static func export(_ review: Review, replacing directory: URL, now: Date) throws -> URL {
        try Exporter.export(review, replacing: directory, now: now)
    }
}

public enum ReviewImporter {
    public static func directories(in url: URL) -> [URL] {
        Importer.directories(in: url)
    }

    public static func load(_ directory: URL) throws -> Review {
        try Importer.load(directory)
    }
}

public enum HitTest {
    public static func views(for rect: CGRect, hierarchyXML: Data) -> [ViewHit] {
        HierarchyHitTester.views(for: rect, hierarchyXML: hierarchyXML)
    }
}

public struct Adb {
    public let executable: URL

    public static func locate(override: String?) -> URL? {
        AdbImplementation.locate(override: override)
    }

    public init(executable: URL) {
        self.executable = executable
    }

    public func devices() async throws -> [AdbDevice] {
        try await AdbImplementation(executable: executable).devices()
    }

    public func screencap(serial: String) async throws -> Data {
        try await AdbImplementation(executable: executable).screencap(serial: serial)
    }

    public func facts(serial: String, model: String?) async -> DeviceFacts {
        await AdbImplementation(executable: executable).facts(serial: serial, model: model)
    }
}

public enum HistoryScanner {
    public static func scan(workspace: URL) -> [HistoryDay] {
        HistoryImplementation.scan(workspace: workspace)
    }
}

public enum Updates {
    public static func latest(repo: String) async throws -> Release {
        try await UpdateImplementation.latest(from: UpdateImplementation.feed(repo: repo))
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        UpdateImplementation.isNewer(candidate, than: current)
    }

    public static func install(_ release: Release, over app: URL) async throws {
        try await UpdateImplementation.install(release, over: app)
    }
}

/// One-click downloads of the capture tools into ~/Library/Application Support/UIBoard, for Macs without them.
public enum ToolInstaller {
    public static var managedAdbURL: URL {
        ToolInstallerImplementation.adbDirectory.appendingPathComponent("adb")
    }

    public static var managedIDeviceDir: URL {
        ToolInstallerImplementation.ideviceDirectory
    }

    public static let androidSDKLicenseURL = URL(string: "https://developer.android.com/studio/terms")!
    /// The upstream source of the pinned build (an unreleased master commit, see ToolInstallerImplementation).
    public static let ideviceReleaseURL = URL(string: "https://github.com/jkcoxson/idevice/tree/49e95846aede47a819177fcd51fcfbf92f1087a1")!

    /// Google's latest platform-tools; returns the installed adb.
    public static func installAdb() async throws -> URL {
        try await ToolInstallerImplementation.install(ToolInstallerImplementation.adb, at: ToolInstallerImplementation.adbDirectory)
            .appendingPathComponent("adb")
    }

    /// idevice-tools at the pinned version, for this Mac's CPU; returns the installed idevice-tools.
    public static func installIDeviceTools() async throws -> URL {
        try await ToolInstallerImplementation.install(ToolInstallerImplementation.idevice, at: ToolInstallerImplementation.ideviceDirectory)
            .appendingPathComponent(IDeviceImplementation.toolsName)
    }
}

/// iPhone / iPad over USB without Xcode: idevice-tools talks DVT through CoreDeviceProxy.
public struct IDevice {
    public let toolsExecutable: URL
    public let listExecutable: URL

    /// `override` may name idevice-tools itself or the directory holding it and idevice_id.
    public static func locate(override: String?) -> IDevice? {
        IDeviceImplementation.locate(override: override).map { IDevice(toolsExecutable: $0.tools, listExecutable: $0.list) }
    }

    public init(toolsExecutable: URL, listExecutable: URL) {
        self.toolsExecutable = toolsExecutable
        self.listExecutable = listExecutable
    }

    public func devices() async throws -> [IOSDevice] {
        try await implementation.devices()
    }

    /// Makes Settings › Privacy & Security show the Developer Mode switch, which stays hidden until Xcode or
    /// this asks for it.
    public func revealDeveloperMode(udid: String) async throws {
        try await implementation.revealDeveloperMode(udid: udid)
    }

    /// Native-resolution PNG. A screen that is off yields an all-black image, rejected as `iosScreenOff`.
    public func screenshot(udid: String) async throws -> Data {
        try await implementation.screenshot(udid: udid)
    }

    public func facts(for device: IOSDevice, imageSize: CGSize) -> DeviceFacts {
        DeviceFacts(serial: device.productType ?? "", model: device.name, source: .ios,
                    scale: IOSDeviceScale.scale(for: imageSize))
    }

    private var implementation: IDeviceImplementation {
        IDeviceImplementation(tools: toolsExecutable, list: listExecutable)
    }
}

/// "Report a Problem…": a local diagnostic log, and a report built from it that the user sends by hand.
public enum ProblemReports {
    public static let defaultLogURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/UIBoard/uiboard.log")

    /// Until this is called `record` does nothing, so tests and `uiboard-export` never write the user's log.
    public static func startLogging(to url: URL = defaultLogURL) {
        DiagnosticLog.shared.start(at: url)
    }

    /// Appends `<ISO 8601 UTC> <event>`, folded into one line.
    public static func record(_ event: String) {
        DiagnosticLog.shared.record(event)
    }

    public static func lastError() -> String? {
        DiagnosticLog.shared.lastError()
    }

    /// Takes the log tail first, then the adb diagnostics; never talks to the adb server. `description` comes
    /// prefilled with the last error, `name` empty.
    public static func collect(installID: String, appVersion: String, adb: URL?, devices: String) async -> ProblemReport {
        await ProblemReportBuilder.collect(installID: installID, appVersion: appVersion, adb: adb, devices: devices)
    }

    /// Sends `report.redacted()` as one line of JSON; anything but a 2xx throws `reportFailed`.
    public static func send(_ report: ProblemReport, to endpoint: URL) async throws {
        try await ProblemReportBuilder.send(report, to: endpoint)
    }
}

import Foundation
import XCTest
@testable import UIBoardCore

final class ProblemReportTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try temporaryDirectory()
    }

    override func tearDownWithError() throws {
        DiagnosticLog.shared.start(at: nil)
        try? FileManager.default.removeItem(at: directory)
    }

    private func lines(_ url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    // MARK: log

    func testRecordWritesNothingUntilStartedThenOneLinePerEvent() throws {
        let log = DiagnosticLog()
        let url = directory.appendingPathComponent("Logs/uiboard.log")
        log.record("before start")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        log.start(at: url)
        log.record("first\r\nsecond\0\tthird\n")
        let written = try lines(url)
        XCTAssertEqual(written.count, 1)
        XCTAssertNotNil(written[0].wholeMatch(of: #/\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z first ⏎ second third/#), written[0])
    }

    func testLastErrorIsTheNewestErrorInFull() {
        let log = DiagnosticLog()
        log.start(at: directory.appendingPathComponent("uiboard.log"))
        XCTAssertNil(log.lastError())
        log.record("error: older")
        log.record("error: Export failed:\nno space left")
        log.record("run adb devices -l → rc 0, out 10 B, err 0 B, 0.10 s")
        XCTAssertEqual(log.lastError(), "Export failed: ⏎ no space left")
    }

    func testLogPastItsCapKeepsTheNewestWholeLines() throws {
        let log = DiagnosticLog(cap: 1_000, keep: 400)
        let url = directory.appendingPathComponent("uiboard.log")
        log.start(at: url)
        for index in 1...60 { log.record("event \(index) padding padding") }
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        XCTAssertLessThanOrEqual(size, 1_000)
        let written = try lines(url)
        XCTAssertTrue(written.allSatisfy { $0.wholeMatch(of: #/\S+Z event \d+ padding padding/#) != nil })
        XCTAssertEqual(written.last?.hasSuffix("event 60 padding padding"), true)
        XCTAssertTrue(log.tail(maxBytes: 120).hasSuffix("event 60 padding padding\n"))
        XCTAssertEqual(log.tail(maxBytes: 120).first?.isNumber, true)   // a whole line, not the end of one
    }

    func testProcessRunnerLogsEveryRunOnceStarted() async throws {
        let url = directory.appendingPathComponent("uiboard.log")
        _ = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/echo"), args: ["unlogged"], timeout: 5)
        DiagnosticLog.shared.start(at: url)

        _ = try await ProcessRunner.run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            args: ["-c", "printf hi; printf 'oops\\nagain' >&2; exit 3"],
            timeout: 5
        )
        _ = try? await ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/sleep"), args: ["5"], timeout: 0.5)

        let written = try lines(url)
        XCTAssertEqual(written.count, 2)
        XCTAssertTrue(written[0].contains("run sh -c printf hi; printf 'oops\\nagain' >&2; exit 3 → rc 3, out 2 B, err 10 B, stderr: oops ⏎ again, "), written[0])
        XCTAssertTrue(written[1].contains("run sleep 5 → timed out after 0.5 s, "), written[1])
    }

    // MARK: redaction

    func testRedactionCoversEveryTextFieldAndKeepsSerialsAndHashes() throws {
        let home = NSHomeDirectory()
        let udid = "00008030-001A2D3E0C38802E"
        let oldUDID = "2b6f0cc904d137be2e1730235f5664094b831186"
        let sha256 = String(repeating: "ab", count: 32)
        let dirty = "\(home)/Library/Android/sdk/platform-tools/adb --udid \(udid) \(oldUDID) e1390a79 \(sha256)"
        let report = ProblemReport(
            id: "1a2b3c4d", time: Date(), app: "uiboard", installID: "install", appVersion: "dev", system: dirty,
            lastError: dirty, adb: dirty, devices: dirty, log: dirty, description: dirty, name: dirty
        )
        let clean = report.redacted()
        for field in [clean.system, clean.lastError, clean.adb, clean.devices, clean.log, clean.description, clean.name] {
            XCTAssertEqual(field, "~/Library/Android/sdk/platform-tools/adb --udid <udid> <udid> e1390a79 \(sha256)")
        }
        XCTAssertFalse(report.preview.contains(home))
        XCTAssertFalse(report.preview.contains(udid))
    }

    // MARK: collect

    func testCollectListsEveryAdbVersionWithoutTalkingToTheServer() async throws {
        let marker = directory.appendingPathComponent("server-touched")
        let good = try fakeAdb("good", script: """
        case "$1" in
          version) printf 'Android Debug Bridge version 1.0.41\\nVersion 35.0.2-fake\\nInstalled as x\\n' ;;
          *) touch '\(marker.path)' ;;
        esac
        """)
        let broken = try fakeAdb("broken", script: """
        case "$1" in
          version) exit 1 ;;
          *) touch '\(marker.path)' ;;
        esac
        """)
        let log = DiagnosticLog()
        log.start(at: directory.appendingPathComponent("uiboard.log"))
        log.record("error: Android capture failed: the connection to the phone dropped.")

        let report = await ProblemReportBuilder.collect(
            installID: "install", appVersion: "dev", adb: good, devices: "Android · MI 9 · e1390a79 · device",
            candidates: [good.path, broken.path, "/nonexistent/adb"], log: log
        )

        let adbLines = report.adb.split(separator: "\n").map(String.init)
        XCTAssertEqual(adbLines.first, "UIBoard uses: \(good.path)")
        XCTAssertTrue(adbLines.contains("\(good.path) → Version 35.0.2-fake"))
        XCTAssertTrue(adbLines.contains("\(broken.path) → unavailable"))
        XCTAssertEqual(adbLines.filter { $0.hasPrefix(good.path) }.count, 1)   // the selected adb isn't listed twice
        XCTAssertFalse(report.adb.contains("/nonexistent"))
        XCTAssertTrue(report.adb.contains("server"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "only `adb version` may run")
        XCTAssertEqual(report.lastError, "Android capture failed: the connection to the phone dropped.")
        XCTAssertEqual(report.description, report.lastError)
        XCTAssertTrue(report.log.contains("error: Android capture failed"))
        XCTAssertEqual(report.devices, "Android · MI 9 · e1390a79 · device")
        XCTAssertNotNil(report.id.wholeMatch(of: #/[0-9a-f]{8}/#))
        XCTAssertNotNil(report.system.wholeMatch(of: #/macOS \d+\.\d+\.\d+ \(\w+\), (arm64|x86_64)/#), report.system)
        XCTAssertNil(report.name)
    }

    private func fakeAdb(_ name: String, script: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    // MARK: send

    func testSendPostsOneRedactedJSONLineWithAnISO8601Time() async throws {
        let home = NSHomeDirectory()
        var report = ProblemReport(
            id: "1a2b3c4d", time: Date(timeIntervalSince1970: 1_797_490_000), app: "uiboard", installID: "install",
            appVersion: "dev", system: "macOS", lastError: nil, adb: "\(home)/adb", devices: "",
            log: "line one\nline two", description: "", name: nil
        )
        report.description = "broke at \(home)/UIReview"
        report.name = "Kim"
        StubProtocol.status = 200

        try await ProblemReportBuilder.send(report, to: URL(string: "https://log.example/uiboard/report")!, session: StubProtocol.session)

        let request = try XCTUnwrap(StubProtocol.request)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(StubProtocol.body)
        XCTAssertFalse(body.contains(UInt8(ascii: "\n")), "the server ingests JSON lines")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["time"] as? String, "2026-12-17T06:46:40Z")
        XCTAssertEqual(json["description"] as? String, "broke at ~/UIReview")
        XCTAssertEqual(json["adb"] as? String, "~/adb")
        XCTAssertEqual(json["name"] as? String, "Kim")
        XCTAssertEqual(json["log"] as? String, "line one\nline two")
        XCTAssertEqual(Set(json.keys), ["id", "time", "app", "installID", "appVersion", "system", "adb", "devices", "log", "description", "name"])
    }

    func testSendThrowsWhenTheServerRefuses() async throws {
        let report = ProblemReport(
            id: "1a2b3c4d", time: Date(), app: "uiboard", installID: "i", appVersion: "dev", system: "",
            lastError: nil, adb: "", devices: "", log: "", description: "x", name: nil
        )
        StubProtocol.status = 500
        do {
            try await ProblemReportBuilder.send(report, to: URL(string: "https://log.example/uiboard/report")!, session: StubProtocol.session)
            XCTFail("Expected reportFailed")
        } catch let error as UIBoardError {
            XCTAssertEqual(error, .reportFailed("the server answered 500."))
        }
    }
}

/// Answers every request with `status` and keeps the last request and its body (URLSession hands a stream).
private final class StubProtocol: URLProtocol {
    static var status = 200
    static var request: URLRequest?
    static var body: Data?
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.request = request
        Self.body = request.httpBody ?? request.httpBodyStream.map(Self.read)
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

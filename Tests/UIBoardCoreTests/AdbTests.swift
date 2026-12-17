import CoreGraphics
import Foundation
import XCTest
@testable import UIBoardCore

final class AdbTests: XCTestCase {
    func testAdbFixtureParsers() throws {
        XCTAssertEqual(AdbParsers.devices(try fixture("devices-l", extension: "txt", subdirectory: "adb")), [
            AdbDevice(id: "37091JEHN", model: "Pixel_7", state: "device"),
            AdbDevice(id: "emulator-5554", model: "sdk_gphone64_arm64", state: "device"),
            AdbDevice(id: "R5CW30ABCDE", model: nil, state: "unauthorized"),
            AdbDevice(id: "192.168.1.20:5555", model: nil, state: "offline"),
        ])
        XCTAssertEqual(AdbParsers.density(try fixture("wm-density-override", extension: "txt", subdirectory: "adb")), 480)
        XCTAssertEqual(AdbParsers.density(try fixture("wm-density-physical", extension: "txt", subdirectory: "adb")), 420)
        XCTAssertEqual(
            AdbParsers.activity(try fixture("dumpsys-activity", extension: "txt", subdirectory: "adb")),
            "com.stickermobi.avatarmaker/.ui.task.TaskCenterActivity"
        )
        let hierarchy = try XCTUnwrap(AdbParsers.hierarchy(try fixture("uiautomator-tty", extension: "txt", subdirectory: "adb")))
        XCTAssertTrue(String(decoding: hierarchy, as: UTF8.self).hasSuffix("</hierarchy>"))
        XCTAssertFalse(String(decoding: hierarchy, as: UTF8.self).contains("dumped to"))
    }

    func testDevicesKeepMultiWordStatesAndSkipHeaderAndDaemonLines() throws {
        let devices = AdbParsers.devices(try fixture("devices-l-states", extension: "txt", subdirectory: "adb"))
        XCTAssertEqual(devices.map(\.id), ["29091FDH200FEN", "R5CW30ABCDE", "AUTH1", "CONN1", "192.168.1.20:5555",
                                            "REC1", "SIDE1", "BOOT1", "RESC1", "37091JEHN"])
        XCTAssertEqual(devices.map(\.state), ["no permissions", "unauthorized", "authorizing", "connecting", "offline",
                                               "recovery", "sideload", "bootloader", "rescue", "device"])
        XCTAssertEqual(devices[5].model, "Pixel_7")
        XCTAssertEqual(devices.filter(\.isOnline).map(\.id), ["37091JEHN"])
    }

    func testDevicesWithoutHeaderOrWithoutDevices() {
        XCTAssertEqual(AdbParsers.devices(Data("List of devices attached\n\n".utf8)), [])
        XCTAssertEqual(AdbParsers.devices(Data()), [])
        XCTAssertEqual(AdbParsers.devices(Data("serial device model:X\n".utf8)), [AdbDevice(id: "serial", model: "X", state: "device")])
    }

    func testStatusHintExplainsEveryStateButDevice() {
        func hint(_ state: String) -> String? { AdbDevice(id: "s", model: nil, state: state).statusHint }
        XCTAssertNil(hint("device"))
        XCTAssertTrue(hint("unauthorized")?.contains("Allow USB debugging") == true)
        XCTAssertTrue(hint("authorizing")?.hasPrefix("Connecting") == true)
        XCTAssertTrue(hint("connecting")?.hasPrefix("Connecting") == true)
        XCTAssertTrue(hint("offline")?.hasPrefix("Offline") == true)
        XCTAssertTrue(hint("no permissions")?.hasPrefix("No permissions") == true)
        XCTAssertTrue(hint("no permissions (user in plugdev group)")?.hasPrefix("No permissions") == true)
        for mode in ["recovery", "sideload", "bootloader", "rescue"] {
            XCTAssertEqual(hint(mode), "In \(mode) mode — boot into Android normally to capture.")
        }
        XCTAssertEqual(hint("detached"), "Device is detached — reconnect and try again.")
    }

    func testLocateTriesTheDownloadedAdbLast() {
        let managed = ToolInstaller.managedAdbURL.path
        let candidates = AdbImplementation.candidates(override: "/custom/adb", environment: ["ANDROID_HOME": "/sdk"])
        XCTAssertEqual(candidates.first, "/custom/adb")
        XCTAssertEqual(candidates.dropFirst().first, "/sdk/platform-tools/adb")
        XCTAssertEqual(candidates.last, managed)
        XCTAssertEqual(candidates.filter { $0 == managed }.count, 1)
        XCTAssertTrue(managed.hasSuffix("/Library/Application Support/UIBoard/platform-tools/adb"), managed)
    }

    func testHitTestRanksFramePinAndExcludesAndroidIds() throws {
        let hierarchy = try fixture("golden-hierarchy", extension: "xml")
        let frame = HitTest.views(for: CGRect(x: 96, y: 412, width: 888, height: 180), hierarchyXML: hierarchy)
        XCTAssertEqual(frame.map(\.resourceId), [
            "com.stickermobi.avatarmaker:id/rewards_tab",
            "com.stickermobi.avatarmaker:id/bonus_tab",
            "com.stickermobi.avatarmaker:id/tab_track",
        ])
        let pin = HitTest.views(for: CGRect(x: 675, y: 2266, width: 0, height: 0), hierarchyXML: hierarchy)
        XCTAssertEqual(pin.first?.resourceId, "com.stickermobi.avatarmaker:id/nav_create_icon")
        XCTAssertTrue(HitTest.views(for: CGRect(x: 900, y: 40, width: 0, height: 0), hierarchyXML: hierarchy).isEmpty)
    }

    func testRealDeviceOutputs() throws {
        XCTAssertEqual(AdbParsers.devices(try fixture("devices-l-real", extension: "txt", subdirectory: "adb")), [
            AdbDevice(id: "29091FDH200FEN", model: "Pixel_7", state: "device"),
            AdbDevice(id: "d77de316", model: "GM1910", state: "device"),
        ])
        XCTAssertEqual(AdbParsers.activity(try fixture("dumpsys-activity-oneplus", extension: "txt", subdirectory: "adb")),
                       "net.oneplus.launcher/.Launcher")
        XCTAssertEqual(AdbParsers.activity(try fixture("dumpsys-activity-pixel", extension: "txt", subdirectory: "adb")),
                       "com.google.android.apps.nexuslauncher/.NexusLauncherActivity")
        let hierarchy = try XCTUnwrap(AdbParsers.hierarchy(try fixture("uiautomator-tty-pixel", extension: "txt", subdirectory: "adb")))
        XCTAssertTrue(String(decoding: hierarchy, as: UTF8.self).hasPrefix("<?xml"))
        XCTAssertTrue(String(decoding: hierarchy, as: UTF8.self).hasSuffix("</hierarchy>"))
    }

    func testHitTestSkipsWindowSizedContainers() throws {
        let hierarchy = try fixture("uiautomator-launcher-oneplus", extension: "xml", subdirectory: "adb")
        XCTAssertTrue(HitTest.views(for: CGRect(x: 469, y: 1312, width: 0, height: 0), hierarchyXML: hierarchy).isEmpty)
        XCTAssertTrue(HitTest.views(for: CGRect(x: 137, y: 660, width: 690, height: 429), hierarchyXML: hierarchy).isEmpty)
    }

    func testLocateUsesExecutableOverride() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("adb")
        XCTAssertTrue(FileManager.default.createFile(atPath: executable.path, contents: Data()))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        XCTAssertEqual(Adb.locate(override: executable.path), executable)
        XCTAssertNotEqual(Adb.locate(override: directory.appendingPathComponent("missing").path), directory.appendingPathComponent("missing"))
    }

    func testProcessRunnerDrainsLargeOutput() async throws {
        let result = try await ProcessRunner.run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            args: ["-c", "head -c 1200000 /dev/zero; head -c 1200000 /dev/zero >&2"],
            timeout: 5
        )
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout.count, 1_200_000)
        XCTAssertEqual(result.stderr.count, 1_200_000)
    }

    func testProcessRunnerTimesOutAndTerminates() async throws {
        let start = Date()
        do {
            _ = try await ProcessRunner.run(
                executable: URL(fileURLWithPath: "/bin/sleep"),
                args: ["5"],
                timeout: 1
            )
            XCTFail("Expected timeout")
        } catch let error as UIBoardError {
            guard case .timeout = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testAdbPublicOperationsAndIndependentFacts() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fakeAdb = directory.appendingPathComponent("fake-adb")
        let script = """
        #!/bin/sh
        case "$*" in
          "devices -l") printf 'List of devices attached\\nserial device model:Pixel_7\\n' ;;
          *"screencap -p"*) cat '\(directory.path)/shot.png' ;;
          *"failure"*"wm density") exit 2 ;;
          *"failure"*"dumpsys activity activities"*) printf 'topResumedActivity=x com.example/.MainActivity y\\n' ;;
          *"failure"*"uiautomator dump /dev/tty") printf '<hierarchy></hierarchy>trailer' ;;
          *"wm density") sleep 1; printf 'Physical density: 420\\nOverride density: 480\\n' ;;
          *"dumpsys activity activities"*) sleep 1; printf 'topResumedActivity=x com.example/.MainActivity y\\n' ;;
          *"uiautomator dump /dev/tty") sleep 1; printf '<hierarchy></hierarchy>trailer' ;;
          *) exit 2 ;;
        esac
        """
        try Data(script.utf8).write(to: fakeAdb)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAdb.path)
        try Self.png.write(to: directory.appendingPathComponent("shot.png"))

        let adb = Adb(executable: fakeAdb)
        let devices = try await adb.devices()
        let screenshot = try await adb.screencap(serial: "serial")
        XCTAssertEqual(devices, [AdbDevice(id: "serial", model: "Pixel_7", state: "device")])
        XCTAssertEqual(screenshot, Self.png)
        let factsStart = Date()
        let facts = await adb.facts(serial: "serial", model: "Pixel_7")
        XCTAssertLessThan(Date().timeIntervalSince(factsStart), 2.5)
        XCTAssertEqual(facts.serial, "serial")
        XCTAssertEqual(facts.model, "Pixel_7")
        XCTAssertEqual(facts.densityDpi, 480)
        XCTAssertEqual(facts.activity, "com.example/.MainActivity")
        XCTAssertEqual(facts.hierarchyXML, Data("<hierarchy></hierarchy>".utf8))

        let partialFacts = await adb.facts(serial: "failure", model: nil)
        XCTAssertNil(partialFacts.densityDpi)
        XCTAssertEqual(partialFacts.activity, "com.example/.MainActivity")
        XCTAssertEqual(partialFacts.hierarchyXML, Data("<hierarchy></hierarchy>".utf8))
    }

    // MARK: screencap

    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array("payload".utf8)
        + [0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
    static let warning = Data("[Warning] Multiple displays were found\n".utf8)

    func testPNGIsCutOutOfSurroundingDeviceText() {
        let extracted = AdbParsers.png(Self.warning + Self.png + Data("trailer\n".utf8))
        XCTAssertEqual(extracted, Self.png)
        XCTAssertEqual(extracted?.startIndex, 0)
        XCTAssertNil(AdbParsers.png(Data("bad screenshot".utf8)))
        XCTAssertNil(AdbParsers.png(Self.png.dropLast(12)))                          // cut short: no IEND
        XCTAssertNil(AdbParsers.png(Self.png.suffix(12) + Self.png.dropLast(12)))    // IEND only before the signature
    }

    func testScreencapRetriesOnceAfterADroppedConnection() async throws {
        let (adb, calls) = try screencapAdb([Data(), Self.png])
        let screenshot = try await adb.screencap(serial: "s")
        XCTAssertEqual(screenshot, Self.png)
        XCTAssertEqual(calls(), 2)
    }

    func testScreencapReportsADroppedConnection() async throws {
        let cutShort = Self.png.prefix(20)
        for output in [Data(), Data("\n".utf8), cutShort, Self.warning + cutShort] {
            let (adb, calls) = try screencapAdb([output])
            let reason = await captureFailure(adb)
            XCTAssertTrue(reason?.hasPrefix("the connection to the phone dropped") == true, "\(output): \(reason ?? "nil")")
            XCTAssertEqual(calls(), 2)
        }
    }

    func testScreencapShowsWhatTheDeviceSaid() async throws {
        let (adb, _) = try screencapAdb([Data("  bad screenshot\n".utf8)])
        let reason = await captureFailure(adb)
        XCTAssertEqual(reason, "bad screenshot")
        XCTAssertEqual(UIBoardError.adbCaptureFailed("bad screenshot").localizedDescription, "Android capture failed: bad screenshot")

        let (chatty, _) = try screencapAdb([Data(("\n" + String(repeating: "x", count: 400)).utf8)])
        let truncated = await captureFailure(chatty)
        XCTAssertEqual(truncated, String(repeating: "x", count: 300))
    }

    func testScreencapReturnsThePNGFromTheDevice() async throws {
        let (adb, calls) = try deviceAdb(screencap: "cat shot.png")
        let screenshot = try await adb.screencap(serial: "s")
        XCTAssertEqual(screenshot, Self.png)
        XCTAssertEqual(calls(), 1)
    }

    func testScreencapReportsAScreenThatBlocksScreenshots() async throws {
        // Android ≤ 11 with a FLAG_SECURE window on screen: screencap exits 1 and prints nothing.
        let (adb, calls) = try deviceAdb(screencap: "exit 1")
        let reason = await captureFailure(adb)
        XCTAssertTrue(reason?.hasPrefix("this screen blocks screenshots (FLAG_SECURE)") == true, reason ?? "nil")
        XCTAssertEqual(calls(), 1)
    }

    func testScreencapShowsWhyTheDeviceFailed() async throws {
        let (adb, calls) = try deviceAdb(screencap: "echo 'Capturing failed.' >&2; exit 1")
        let reason = await captureFailure(adb)
        XCTAssertEqual(reason, "Capturing failed.")
        XCTAssertEqual(calls(), 1)
    }

    func testScreencapDoesNotRetryAFailedCommand() async throws {
        let (adb, calls) = try screencapAdb([Data("error: device 's' not found\n".utf8)], status: 1)
        do {
            _ = try await adb.screencap(serial: "s")
            XCTFail("Expected processFailed")
        } catch let error as UIBoardError {
            guard case .processFailed(status: 1, _) = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(calls(), 1)
    }

    /// A fake adb whose n-th call prints `outputs[n]` (the last one repeats) and exits with `status`; `calls`
    /// counts how often it ran.
    private func screencapAdb(_ outputs: [Data], status: Int32 = 0) throws -> (adb: AdbImplementation, calls: () -> Int) {
        let directory = try temporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        for (index, output) in outputs.enumerated() {
            try output.write(to: directory.appendingPathComponent("out\(index + 1)"))
        }
        return try countingAdb(in: directory, body: """
        if [ $n -le \(outputs.count) ]; then cat "$d/out$n"; else cat "$d/out\(outputs.count)"; fi
        exit \(status)
        """)
    }

    /// A fake adb that runs the exec-out command the way adbd does (`sh -c`, the device's stderr into stdout)
    /// against a fake `screencap` with `screencap` as its body; `shot.png` sits next to it.
    private func deviceAdb(screencap: String) throws -> (adb: AdbImplementation, calls: () -> Int) {
        let directory = try temporaryDirectory()
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try Self.png.write(to: directory.appendingPathComponent("shot.png"))
        let device = directory.appendingPathComponent("screencap")
        try Data("#!/bin/sh\ncd \"$(dirname \"$0\")\"\n\(screencap)\n".utf8).write(to: device)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: device.path)
        return try countingAdb(in: directory, body: """
        shift 3   # -s <serial> exec-out
        PATH="$d:$PATH" exec sh -c "$*" 2>&1
        """)
    }

    /// A fake adb running `body` with `$d` (its directory) and `$n` (this call's number) set.
    private func countingAdb(in directory: URL, body: String) throws -> (adb: AdbImplementation, calls: () -> Int) {
        let script = """
        #!/bin/sh
        d='\(directory.path)'
        n=$(( $(cat "$d/calls" 2>/dev/null || echo 0) + 1 )); echo $n > "$d/calls"
        \(body)
        """
        let executable = directory.appendingPathComponent("fake-adb")
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let calls = {
            let text = try? String(contentsOf: directory.appendingPathComponent("calls"), encoding: .utf8)
            return Int(text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
        }
        return (AdbImplementation(executable: executable, retryDelay: 0), calls)
    }

    private func captureFailure(_ adb: AdbImplementation) async -> String? {
        do {
            _ = try await adb.screencap(serial: "s")
            return nil
        } catch let UIBoardError.adbCaptureFailed(reason) {
            return reason
        } catch {
            return "unexpected: \(error)"
        }
    }
}

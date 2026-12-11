import CoreGraphics
import Foundation
import XCTest
@testable import UIBoardCore

final class IDeviceTests: XCTestCase {
    func testParsersReadRealToolOutput() throws {
        // USB and Wi-Fi entries mixed; a phone on both appears once, in USB order.
        XCTAssertEqual(IDeviceParsers.usbUDIDs(try fixture("idevice_id", extension: "txt", subdirectory: "idevice")),
                       ["00008030-0000000000000001", "00008110-0000000000000002"])
        XCTAssertEqual(IDeviceParsers.usbUDIDs(Data("[]\n".utf8)), [])

        let info = try fixture("ideviceinfo", extension: "txt", subdirectory: "idevice")
        XCTAssertEqual(IDeviceParsers.info("DeviceName", in: info), "Carl’s iPhone")
        XCTAssertEqual(IDeviceParsers.info("ProductType", in: info), "iPhone12,1")
        XCTAssertEqual(IDeviceParsers.info("ProductVersion", in: info), "27.2")
        XCTAssertNil(IDeviceParsers.info("DieID", in: info))        // an Integer, not a String
        XCTAssertNil(IDeviceParsers.info("SerialNumber", in: info))  // absent

        XCTAssertEqual(IDeviceParsers.amfiEnabled(Data("Enabled: true\n".utf8)), true)
        XCTAssertEqual(IDeviceParsers.amfiEnabled(Data("  Enabled: false\n".utf8)), false)
        XCTAssertNil(IDeviceParsers.amfiEnabled(Data("Device not found: DeviceNotFound\n".utf8)))
    }

    func testParsersIgnoreColorsAndDecodeRustEscapes() {
        XCTAssertEqual(IDeviceParsers.stripANSI("\u{1B}[33mUnknown flag\u{1B}[39m \u{1B}[94m\u{1B}[0;1mx"), "Unknown flag x")
        let colored = Data("\u{1B}[32m\"DeviceName\": String(\n  \"Lab \\\"QA\\\" \\\\ 1\\u{1f4f1}\\n\",\n)\u{1B}[0m".utf8)
        XCTAssertEqual(IDeviceParsers.info("DeviceName", in: colored), "Lab \"QA\" \\ 1📱\n")
        XCTAssertNil(IDeviceParsers.debugString(after: "udid:", in: "udid: \"unterminated"))
        XCTAssertNil(IDeviceParsers.debugString(after: "udid:", in: "udid: 42, other: \"not mine\""))
    }

    func testClassifiesToolErrors() {
        let panic = "thread 'main' panicked at src/screenshot.rs:42:10:\nFailed to connect: ServiceNotFound\nnote: run with `RUST_BACKTRACE=1` environment variable to display a backtrace\n"
        XCTAssertEqual(IDeviceParsers.classify(panic), .developerModeDisabled)
        XCTAssertEqual(IDeviceParsers.classify("Error: Developer mode is not enabled"), .developerModeDisabled)
        for untrusted in ["Error: InvalidHostID", "PairingDialogResponsePending", "pairing trust dialog pending",
                          "UserDeniedPairing", "PasswordProtected", "device locked", "failed to read the pairing file"] {
            XCTAssertEqual(IDeviceParsers.classify(untrusted), .untrusted, untrusted)
        }
        XCTAssertEqual(IDeviceParsers.classify("Device not found: DeviceNotFound\n"), .unavailable("Device not found: DeviceNotFound"))
        XCTAssertEqual(IDeviceParsers.classify("thread 'main' panicked at x.rs:1:1:\nFailed to connect: Socket\nnote: run with x"),
                       .unavailable("Failed to connect: Socket"))
        XCTAssertEqual(IDeviceParsers.classify(""), .unavailable("no response from the device"))
    }

    func testStatusHintExplainsEveryStateButReady() {
        func hint(_ state: IOSDeviceState) -> String? { IOSDevice(id: "u", state: state).statusHint }
        XCTAssertNil(hint(.ready))
        XCTAssertTrue(hint(.developerModeDisabled)?.contains("Developer Mode") == true)
        XCTAssertTrue(hint(.untrusted)?.contains("Trust This Computer") == true)
        XCTAssertEqual(hint(.unavailable("Device not found")), "Unavailable — Device not found")
    }

    func testScaleIsLookedUpByShortAndLongEdge() {
        XCTAssertEqual(IOSDeviceScale.scale(for: CGSize(width: 828, height: 1792)), 2)
        XCTAssertEqual(IOSDeviceScale.scale(for: CGSize(width: 1792, height: 828)), 2)     // landscape
        XCTAssertEqual(IOSDeviceScale.scale(for: CGSize(width: 1080, height: 2340)), 2.88) // mini panel
        XCTAssertEqual(IOSDeviceScale.scale(for: CGSize(width: 1125, height: 2436)), 3)    // mini render buffer
        XCTAssertEqual(IOSDeviceScale.scale(for: CGSize(width: 1920, height: 1080)), 2.61) // Plus panel
        XCTAssertEqual(IOSDeviceScale.scale(for: CGSize(width: 1179, height: 2556)), 3)
        XCTAssertEqual(IOSDeviceScale.scale(for: CGSize(width: 2752, height: 2064)), 2)    // iPad Pro 13" landscape
        XCTAssertNil(IOSDeviceScale.scale(for: CGSize(width: 1000, height: 1000)))
    }

    func testAllBlackMeansEveryPixelIsZeroInAnyColorSpace() throws {
        XCTAssertTrue(ImageCodec.isAllBlack(solidImage(width: 30, height: 60, rgb: 0x000000)))
        XCTAssertFalse(ImageCodec.isAllBlack(solidImage(width: 30, height: 60, rgb: 0x1C1C1E)))   // dark mode background
        XCTAssertFalse(ImageCodec.isAllBlack(onePixel(white: true, onBlack: 30, 60)))

        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 16, bytesPerRow: 0,
                                              space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(colorSpace: p3, components: [0, 0, 0, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        XCTAssertTrue(ImageCodec.isAllBlack(try XCTUnwrap(context.makeImage())))
        // Through PNG, as the screenshot arrives.
        XCTAssertTrue(ImageCodec.isAllBlack(try ImageIngest.decode(try ImageIngest.png(try XCTUnwrap(context.makeImage())))))
    }

    func testFactsNameTheDeviceButNeverItsUDID() {
        let idevice = IDevice(toolsExecutable: URL(fileURLWithPath: "/x"), listExecutable: URL(fileURLWithPath: "/y"))
        let phone = IOSDevice(id: "00008030-0000000000000001", name: "Carl’s iPhone", productType: "iPhone12,1",
                              productVersion: "27.2", state: .ready)
        XCTAssertEqual(idevice.facts(for: phone, imageSize: CGSize(width: 828, height: 1792)),
                       DeviceFacts(serial: "iPhone12,1", model: "Carl’s iPhone", source: .ios, scale: 2))
        XCTAssertNil(idevice.facts(for: phone, imageSize: CGSize(width: 10, height: 10)).scale)
        XCTAssertEqual(idevice.facts(for: IOSDevice(id: "u", state: .ready), imageSize: .zero).serial, "")
    }

    func testLocateNeedsBothToolsAndPrefersTheOverride() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let tools = try executable("idevice-tools", in: directory, script: "#!/bin/sh\n")
        XCTAssertNotEqual(IDevice.locate(override: directory.path)?.toolsExecutable, tools)   // idevice_id missing
        let list = try executable("idevice_id", in: directory, script: "#!/bin/sh\n")
        for override in [directory.path, tools.path, list.path] {
            let found = try XCTUnwrap(IDevice.locate(override: override), override)
            XCTAssertEqual(found.toolsExecutable, tools)
            XCTAssertEqual(found.listExecutable, list)
        }
        let candidates = IDeviceImplementation.candidates(override: nil).map(\.tools.path)
        XCTAssertEqual(candidates.first, ToolInstaller.managedIDeviceDir.appendingPathComponent("idevice-tools").path)
        XCTAssertEqual(candidates.dropFirst().first, "/opt/homebrew/bin/idevice-tools")
    }

    func testDevicesScreenshotsAndErrorsThroughFakeTools() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let idevice = try fakeTools(in: directory)

        let devices = try await idevice.devices()
        XCTAssertEqual(devices.map(\.id), ["ready", "devmode", "untrusted", "gone"])
        XCTAssertEqual(devices.map(\.state), [.ready, .developerModeDisabled, .untrusted,
                                              .unavailable("Device not found: DeviceNotFound")])
        XCTAssertEqual(devices[0], IOSDevice(id: "ready", name: "Carl’s iPhone", productType: "iPhone12,1",
                                             productVersion: "27.2", state: .ready))

        let png = try await idevice.screenshot(udid: "ready")
        XCTAssertEqual(try ImageIngest.decode(png).width, 30)
        let failures: [(udid: String, error: UIBoardError)] = [
            ("black", .iosScreenOff),
            ("gone", .iosCaptureFailed("Device not found: DeviceNotFound")),   // exits 0 without a file
            ("devmode", .iosDeveloperModeDisabled),                            // Rust panic, exit 101
            ("untrusted", .iosUntrusted),
            ("notpng", .iosCaptureFailed("the device did not return a PNG")),
        ]
        for (udid, expected) in failures {
            do {
                _ = try await idevice.screenshot(udid: udid)
                XCTFail("\(udid): expected \(expected)")
            } catch {
                XCTAssertEqual(error as? UIBoardError, expected, udid)
            }
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("UIBoard-") && $0.hasSuffix(".png") }
        XCTAssertEqual(leftovers, [], "screenshot temp files are cleaned up")

        try await idevice.revealDeveloperMode(udid: "devmode")
        do {
            try await idevice.revealDeveloperMode(udid: "gone")
            XCTFail("expected an error for an unplugged phone")
        } catch {
            XCTAssertEqual(error as? UIBoardError, .iosCaptureFailed("Device not found: DeviceNotFound"))
        }
    }

    // MARK: Helpers

    /// idevice-tools exits 0 on most errors and only writes stderr; the fakes do the same.
    private func fakeTools(in directory: URL) throws -> IDevice {
        let info = directory.appendingPathComponent("info.txt")
        try fixture("ideviceinfo", extension: "txt", subdirectory: "idevice").write(to: info)
        let good = directory.appendingPathComponent("good.png")
        try ImageIngest.png(solidImage(width: 30, height: 60, rgb: 0x336699)).write(to: good)
        let black = directory.appendingPathComponent("black.png")
        try ImageIngest.png(solidImage(width: 30, height: 60, rgb: 0x000000)).write(to: black)
        let list = try executable("idevice_id", in: directory, script: """
        #!/bin/sh
        for udid in ready devmode untrusted gone; do
          printf '    UsbmuxdDevice {\\n        connection_type: Usb,\\n        udid: "%s",\\n    },\\n' "$udid"
        done
        """)
        let tools = try executable("idevice-tools", in: directory, script: """
        #!/bin/sh
        notfound() { echo "Device not found: DeviceNotFound" >&2; exit 0; }
        case "$2 $3 $4" in
          "ready ideviceinfo "|"devmode ideviceinfo ") cat '\(info.path)' ;;
          "ready amfi status") echo "Enabled: true" ;;
          "devmode amfi status") echo "Enabled: false" ;;
          "untrusted "*) printf '\\033[31mError: InvalidHostID\\033[0m\\n' >&2 ;;
          "gone "*) notfound ;;
          "devmode amfi show") ;;
          "ready screenshot "*) cp '\(good.path)' "$4"; echo "Screenshot saved to: $4" ;;
          "black screenshot "*) cp '\(black.path)' "$4" ;;
          "devmode screenshot "*) printf "thread 'main' panicked at src/main.rs:1:1:\\nFailed to connect: ServiceNotFound\\n" >&2; exit 101 ;;
          "notpng screenshot "*) printf 'nope' > "$4" ;;
          *) echo "unexpected: $*" >&2; exit 2 ;;
        esac
        """)
        return IDevice(toolsExecutable: tools, listExecutable: list)
    }

    private func executable(_ name: String, in directory: URL, script: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func onePixel(white: Bool, onBlack width: Int, _ height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: height / 2, width: 1, height: 1))
        return context.makeImage()!
    }
}

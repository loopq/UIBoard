import CoreGraphics
import Foundation

/// idevice-tools prints Rust `Debug` output. Pinned to upstream build 49e9584 (see ToolInstallerImplementation)
/// so the shapes parsed here don't move under us.
enum IDeviceParsers {
    static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
    }

    /// `[ UsbmuxdDevice { connection_type: Usb, udid: "…", device_id: 2 }, … ]`; Wi-Fi entries are skipped.
    static func usbUDIDs(_ data: Data) -> [String] {
        var seen = Set<String>()
        return text(data).components(separatedBy: "UsbmuxdDevice").dropFirst().compactMap { block in
            guard block.contains("connection_type: Usb"),
                  let udid = debugString(after: "udid:", in: block),
                  seen.insert(udid).inserted
            else { return nil }
            return udid
        }
    }

    /// A string value of `ideviceinfo`: `"DeviceName": String(\n    "Carl’s iPhone",\n),`.
    static func info(_ key: String, in data: Data) -> String? {
        debugString(after: "\"\(key)\": String(", in: text(data))
    }

    /// `amfi status` prints `Enabled: true` or `Enabled: false`.
    static func amfiEnabled(_ data: Data) -> Bool? {
        for line in text(data).split(whereSeparator: \.isNewline) {
            switch line.trimmingCharacters(in: .whitespaces) {
            case "Enabled: true": return true
            case "Enabled: false": return false
            default: continue
            }
        }
        return nil
    }

    /// Error names and messages from the idevice crate (both forms appear, depending on the code path).
    static let developerModeSignals = ["ServiceNotFound", "service not found", "Developer mode is not enabled"]
    static let untrustedSignals = [
        "InvalidHostID", "PairingDialog", "pairing trust dialog", "UserDeniedPairing", "user denied pairing",
        "PasswordProtected", "DeviceLocked", "device locked", "PairRecord", "pairing file",
    ]

    static func classify(_ stderr: String) -> IOSDeviceState {
        if developerModeSignals.contains(where: stderr.localizedCaseInsensitiveContains) { return .developerModeDisabled }
        if untrustedSignals.contains(where: stderr.localizedCaseInsensitiveContains) { return .untrusted }
        return .unavailable(reason(stderr))
    }

    /// stderr without colors and Rust panic boilerplate ("thread 'main' panicked at …", "note: run with …").
    static func reason(_ stderr: String) -> String {
        let lines = stripANSI(stderr).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("thread '") && !$0.hasPrefix("note: ") }
        return lines.isEmpty ? "no response from the device" : lines.joined(separator: " ")
    }

    /// The Rust-escaped string literal right after `marker`, with only whitespace in between.
    static func debugString(after marker: String, in text: String) -> String? {
        guard let start = text.range(of: marker)?.upperBound,
              let open = text[start...].firstIndex(of: "\""),
              text[start..<open].allSatisfy(\.isWhitespace)
        else { return nil }
        var rest = text[text.index(after: open)...]
        var value = ""
        while let character = rest.popFirst() {
            switch character {
            case "\"": return value
            case "\\":
                guard let unescaped = unescape(&rest) else { return nil }
                value += unescaped
            default: value.append(character)
            }
        }
        return nil
    }

    /// The character after a backslash: `\n` `\t` `\r` `\0` `\u{…}`, or itself (`\"` `\\` `\'`).
    private static func unescape(_ rest: inout Substring) -> String? {
        guard let character = rest.popFirst() else { return nil }
        switch character {
        case "n": return "\n"
        case "t": return "\t"
        case "r": return "\r"
        case "0": return "\0"
        case "u":
            guard rest.first == "{", let close = rest.firstIndex(of: "}"),
                  let code = UInt32(rest[rest.index(after: rest.startIndex)..<close], radix: 16),
                  let scalar = Unicode.Scalar(code)
            else { return nil }
            rest = rest[rest.index(after: close)...]
            return String(Character(scalar))
        default: return String(character)
        }
    }

    private static func text(_ data: Data) -> String {
        stripANSI(String(decoding: data, as: UTF8.self))
    }
}

struct IDeviceImplementation {
    static let toolsName = "idevice-tools"
    static let listName = "idevice_id"

    let tools: URL
    let list: URL

    static func locate(override: String?) -> (tools: URL, list: URL)? {
        let fileManager = FileManager.default
        return candidates(override: override).first {
            fileManager.isExecutableFile(atPath: $0.tools.path) && fileManager.isExecutableFile(atPath: $0.list.path)
        }
    }

    /// Unlike adb, the downloaded copy beats Homebrew's: there is no shared daemon to fight over, and only the
    /// pinned version is known to print what IDeviceParsers reads. An explicit choice in Settings still wins.
    static func candidates(override: String?) -> [(tools: URL, list: URL)] {
        var directories = [ToolInstallerImplementation.ideviceDirectory, URL(fileURLWithPath: "/opt/homebrew/bin"),
                           URL(fileURLWithPath: "/usr/local/bin")]
        var pairs: [(tools: URL, list: URL)] = []
        if let override, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                directories.insert(url, at: 0)
            } else if url.lastPathComponent == listName {   // picked its sibling: take the pair in that folder
                directories.insert(url.deletingLastPathComponent(), at: 0)
            } else {
                pairs.append((url, url.deletingLastPathComponent().appendingPathComponent(listName)))
            }
        }
        return pairs + directories.map { ($0.appendingPathComponent(toolsName), $0.appendingPathComponent(listName)) }
    }

    func devices() async throws -> [IOSDevice] {
        let result = try await ProcessRunner.run(executable: list, args: [], timeout: 3)
        guard result.status == 0 else {
            throw UIBoardError.processFailed(status: result.status, stderr: String(decoding: result.stderr, as: UTF8.self))
        }
        var devices: [IOSDevice] = []
        for udid in IDeviceParsers.usbUDIDs(result.stdout) {   // ~0.15 s each; one phone is the common case
            devices.append(await device(udid))
        }
        return devices
    }

    private func device(_ udid: String) async -> IOSDevice {
        async let info = try? ProcessRunner.run(executable: tools, args: ["--udid", udid, "ideviceinfo"], timeout: 5)
        async let amfi = try? ProcessRunner.run(executable: tools, args: ["--udid", udid, "amfi", "status"], timeout: 5)
        let (infoResult, amfiResult) = await (info, amfi)
        let infoOutput = infoResult?.stdout ?? Data()
        let infoErrors = String(decoding: infoResult?.stderr ?? Data(), as: UTF8.self)
        let amfiErrors = String(decoding: amfiResult?.stderr ?? Data(), as: UTF8.self)

        let state: IOSDeviceState
        if IDeviceParsers.classify(infoErrors) == .untrusted {
            state = .untrusted
        } else if let enabled = IDeviceParsers.amfiEnabled(amfiResult?.stdout ?? Data()) {
            state = enabled ? .ready : .developerModeDisabled
        } else {
            state = IDeviceParsers.classify(amfiErrors.isEmpty ? infoErrors : amfiErrors)
        }
        return IOSDevice(
            id: udid,
            name: IDeviceParsers.info("DeviceName", in: infoOutput),
            productType: IDeviceParsers.info("ProductType", in: infoOutput),
            productVersion: IDeviceParsers.info("ProductVersion", in: infoOutput),
            state: state
        )
    }

    func revealDeveloperMode(udid: String) async throws {
        let result = try await ProcessRunner.run(executable: tools, args: ["--udid", udid, "amfi", "show"], timeout: 5)
        let stderr = IDeviceParsers.stripANSI(String(decoding: result.stderr, as: UTF8.self))
        guard result.status == 0, stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Self.error(for: stderr)
        }
    }

    func screenshot(udid: String) async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("UIBoard-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try await ProcessRunner.run(executable: tools, args: ["--udid", udid, "screenshot", file.path], timeout: 15)
        // Exit status 0 proves nothing: an unplugged phone exits 0 with only "Device not found" on stderr.
        guard result.status == 0, let data = FileManager.default.contents(atPath: file.path), !data.isEmpty else {
            throw Self.error(for: String(decoding: result.stderr, as: UTF8.self))
        }
        guard data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else {
            throw UIBoardError.iosCaptureFailed("the device did not return a PNG")
        }
        guard !ImageCodec.isAllBlack(try ImageCodec.decode(data)) else { throw UIBoardError.iosScreenOff }
        return data
    }

    static func error(for stderr: String) -> UIBoardError {
        switch IDeviceParsers.classify(stderr) {
        case .developerModeDisabled: .iosDeveloperModeDisabled
        case .untrusted: .iosUntrusted
        default: .iosCaptureFailed(IDeviceParsers.reason(stderr))
        }
    }
}

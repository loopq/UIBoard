import Foundation

enum AdbParsers {
    /// `serial state… key:value…`. The state can be several words ("no permissions", maybe followed by a
    /// parenthesized help text), so it is every token up to the first `key:value` or `(`.
    static func devices(_ data: Data) -> [AdbDevice] {
        lines(data).compactMap { line in
            guard !line.hasPrefix("List of devices attached"), !line.hasPrefix("*") else { return nil }
            let fields = line.split(whereSeparator: \Character.isWhitespace).map(String.init)
            let state = fields.dropFirst().prefix { !$0.contains(":") && !$0.hasPrefix("(") }.joined(separator: " ")
            guard !state.isEmpty else { return nil }
            let model = fields.dropFirst(2)
                .first(where: { $0.hasPrefix("model:") })
                .map { String($0.dropFirst("model:".count)) }
            return AdbDevice(id: fields[0], model: model, state: state)
        }
    }

    static func density(_ data: Data) -> Int? {
        let values = lines(data).compactMap { line -> (override: Bool, value: Int)? in
            let isOverride = line.contains("Override density:")
            guard isOverride || line.contains("Physical density:") else { return nil }
            guard let value = line.split(separator: ":").last.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) else {
                return nil
            }
            return (isOverride, value)
        }
        return values.first(where: \.override)?.value ?? values.first?.value
    }

    static func activity(_ data: Data) -> String? {
        for line in lines(data) {
            for field in line.split(whereSeparator: \Character.isWhitespace) {
                let token = field.trimmingCharacters(in: CharacterSet(charactersIn: "{}[](),"))
                if token.contains("/") { return token }
            }
        }
        return nil
    }

    static func hierarchy(_ data: Data) -> Data? {
        let closing = Data("</hierarchy>".utf8)
        guard let range = data.range(of: closing) else { return nil }
        return data[data.startIndex..<range.upperBound]
    }

    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    private static let pngTrailer = Data([0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])   // IEND chunk

    /// The complete PNG inside `exec-out screencap` output. exec-out merges the device's stderr into stdout, so
    /// warnings can sit around the image; a dropped connection leaves the output empty or cut short, with rc=0.
    /// Copied out so the result starts at index 0 and doesn't pin the whole output.
    static func png(_ data: Data) -> Data? {
        guard let start = data.range(of: pngSignature),
              let end = data.range(of: pngTrailer, options: .backwards, in: start.upperBound..<data.endIndex)
        else { return nil }
        return Data(data[start.lowerBound..<end.upperBound])
    }

    private static let screencapExitMarker = "uiboard-screencap-exit="

    /// exec-out drops the device's exit status, so a screencap that exits 1 without a word (Android ≤ 11 with a
    /// FLAG_SECURE window on screen) would look exactly like a dropped connection. The device appends a status line
    /// only when screencap fails; a good capture's output is unchanged.
    static let screencapCommand = "screencap -p || echo \(screencapExitMarker)$?"

    /// Splits off the status line `screencapCommand` appends on failure. `failed` is false when the device never got
    /// that far, e.g. the connection dropped.
    static func screencapExit(_ data: Data) -> (output: Data, failed: Bool) {
        guard let marker = data.range(of: Data(screencapExitMarker.utf8), options: .backwards),
              marker.lowerBound == data.startIndex || data[marker.lowerBound - 1] == UInt8(ascii: "\n"),
              Int(String(decoding: data[marker.upperBound...], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) != nil
        else { return (data, false) }
        return (data[..<marker.lowerBound], true)
    }

    /// Why output without a complete PNG failed: text is the device's own message; a silent failure is a screen
    /// that blocks screenshots; no answer, or a PNG cut short, means the connection dropped.
    static func screencapFailure(_ data: Data) -> String {
        let (output, failed) = screencapExit(data)
        let text = output.range(of: pngSignature) == nil
            ? String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        if !text.isEmpty {
            return String(text.prefix(300)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return failed
            ? "this screen blocks screenshots (FLAG_SECURE), so the phone refused to capture it. If it's your app, turn FLAG_SECURE off (a debug build or the app's dev mode), reopen the screen, then capture again."
            : "the connection to the phone dropped. Check the USB cable, and quit other tools that bring their own adb (scrcpy, phone assistants, another Android SDK), then capture again."
    }

    private static func lines(_ data: Data) -> [Substring] {
        String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
    }
}

struct AdbImplementation {
    let executable: URL
    /// Before the one screencap retry: long enough for an adb server that another adb version just killed to be
    /// restarted by the retry's own client. Ceiling: one fixed retry; if devices often take longer to reappear,
    /// wait with `wait-for-device` (bounded) instead.
    var retryDelay: TimeInterval = 1

    static func locate(override: String?) -> URL? {
        candidates(override: override, environment: ProcessInfo.processInfo.environment).lazy
            .map { URL(fileURLWithPath: $0) }
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
    }

    /// The downloaded adb comes last: adb clients of different versions kill each other's server on port 5037,
    /// so any adb the Mac already has (Android Studio, Homebrew) must win.
    static func candidates(override: String?, environment: [String: String]) -> [String] {
        var paths: [String] = []
        if let override, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            paths.append((override as NSString).expandingTildeInPath)
        }
        if let androidHome = environment["ANDROID_HOME"], !androidHome.isEmpty {
            paths.append(URL(fileURLWithPath: androidHome).appendingPathComponent("platform-tools/adb").path)
        }
        paths += [
            ("~/Library/Android/sdk/platform-tools/adb" as NSString).expandingTildeInPath,
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            ToolInstaller.managedAdbURL.path,
        ]
        return paths
    }

    /// 15 s: a cold start forks the server, which waits up to 3 s for USB devices, and a freshly downloaded adb
    /// is scanned by XProtect on its first run.
    func devices() async throws -> [AdbDevice] {
        let result = try await checkedRun(args: ["devices", "-l"], timeout: 15)
        return AdbParsers.devices(result)
    }

    /// A dropped connection returns rc=0 with no complete PNG and no status from the device, so that case is retried
    /// once. A failure the device reported is final; a non-zero adb exit or a timeout is thrown as is.
    func screencap(serial: String) async throws -> Data {
        let args = ["-s", serial, "exec-out", AdbParsers.screencapCommand]
        var output = try await checkedRun(args: args, timeout: 10)
        if AdbParsers.png(output) == nil, !AdbParsers.screencapExit(output).failed {
            try await Task.sleep(for: .seconds(retryDelay))
            output = try await checkedRun(args: args, timeout: 10)
        }
        if let png = AdbParsers.png(output) { return png }
        throw UIBoardError.adbCaptureFailed(AdbParsers.screencapFailure(output))
    }

    func facts(serial: String, model: String?) async -> DeviceFacts {
        async let density = optional(args: ["-s", serial, "shell", "wm", "density"], timeout: 3, parser: AdbParsers.density)
        async let activity = optional(
            args: ["-s", serial, "shell", "dumpsys activity activities | grep -E 'topResumedActivity|mResumedActivity'"],
            timeout: 5,
            parser: AdbParsers.activity
        )
        async let hierarchy = optional(
            args: ["-s", serial, "exec-out", "uiautomator", "dump", "/dev/tty"],
            timeout: 8,
            parser: AdbParsers.hierarchy
        )
        return await DeviceFacts(
            serial: serial,
            model: model,
            densityDpi: density,
            activity: activity,
            hierarchyXML: hierarchy
        )
    }

    private func checkedRun(args: [String], timeout: TimeInterval) async throws -> Data {
        let result = try await ProcessRunner.run(executable: executable, args: args, timeout: timeout)
        guard result.status == 0 else {
            throw UIBoardError.processFailed(
                status: result.status,
                stderr: String(decoding: result.stderr, as: UTF8.self)
            )
        }
        return result.stdout
    }

    private func optional<T>(
        args: [String],
        timeout: TimeInterval,
        parser: @escaping (Data) -> T?
    ) async -> T? {
        do {
            return parser(try await checkedRun(args: args, timeout: timeout))
        } catch {
            return nil
        }
    }
}

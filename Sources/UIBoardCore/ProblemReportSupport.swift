import Foundation

/// The local diagnostic log: one event per line, `<ISO 8601 UTC> <event>`. Writes nothing until `start(at:)`, so
/// tests and `uiboard-export` never touch the user's log; only the app turns it on.
/// Ceiling: past `cap` bytes the file is rewritten to its last `keep` bytes, all under one lock. A few hundred lines
/// a day never needs rotation across files.
final class DiagnosticLog {
    static let shared = DiagnosticLog()

    let cap: Int
    let keep: Int
    private let lock = NSLock()
    private var url: URL?
    private let clock = ISO8601DateFormatter()

    init(cap: Int = 1_000_000, keep: Int = 512_000) {
        self.cap = cap
        self.keep = keep
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    /// nil turns logging off again.
    func start(at url: URL?) {
        lock.withLock { self.url = url }
    }

    func record(_ event: String) {
        lock.withLock {
            guard let url else { return }
            let line = Data("\(clock.string(from: Date())) \(Self.oneLine(event))\n".utf8)
            try? append(line, to: url)
        }
    }

    /// The last `maxBytes` of the log, starting at a whole line.
    func tail(maxBytes: Int) -> String {
        lock.withLock {
            guard let url, let data = try? Data(contentsOf: url) else { return "" }
            return String(decoding: Self.wholeLines(data.suffix(maxBytes), cut: data.count > maxBytes), as: UTF8.self)
        }
    }

    /// The newest `error:` event, without its timestamp.
    func lastError() -> String? {
        let prefix = "error: "
        return tail(maxBytes: cap).split(separator: "\n").reversed().lazy
            .compactMap { line in line.firstIndex(of: " ").map { line[line.index(after: $0)...] } }
            .first(where: { $0.hasPrefix(prefix) })
            .map { String($0.dropFirst(prefix.count)) }
    }

    /// Multi-line errors and stderr fold into one line so a line stays one event; NULs and other controls go.
    static func oneLine(_ event: String) -> String {
        var line = ""
        for scalar in event.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            if CharacterSet.newlines.contains(scalar) {
                line += " ⏎ "
            } else if scalar == "\t" {
                line += " "
            } else if !CharacterSet.controlCharacters.contains(scalar) {
                line.unicodeScalars.append(scalar)
            }
        }
        return line
    }

    private func append(_ line: Data, to url: URL) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path) {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try line.write(to: url)
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.write(contentsOf: line)
        if Int(size) + line.count > cap {
            let data = try Data(contentsOf: url)
            try Self.wholeLines(data.suffix(keep), cut: true).write(to: url, options: .atomic)
        }
    }

    /// Drops the partial first line of a suffix.
    private static func wholeLines(_ data: Data, cut: Bool) -> Data {
        guard cut, let newline = data.firstIndex(of: UInt8(ascii: "\n")) else { return Data(data) }
        return Data(data[data.index(after: newline)...])
    }
}

enum ProblemReportBuilder {
    static let tailBytes = 64 * 1024

    /// Order matters: the log tail is taken first, so the diagnostics' own commands stay out of this report, and
    /// nothing here talks to the adb server (`adb devices` with a different adb version would kill the server and
    /// erase the very conflict the report is meant to show).
    static func collect(
        installID: String,
        appVersion: String,
        adb: URL?,
        devices: String,
        candidates: [String] = AdbImplementation.candidates(override: nil, environment: ProcessInfo.processInfo.environment),
        log: DiagnosticLog = .shared
    ) async -> ProblemReport {
        let tail = log.tail(maxBytes: tailBytes)
        let lastError = log.lastError()
        return ProblemReport(
            id: String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased(),
            time: Date(),
            app: "uiboard",
            installID: installID,
            appVersion: appVersion,
            system: system,
            lastError: lastError,
            adb: await adbDiagnostics(selected: adb, candidates: candidates),
            devices: devices,
            log: tail,
            description: lastError ?? "",
            name: nil
        )
    }

    static func send(_ report: ProblemReport, to endpoint: URL, session: URLSession = .shared) async throws {
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoded(report)
        let response: URLResponse
        do {
            (_, response) = try await session.data(for: request)
        } catch {
            throw UIBoardError.reportFailed(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw UIBoardError.reportFailed("the server answered \(status).") }
    }

    /// One line of JSON (the server ingests JSON lines) with an ISO 8601 `time`: the default date encoding is seconds
    /// since 2001, which the server would read as 1994 and drop as past retention.
    static func encoded(_ report: ProblemReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(report.redacted())
    }

    static var system: String {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion) (\(osBuild)), \(arch)"
    }

    /// `operatingSystemVersionString` is localized ("版本15.7.9（版号24G830）"); the build comes from sysctl instead.
    private static var osBuild: String {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 0 else { return "unknown build" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0 else { return "unknown build" }
        return String(cString: buffer)
    }

    /// Which adb UIBoard uses, every candidate's version, and which binary runs the adb server on this Mac.
    static func adbDiagnostics(selected: URL?, candidates: [String]) async -> String {
        var lines = ["UIBoard uses: \(selected?.path ?? "no adb found")"]
        let servers = await adbServers()
        var seen = Set<String>()
        for path in [selected?.path].compactMap({ $0 }) + candidates where seen.insert(path).inserted {
            guard FileManager.default.isExecutableFile(atPath: path) else { continue }
            lines.append("\(path) → \(await version(of: URL(fileURLWithPath: path)))")
        }
        lines += servers.isEmpty ? ["server: none running"] : servers
        return lines.joined(separator: "\n")
    }

    /// `ps` shows the server only as `adb` (it was started through PATH), so the binary comes from `proc_pidpath`.
    private static func adbServers() async -> [String] {
        let ps = URL(fileURLWithPath: "/bin/ps")
        guard let result = try? await ProcessRunner.run(executable: ps, args: ["-axo", "pid=,args="], timeout: 3) else {
            return ["server: unavailable"]
        }
        return String(decoding: result.stdout, as: UTF8.self).split(separator: "\n")
            .filter { $0.contains("adb") && $0.contains("fork-server") }
            .compactMap { line in
                guard let pid = Int32(line.split(separator: " ").first ?? "") else { return nil }
                return "server pid \(pid): \(executablePath(of: pid) ?? "unknown")"
            }
    }

    private static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// `adb version` never contacts the server.
    private static func version(of adb: URL) async -> String {
        guard let result = try? await ProcessRunner.run(executable: adb, args: ["version"], timeout: 3), result.status == 0 else {
            return "unavailable"
        }
        let lines = String(decoding: result.stdout, as: UTF8.self).split(separator: "\n")
        return lines.dropFirst().first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "unavailable"
    }
}

enum Redaction {
    /// iOS UDIDs: `00008030-001A2D3E0C38802E` and the older 40 hex digits, not glued to more hex (a SHA-256 stays).
    private static let udids = [
        "(?<![0-9a-f])[0-9a-f]{8}-[0-9a-f]{16}(?![0-9a-f])",
        "(?<![0-9a-f])[0-9a-f]{40}(?![0-9a-f])",
    ].map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    static func apply(_ text: String, home: String = NSHomeDirectory()) -> String {
        let text = home.count > 1 ? text.replacingOccurrences(of: home, with: "~") : text
        return udids.reduce(text) { text, regex in
            regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "<udid>")
        }
    }
}

extension ProblemReport {
    public func redacted() -> ProblemReport {
        let clean = { (text: String) in Redaction.apply(text) }
        return ProblemReport(
            id: id, time: time, app: app, installID: installID, appVersion: appVersion,
            system: clean(system), lastError: lastError.map(clean), adb: clean(adb), devices: clean(devices),
            log: clean(log), description: clean(description), name: name.map(clean)
        )
    }

    /// Exactly what is sent, as readable text: shown in the form and put on the clipboard by Copy Report.
    public var preview: String {
        let report = redacted()
        let time = report.time.formatted(.iso8601)
        return """
        ID: \(report.id)   Time: \(time)
        From: \(report.name ?? "—")   Install: \(report.installID)
        UIBoard \(report.appVersion) · \(report.system)

        What happened:
        \(report.description)

        Last error:
        \(report.lastError ?? "—")

        adb:
        \(report.adb)

        Devices:
        \(report.devices.isEmpty ? "—" : report.devices)

        Log:
        \(report.log)
        """
    }
}

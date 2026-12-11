import Foundation

/// A zip to install as one directory. Every check runs on the staged copy, so a bad download never touches
/// the installed tool.
struct ToolPackage {
    var name: String
    var url: URL
    var sha256: String?        // pinned versions only; "latest" downloads can't be pinned
    var root: String?          // directory inside the zip that becomes the install directory; nil = the zip's top level
    var executables: [String]  // must exist; made 0755 because some zips (idevice-tools) store them as 0644
    var verify: (URL) async throws -> Void   // gets the staged directory
}

enum ToolInstallerImplementation {
    /// Upstream master 49e95846aede (jktcp 0.1.8). v0.1.68, the last release, drops out-of-order TCP segments
    /// without a duplicate ACK, so a 6.6 MB home-screen PNG waited on retransmit backoff for up to 13 s.
    /// No release carries the fix yet, so the CI build is re-hosted, unmodified, on this repo's
    /// `idevice-tools-49e9584` pre-release. Back to the official zip once upstream releases past 0.1.68.
    static let ideviceBuild = "49e9584"

    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("UIBoard", isDirectory: true)
    }

    static var adbDirectory: URL { supportDirectory.appendingPathComponent("platform-tools", isDirectory: true) }
    /// Named after the build, so a Mac holding an older one finds nothing here and offers the download again.
    static var ideviceDirectory: URL {
        supportDirectory.appendingPathComponent("idevice-tools-\(ideviceBuild)", isDirectory: true)
    }

    /// Signed by Google's Developer ID, not merely intact: an ad-hoc re-signed adb fails this.
    static let googleRequirement = #"=anchor apple generic and certificate leaf[subject.OU] = "EQHXZ8M8AV""#

    static let adb = ToolPackage(
        name: "adb",
        url: URL(string: "https://dl.google.com/android/repository/platform-tools-latest-darwin.zip")!,
        root: "platform-tools",
        executables: ["adb"],
        verify: { staged in
            let adb = staged.appendingPathComponent("adb")
            try await run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--verify", "--strict", "-R", googleRequirement, adb.path])
            try await run(adb, ["version"])   // `version` never starts the shared adb server
        }
    )

    static let idevice: ToolPackage = {
        #if arch(arm64)
        let (arch, sha256) = ("arm", "77aebbedd9aa6ffc2d45f75d20a08a486e793f428d1b0506b612e8bd44821c23")
        #else
        let (arch, sha256) = ("intel", "6593639e3f3463e96866bc1d22fc994449ae68cc6d76d292dea93a850c851154")
        #endif
        let tag = "idevice-tools-\(ideviceBuild)"
        return ToolPackage(
            name: "idevice-tools",
            url: URL(string: "https://github.com/loopq/UIBoard/releases/download/\(tag)/idevice-tools-macos-\(arch).zip")!,
            sha256: sha256,
            executables: [IDeviceImplementation.toolsName, IDeviceImplementation.listName],
            // The checksum pins the build (it still prints `0.1.68`); this only proves it runs on this Mac.
            verify: { staged in
                try await run(staged.appendingPathComponent(IDeviceImplementation.toolsName), ["--version"])
            }
        )
    }()

    /// Download → staging directory on the same volume → unzip → verify → atomic swap into `destination`.
    static func install(_ package: ToolPackage, at destination: URL) async throws -> URL {
        do {
            try await stageAndSwap(package, at: destination)
            return destination
        } catch {
            throw UIBoardError.toolInstallFailed("\(package.name) — \(error.localizedDescription)")
        }
    }

    private static func stageAndSwap(_ package: ToolPackage, at destination: URL) async throws {
        let fileManager = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let work = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: parent, create: true)
        defer { try? fileManager.removeItem(at: work) }

        let zip = work.appendingPathComponent("download.zip")
        try await download(package.url).write(to: zip)
        if let sha256 = package.sha256 {
            let digest = try await run(URL(fileURLWithPath: "/usr/bin/shasum"), ["-a", "256", zip.path])
            guard String(decoding: digest, as: UTF8.self).hasPrefix(sha256 + " ") else {
                throw Failure("the download doesn't match the pinned checksum")
            }
        }
        let extracted = work.appendingPathComponent("extracted", isDirectory: true)
        // --noqtn: no quarantine flag on the binaries, same as UpdateImplementation.install.
        try await run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", "--noqtn", zip.path, extracted.path])
        let staged = package.root.map { extracted.appendingPathComponent($0, isDirectory: true) } ?? extracted
        for name in package.executables {
            let path = staged.appendingPathComponent(name).path
            guard fileManager.fileExists(atPath: path) else { throw Failure("\(name) is missing from the download") }
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }
        try await package.verify(staged)

        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: staged)
        } else {
            try fileManager.moveItem(at: staged, to: destination)
        }
    }

    private static func download(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 120))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Failure("\(url.host ?? "the server") returned HTTP \(http.statusCode)")
        }
        return data
    }

    @discardableResult
    private static func run(_ tool: URL, _ args: [String]) async throws -> Data {
        let result = try await ProcessRunner.run(executable: tool, args: args, timeout: 60)
        guard result.status == 0 else {
            let stderr = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure("\(tool.lastPathComponent) failed: \(stderr)")
        }
        return result.stdout
    }

    struct Failure: LocalizedError {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }
}

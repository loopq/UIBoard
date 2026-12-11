import Foundation
import XCTest
@testable import UIBoardCore

final class ToolInstallerTests: XCTestCase {
    func testInstallsTheZipsRootDirectoryAsRunnableToolsAndReplacesTheOldInstall() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = try makeZip(in: root, root: "platform-tools", files: ["adb": "#!/bin/sh\necho adb-ok\n", "NOTICE.txt": "n"])
        let destination = try installedTool(in: root, named: "platform-tools")
        var verified: String?

        let installed = try await ToolInstallerImplementation.install(
            package(zip, root: "platform-tools", executables: ["adb"]) { staged in
                // Runs the staged copy: proves it is executable before anything is replaced.
                let result = try await ProcessRunner.run(executable: staged.appendingPathComponent("adb"), args: [], timeout: 5)
                verified = String(decoding: result.stdout, as: UTF8.self)
            },
            at: destination
        )

        XCTAssertEqual(installed, destination)
        XCTAssertEqual(verified, "adb-ok\n")
        XCTAssertEqual(try contents(of: destination), ["NOTICE.txt", "adb"])
        XCTAssertEqual(try permissions(destination.appendingPathComponent("adb")), 0o755)
        XCTAssertEqual(try contents(of: destination.deletingLastPathComponent()), ["platform-tools"])
    }

    func testTopLevelZipMatchingThePinnedChecksumInstallsIntoAFreshDirectory() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = try makeZip(in: root, root: nil, files: ["idevice-tools": "#!/bin/sh\n", "idevice_id": "#!/bin/sh\n", "iproxy": ""])
        let destination = root.appendingPathComponent("Support/idevice-tools", isDirectory: true)   // parent doesn't exist yet

        _ = try await ToolInstallerImplementation.install(
            package(zip, sha256: try sha256(of: zip), executables: ["idevice-tools", "idevice_id"]),
            at: destination
        )

        XCTAssertEqual(try contents(of: destination), ["idevice-tools", "idevice_id", "iproxy"])
        XCTAssertEqual(try permissions(destination.appendingPathComponent("idevice-tools")), 0o755)
        XCTAssertEqual(try permissions(destination.appendingPathComponent("idevice_id")), 0o755)
        XCTAssertEqual(try permissions(destination.appendingPathComponent("iproxy")), 0o644)   // only the listed ones
    }

    func testBadDownloadsFailWithoutTouchingTheInstalledTool() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let good = try makeZip(in: root.appendingPathComponent("good"), root: nil, files: ["tool": "#!/bin/sh\n"])
        let corrupt = root.appendingPathComponent("corrupt.zip")
        try Data("not a zip".utf8).write(to: corrupt)
        struct VerifyFailed: LocalizedError { var errorDescription: String? { "smoke test failed" } }

        let cases: [(name: String, package: ToolPackage, reason: String)] = [
            ("missing download", package(root.appendingPathComponent("nope.zip"), executables: ["tool"]), "tool —"),
            ("corrupt zip", package(corrupt, executables: ["tool"]), "ditto failed"),
            ("checksum", package(good, sha256: String(repeating: "0", count: 64), executables: ["tool"]), "pinned checksum"),
            ("missing executable", package(good, executables: ["tool", "other"]), "other is missing"),
            ("missing root", package(good, root: "platform-tools", executables: ["tool"]), "tool is missing"),
            ("verify", package(good, executables: ["tool"]) { _ in throw VerifyFailed() }, "smoke test failed"),
        ]
        for item in cases {
            let destination = try installedTool(in: root.appendingPathComponent(item.name), named: "tool-dir")
            do {
                _ = try await ToolInstallerImplementation.install(item.package, at: destination)
                XCTFail("installed a bad download: \(item.name)")
            } catch let UIBoardError.toolInstallFailed(message) {
                XCTAssertTrue(message.contains(item.reason), "\(item.name): \(message)")
            }
            XCTAssertEqual(try contents(of: destination), ["old.txt"], item.name)
            XCTAssertEqual(try contents(of: destination.deletingLastPathComponent()), ["tool-dir"], item.name)
        }
    }

    // MARK: Helpers

    private func package(_ zip: URL, sha256: String? = nil, root: String? = nil, executables: [String],
                         verify: @escaping (URL) async throws -> Void = { _ in }) -> ToolPackage {
        ToolPackage(name: "tool", url: zip, sha256: sha256, root: root, executables: executables, verify: verify)
    }

    /// Files stored 0644, like the idevice-tools release zips; `root` nil puts them at the zip's top level.
    private func makeZip(in directory: URL, root: String?, files: [String: String]) throws -> URL {
        let source = directory.appendingPathComponent("source/\(root ?? "flat")", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for (name, text) in files {
            let file = source.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        }
        let zip = directory.appendingPathComponent("tool.zip")
        try shell("/usr/bin/ditto", ["-c", "-k"] + (root == nil ? [] : ["--keepParent"]) + [source.path, zip.path])
        return zip
    }

    /// An already installed tool directory holding just old.txt.
    private func installedTool(in directory: URL, named name: String) throws -> URL {
        let destination = directory.appendingPathComponent("Support/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: destination.appendingPathComponent("old.txt"))
        return destination
    }

    private func contents(of directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    private func permissions(_ file: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int)
    }

    private func sha256(of file: URL) throws -> String {
        String(try shell("/usr/bin/shasum", ["-a", "256", file.path]).prefix(64))
    }

    @discardableResult
    private func shell(_ tool: String, _ args: [String]) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(tool) \(args.joined(separator: " "))")
        return String(decoding: data, as: UTF8.self)
    }
}

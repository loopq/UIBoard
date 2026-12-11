import AppKit
import SwiftUI
import UIBoardCore

struct SettingsView: View {
    @Environment(EditorModel.self) private var model
    @AppStorage(Prefs.workspacePath) private var workspacePath = Prefs.defaultWorkspace
    @AppStorage(Prefs.adbPath) private var adbPath = ""
    @AppStorage(Prefs.ideviceToolsPath) private var ideviceToolsPath = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Form {
                LabeledContent("Workspace") {
                    HStack(spacing: 12) {
                        path(workspacePath)
                        Button("Choose…") { chooseWorkspace() }
                    }
                }
                LabeledContent("adb (Android)") {
                    toolRow(.adb, override: $adbPath, detected: Adb.locate(override: nil),
                            downloaded: ToolInstaller.managedAdbURL)
                }
                LabeledContent("iOS Capture Tool") {
                    toolRow(.iosTool, override: $ideviceToolsPath, detected: IDevice.locate(override: nil)?.toolsExecutable,
                            downloaded: ToolInstaller.managedIDeviceDir.appendingPathComponent("idevice-tools"))
                }
                LabeledContent("Annotate Clipboard Image") {
                    HStack(spacing: 12) {
                        path("⇧⌘Y by default")
                        Button("Change…") { openKeyboardShortcuts() }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            Text("Keep paths free of spaces — the export path is passed to Claude / Codex as a command argument.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 24)
            Text("adb is Google's Android SDK Platform-Tools; downloading it means you accept the [Android SDK License](https://developer.android.com/studio/terms). The iOS Capture Tool is [idevice 49e9584](https://github.com/jkcoxson/idevice/tree/49e95846aede47a819177fcd51fcfbf92f1087a1) (MIT): the iPhone must trust this Mac and have Developer Mode on — no Xcode needed.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
            Text("Copy an image in any app, then press the shortcut to annotate it in a new tab. Image files and paths: right-click → Annotate in UIBoard. Change the shortcut in Keyboard Shortcuts → Services.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
        }
        .padding(.bottom, 20)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: adbPath) { Task { await model.refreshDevices(prompt: false) } }
        .onChange(of: ideviceToolsPath) { Task { await model.refreshDevices(prompt: false) } }
    }

    /// The path in use: the one chosen here, else what UIBoard finds itself (an existing install or its own
    /// download). Nothing found → Download, which turns into a spinner while it runs.
    private func toolRow(_ tool: CaptureTool, override: Binding<String>, detected: URL?, downloaded: URL) -> some View {
        HStack(spacing: 12) {
            path(override.wrappedValue.isEmpty ? (detected?.tildePath ?? "Not found") : override.wrappedValue)
                .foregroundStyle(override.wrappedValue.isEmpty ? .secondary : .primary)
            if !override.wrappedValue.isEmpty {
                Button("Reset") { override.wrappedValue = "" }
            } else if let detected {
                badge(detected.path == downloaded.path ? "Downloaded" : "Auto-detected")
            } else if model.installing.contains(tool) {
                ProgressView().controlSize(.small)
                Text("Downloading…").foregroundStyle(.secondary)
            } else {
                Button("Download") { Task { await model.install(tool) } }
            }
            Button("Choose…") { choose(tool, into: override) }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color(rgb: 0x1E8A3C))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color(rgb: 0x34C759).opacity(0.15)))
    }

    private func path(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chooseWorkspace() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { workspacePath = url.tildePath }
    }

    /// Services shortcuts live in System Settings; there is no deep link past the Keyboard pane.
    private func openKeyboardShortcuts() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// adb: the binary. iOS: idevice-tools, or the folder holding it and idevice_id.
    private func choose(_ tool: CaptureTool, into path: Binding<String>) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = tool == .iosTool
        if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
    }
}

import AppKit
import SwiftUI
import UIBoardCore

@main
struct UIBoardApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        ProblemReports.startLogging()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        ProblemReports.record("launch UIBoard \(version), macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
    }

    var body: some Scene {
        Window("UIBoard", id: "main") {
            EditorView()
                .environment(delegate.model)
                .labelStyle(.titleAndIcon)
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { UIBoardCommands(model: delegate.model) }

        Window("History", id: "history") {
            HistoryView().environment(delegate.model)
        }
        .defaultSize(width: 900, height: 640)

        Window("Report a Problem", id: "report") {
            ReportView().environment(delegate.model)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Settings {
            SettingsView().environment(delegate.model)   // shares download state with the device menu
        }
    }
}

/// Owns the model: images handed over at launch (Open With, Services) arrive before any window exists.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = EditorModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()   // pick up the Info.plist services after an install or update, no relogin
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Finder's Open With, or images dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        model.receive(urls)
    }

    /// Services: "Annotate in UIBoard" on image files in Finder, "Annotate Image Path in UIBoard" on a path
    /// selected as text (terminals). Selectors and menu titles are declared in scripts/bundle.sh.
    @objc func annotateImages(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        model.receive(ImageSource.fileURLs(on: pasteboard))
    }

    /// Services: "Annotate Clipboard Image in UIBoard", ⇧⌘Y by default, works in any app with a Services menu.
    @objc func annotateClipboard(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        model.receiveClipboard()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let count = model.dirtyCount
        guard count > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit UIBoard?"
        alert.informativeText = count == 1
            ? "1 tab has annotations that haven't been exported."
            : "\(count) tabs have annotations that haven't been exported."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

struct UIBoardCommands: Commands {
    let model: EditorModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Report a Problem…") { model.requestReport(openWindow) }
        }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Task { await model.checkForUpdates(manual: true) } }
                .disabled(model.isUpdating)
        }
        CommandGroup(replacing: .newItem) {
            Button("Import Review…") { model.importReviews() }
                .keyboardShortcut("o")
            Button("Import Images to New Tab…") { model.importImages(to: .newBoard) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Import Images into This Board…") { model.importImages(to: model.here) }
                .keyboardShortcut("o", modifiers: [.command, .option])
                .disabled(model.current == nil)
            Divider()
            Button("Capture to New Tab") { Task { await model.capture(to: .newBoard) } }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(model.isCapturing)
            Button("Capture into This Board") {
                let destination = model.here
                Task { await model.capture(to: destination) }
            }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(model.isCapturing)
            Button("Refresh Devices") { Task { await model.refreshDevices(prompt: true) } }
                .keyboardShortcut("r")
            Divider()
            Button("Copy as Image") { Task { await model.copyImage() } }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!model.canExport)
            Button("Export This Tab") { Task { await model.export() } }
                .keyboardShortcut("e")
                .disabled(!model.canExport)
            Button("Open UIReview Folder") { model.openWorkspace() }
        }
        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") { model.requestCloseCurrent() }
                .keyboardShortcut("w")
        }
        CommandGroup(before: .toolbar) {
            Toggle("Show Rulers", isOn: Binding(get: { model.showsRulers }, set: { _ in model.toggleRulers() }))
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Group {
                Button("Zoom In") { withAnimation(.zoom) { model.zoom(by: 1.5); model.settleZoom() } }
                    .keyboardShortcut("=")
                Button("Zoom Out") { withAnimation(.zoom) { model.zoom(by: 1 / 1.5) } }
                    .keyboardShortcut("-")
                Button("Zoom to Fit") { withAnimation(.zoom) { model.zoomToFit() } }
                    .keyboardShortcut("0")
            }
            .disabled(model.current == nil)
            Divider()
        }
        CommandGroup(before: .windowList) {
            Button("Previous Tab") { model.selectAdjacent(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Next Tab") { model.selectAdjacent(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Divider()
            Button("History") { openWindow(id: "history") }
                .keyboardShortcut("y")
            Divider()
        }
    }
}

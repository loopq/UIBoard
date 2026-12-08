import AppKit
import SwiftUI
import UIBoardCore

@main
struct UIBoardApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = EditorModel()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("UIBoard", id: "main") {
            EditorView()
                .environment(model)
                .labelStyle(.titleAndIcon)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { UIBoardCommands(model: model) }

        Window("History", id: "history") {
            HistoryView().environment(model)
        }
        .defaultSize(width: 900, height: 640)

        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: EditorModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let count = model?.dirtyCount, count > 0 else { return .terminateNow }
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
            Button("Capture into This Board") {
                let destination = model.here
                Task { await model.capture(to: destination) }
            }
                .keyboardShortcut("a", modifiers: [.command, .option])
            Button("Refresh Devices") { Task { await model.refreshDevices(prompt: true) } }
                .keyboardShortcut("r")
            Divider()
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

import AppKit
import SwiftUI
import UIBoardCore

/// "Report a Problem": its own window rather than a sheet, so it opens from an error alert (a sheet presented while
/// the alert is going away can be dropped) and from the Help menu even when only the History window is open.
struct ReportView: View {
    @Environment(EditorModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage(Prefs.reportName) private var name = ""
    @State private var report: ProblemReport?
    @State private var phase = Phase.editing

    enum Phase: Equatable {
        case editing, sending, failed(String), sent(String)
    }

    var body: some View {
        Group {
            if case let .sent(id) = phase {
                sent(id)
            } else if let report {
                form(report)
            } else {
                ProgressView("Collecting diagnostics…")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .frame(width: 560)
        .task(id: model.reportRequest) {
            report = nil
            phase = .editing
            report = await model.collectReport()
        }
    }

    private var outgoing: ProblemReport? {
        guard var report else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        report.name = trimmed.isEmpty ? nil : trimmed
        return report
    }

    private var canSend: Bool {
        phase != .sending && report?.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    private func form(_ report: ProblemReport) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section("What happened?") {
                    TextEditor(text: Binding(get: { self.report?.description ?? "" }, set: { self.report?.description = $0 }))
                        .font(.body)
                        .frame(height: 110)
                }
                Section {
                    TextField("Your name (optional)", text: $name)
                    DisclosureGroup("Details that will be sent") {
                        ScrollView {
                            Text(outgoing?.preview ?? "")
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 220)
                    }
                } footer: {
                    Text("Sent to the UIBoard maintainer. Home folder paths and iPhone UDIDs are removed; no screenshots or notes are included.")
                        .foregroundStyle(.secondary)
                }
                if case let .failed(message) = phase {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text("Copy the report and send it to the maintainer another way.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            HStack(spacing: 8) {
                if case .failed = phase {
                    Button("Copy Report") { copyToPasteboard(outgoing?.preview ?? "") }
                }
                Spacer()
                if phase == .sending { ProgressView().controlSize(.small) }
                Button("Cancel") { dismissWindow(id: "report") }
                    .keyboardShortcut(.cancelAction)
                Button("Send", action: send)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSend)
            }
            .padding([.horizontal, .bottom], 20)
        }
    }

    private func sent(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 32))
                .foregroundStyle(.white, .green)
            Text("Report sent")
                .font(.system(size: 13, weight: .bold))
                .padding(.top, 12)
            Text("Mention this ID when you tell the maintainer about it.")
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            Text(id)
                .font(.system(size: 20, design: .monospaced))
                .textSelection(.enabled)
                .padding(.top, 8)
            HStack(spacing: 8) {
                Spacer()
                Button("Copy ID") { copyToPasteboard(id) }
                Button("Done") { dismissWindow(id: "report") }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 20)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func send() {
        guard let outgoing else { return }
        phase = .sending
        Task {
            do {
                try await ProblemReports.send(outgoing, to: Prefs.reportEndpoint)
                ProblemReports.record("report sent \(outgoing.id)")
                phase = .sent(outgoing.id)
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}

extension EditorModel {
    func requestReport(_ openWindow: OpenWindowAction) {
        reportRequest += 1
        openWindow(id: "report")
    }

    func collectReport() async -> ProblemReport {
        await ProblemReports.collect(
            installID: Prefs.installID,
            appVersion: appVersion,
            adb: Adb.locate(override: Prefs.adbOverride),
            devices: deviceSummary
        )
    }

    /// The device menu as text. No UDIDs and no iPhone names (an iPhone is usually named after its owner).
    private var deviceSummary: String {
        devices.map { device in
            switch device {
            case let .android(phone):
                "Android · \(phone.name) · \(phone.id) · \(phone.state)"
            case let .ios(phone):
                ["iOS", phone.productType ?? "unknown model", phone.productVersion, phone.isReady ? "ready" : phone.statusHint ?? "not ready"]
                    .compactMap { $0 }.joined(separator: " · ")
            }
        }
        .joined(separator: "\n")
    }
}

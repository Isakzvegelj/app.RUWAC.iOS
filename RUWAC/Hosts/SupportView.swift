import PhotosUI
import SwiftUI
import UIKit

@MainActor
private struct SupportSummary {
    private static let bundle = Bundle.main
    private static func version(_ key: String) -> String {
        bundle.object(forInfoDictionaryKey: key) as? String ?? "Unknown"
    }

    let version = SupportSummary.version("CFBundleShortVersionString")
    let build = SupportSummary.version("CFBundleVersion")
    let system = ProcessInfo.processInfo.operatingSystemVersionString

    var diagnostics: String {
        "RUWAC \(version) build \(build)\n\(system)\nDevice family: \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")"
    }
}

struct SupportView: View {
    private let details = SupportSummary()
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section("About") {
                    LabeledContent("Version", value: details.version)
                    LabeledContent("Build", value: details.build)
                    Text("Open Linux RUWAC sessions over verified SSH.")
                    if let releases = URL(string: "https://github.com/w3fans/app.RUWAC.iOS/releases") {
                        Link("Release Notes", destination: releases)
                    }
                }
                Section("Diagnostics") {
                    Text(verbatim: details.diagnostics)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("support-diagnostics")
                    Button(copied ? "Diagnostics Copied" : "Copy Diagnostics", systemImage: "doc.on.doc") {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": details.diagnostics]],
                                                     options: [.localOnly: true])
                        copied = true
                    }
                    NavigationLink("Report a Problem") {
                        FeedbackView(diagnostics: details.diagnostics)
                    }
                }
            }
            .navigationTitle("About and Support")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct FeedbackView: View {
    let diagnostics: String
    @State private var message = ""
    @State private var photo: PhotosPickerItem?
    @State private var screenshot: PanePNG?
    @State private var includesDiagnostics = true
    @State private var issue: String?
    @State private var sharing: FeedbackExport?

    private var report: String {
        let note = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return includesDiagnostics ? note + "\n\n" + diagnostics : note
    }

    var body: some View {
        Form {
            Section("What happened?") {
                TextEditor(text: $message)
                    .frame(minHeight: 105)
                    .accessibilityLabel("Feedback message")
                    .onChange(of: message) { _, value in
                        if value.count > 4_000 { message = String(value.prefix(4_000)) }
                    }
            }
            Section {
                Toggle("Include diagnostics", isOn: $includesDiagnostics)
                if includesDiagnostics {
                    Text(verbatim: diagnostics).font(.footnote.monospaced()).textSelection(.enabled)
                }
                PhotosPicker("Choose a Screenshot", selection: $photo, matching: .screenshots)
                if let screenshot, let image = UIImage(data: screenshot.bytes) {
                    Image(uiImage: image)
                        .resizable().scaledToFit().frame(maxHeight: 260)
                        .accessibilityLabel("Feedback screenshot preview")
                    Button("Remove Screenshot", role: .destructive) { self.screenshot = nil }
                }
            } header: {
                Text("Review attachments")
            } footer: {
                Text("Review the screenshot for visible terminal output or private text before sharing.")
            }
            if let issue { Text(verbatim: issue).foregroundStyle(.secondary) }
            Button("Share Report", systemImage: "square.and.arrow.up", action: prepareReport)
                .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .navigationTitle("Report a Problem")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: photo) {
            guard let photo else { return }
            do {
                guard let image = try await photo.loadTransferable(type: PanePNG.self) else {
                    throw PaneImageError.invalidImage
                }
                try Task.checkCancellation()
                screenshot = image
                issue = nil
            } catch {
                if !Task.isCancelled { issue = "Couldn’t open this screenshot." }
            }
        }
        .sheet(item: $sharing, onDismiss: { sharing = nil }) { export in
            FeedbackShareSheet(export: export)
        }
    }

    private func prepareReport() {
        do { sharing = try FeedbackExport(report: report, screenshot: screenshot) }
        catch { issue = "Couldn’t prepare this report for sharing." }
    }
}

private final class FeedbackExport: Identifiable {
    let directory: URL
    let items: [URL]

    init(report: String, screenshot: PanePNG?) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let text = directory.appendingPathComponent("RUWAC-feedback.txt")
            try Data(report.utf8).write(to: text, options: [.atomic, .completeFileProtection])
            if let screenshot {
                let image = directory.appendingPathComponent("RUWAC-screenshot.png")
                try screenshot.bytes.write(to: image, options: [.atomic, .completeFileProtection])
                items = [text, image]
            } else {
                items = [text]
            }
            self.directory = directory
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private struct FeedbackShareSheet: UIViewControllerRepresentable {
    let export: FeedbackExport

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: export.items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

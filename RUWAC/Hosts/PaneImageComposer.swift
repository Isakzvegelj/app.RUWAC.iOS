import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PaneImageComposer: View {
    private struct Work: Identifiable {
        let id = UUID()
        let image: PanePNG
    }

    let host: SavedHost
    let session: RuwacSession
    let pane: RuwacPane
    let paneTitle: String
    let job: TerminalJob
    let transport: SavedSSHTransport
    @Binding var selected: PanePNG?
    let useImage: (PaneImageReview) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var photo: PhotosPickerItem?
    @State private var browsingFiles = false
    @State private var importing: UUID?
    @State private var work: Work?
    @State private var approval: PaneImageReview?
    @State private var issue: String?

    var body: some View {
        Form {
            Section("Target") {
                Text(verbatim: host.login)
                Text(verbatim: paneTitle)
                Text(verbatim: pane.id).font(.caption.monospaced())
            }
            if let approval {
                Section("Confirm Attachment") {
                    LabeledContent("Provider", value: approval.agent.provider.title)
                    LabeledContent("Foreground process", value: String(approval.agent.foregroundPID))
                    Button("Cancel Review", role: .cancel) { self.approval = nil }
                }
            } else {
                Section {
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("Choose from Photos", systemImage: "photo.on.rectangle")
                    }
                    Button("Choose from Files", systemImage: "folder") { browsingFiles = true }
                    PasteButton(supportedContentTypes: [.image], payloadAction: pasteImage)
                        .accessibilityIdentifier("paste-attachment-image")
                    #if DEBUG && targetEnvironment(simulator)
                    if let fixture = simulatorImageFixture {
                        Button("Load Fixture Image") {
                            let id = beginImport()
                            finishImport(id, Result { try PanePNG.normalize(fixture) })
                        }
                    }
                    #endif
                    if selected != nil {
                        Button("Discard Preview", role: .destructive) { selected = nil }
                    }
                }
                .disabled(work != nil || importing != nil)
            }
            if let image = approval?.image ?? selected {
                Section("PNG Preview") {
                    if let preview = UIImage(data: image.bytes) {
                        Image(uiImage: preview)
                            .resizable().scaledToFit()
                            .frame(maxHeight: 280)
                            .accessibilityLabel("PNG attachment preview")
                    }
                    Text("\(image.width) × \(image.height) pixels")
                }
            }
            if importing != nil { ProgressView("Preparing PNG…") }
            if work != nil { ProgressView("Checking Attachment…") }
            if let issue { Text(issue).foregroundStyle(.secondary) }
        }
        .navigationTitle("Attach Image")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            if let approval {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use PNG in Draft") {
                        guard scenePhase == .active, selected?.id == approval.image.id else { return }
                        useImage(approval)
                        dismiss()
                    }
                }
            } else if let image = selected {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Review Attachment") { prepare(image) }
                        .disabled(work != nil || importing != nil)
                }
            }
        }
        .fileImporter(isPresented: $browsingFiles, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url): loadFile(url)
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure: issue = PaneImageError.invalidImage.localizedDescription
            }
        }
        .task(id: photo) {
            guard let item = photo else { return }
            let id = beginImport()
            do {
                guard let image = try await item.loadTransferable(type: PanePNG.self) else {
                    throw PaneImageError.invalidImage
                }
                try Task.checkCancellation()
                finishImport(id, .success(image))
            } catch {
                if !Task.isCancelled { finishImport(id, .failure(error)) }
            }
            if photo == item { photo = nil }
        }
        .task(id: work?.id) {
            if let work { await execute(work) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { cancel() }
        }
        .onDisappear { cancel() }
    }

    #if DEBUG && targetEnvironment(simulator)
    private var simulatorImageFixture: Data? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["RUWAC_UI_TEST_CATALOG"] != nil,
              let base64 = environment["RUWAC_UI_TEST_ATTACHMENT"] else { return nil }
        return Data(base64Encoded: base64)
    }
    #endif

    private func cancel() {
        work = nil
        approval = nil
        importing = nil
        photo = nil
    }

    private func beginImport() -> UUID {
        let id = UUID()
        importing = id
        selected = nil
        issue = nil
        return id
    }

    private func loadFile(_ url: URL) {
        let id = beginImport()
        Task {
            do {
                let image = try await Task.detached(priority: .userInitiated) { try PanePNG.fromFile(url) }.value
                finishImport(id, .success(image))
            } catch {
                finishImport(id, .failure(error))
            }
        }
    }

    private func pasteImage(_ items: [NSItemProvider]) {
        guard let provider = items.first,
              let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true })
        else {
            issue = PaneImageError.invalidImage.localizedDescription
            return
        }
        let id = beginImport()
        _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
            let result = Result {
                guard let url else { throw PaneImageError.invalidImage }
                return try PanePNG.fromTemporaryFile(url)
            }
            Task { @MainActor in finishImport(id, result) }
        }
    }

    private func finishImport(_ id: UUID, _ result: Result<PanePNG, any Error>) {
        guard importing == id else { return }
        importing = nil
        switch result {
        case .success(let image): selected = image
        case .failure(let error): issue = (error as? PaneImageError ?? .invalidImage).localizedDescription
        }
    }

    private func prepare(_ image: PanePNG) {
        issue = nil
        work = Work(image: image)
    }

    private func check(_ operation: Work, image: PanePNG) throws {
        try Task.checkCancellation()
        guard work?.id == operation.id, scenePhase == .active, selected?.id == image.id else {
            throw TerminalInputError.targetChanged
        }
    }

    private func execute(_ operation: Work) async {
        defer { if work?.id == operation.id { work = nil } }
        do {
            try check(operation, image: operation.image)
            let client = RuwacClient(transport: SavedSSHTransport.PaneChannel(session: transport, socket: host.socket))
            let agent = try await client.imageTarget(session: session, pane: pane, reviewedJob: job)
            try check(operation, image: operation.image)
            approval = PaneImageReview(host: host, agent: agent, image: operation.image)
        } catch {
            if !Task.isCancelled, work?.id == operation.id { issue = error.localizedDescription }
        }
    }
}

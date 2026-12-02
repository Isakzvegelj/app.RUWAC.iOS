import SwiftUI
import UniformTypeIdentifiers

struct HostsView: View {
    private enum Selection: Hashable {
        case saved(String)
        case demo(DemoHost)
    }

    private enum Sheet: Identifiable {
        case add
        case edit(SavedHost)
        case review(HostImportReview)

        var id: String {
            switch self {
            case .add: "add"
            case .edit(let host): "edit-\(host.id)"
            case .review(let review): review.id.uuidString
            }
        }
    }

    @State private var paneTranscripts = PaneTranscripts()
    let catalog: HostCatalog
    @State private var selection: Selection?
    @State private var sheet: Sheet?
    @State private var choosingFile = false
    @State private var readingFile = false
    @State private var importError: String?
    @State private var removal: SavedHost?
    @State private var removalError: String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Saved hosts") {
                    if let issue = catalog.loadIssue {
                        Text(issue)
                        Button("Retry", action: catalog.reload)
                    } else if catalog.hosts.isEmpty {
                        Text("No saved hosts").foregroundStyle(.secondary)
                    } else {
                        ForEach(catalog.hosts) { host in
                            NavigationLink(value: Selection.saved(host.id)) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: host.name)
                                    Text(verbatim: host.login)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("saved-host-" + host.id)
                        }
                    }
                    if readingFile { ProgressView("Reading host JSON…") }
                }
                Section("Demo hosts") {
                    ForEach(DemoHost.allCases) { host in
                        NavigationLink(value: Selection.demo(host)) {
                            Label(host.title, systemImage: "server.rack")
                        }
                    }
                }
            }
            .navigationTitle("Hosts")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Import JSON", systemImage: "square.and.arrow.down", action: chooseFile)
                        .disabled(readingFile || catalog.loadIssue != nil)
                    Button("Add Host", systemImage: "plus") { sheet = .add }
                        .disabled(readingFile || catalog.loadIssue != nil)
                }
            }
        } detail: {
            let savedHost = selectedSavedHost
            NavigationStack {
                switch selection {
                case .demo(let host):
                    DemoHostView(host: host)
                case .saved:
                    if let savedHost {
                        SavedHostConnectionView(
                            host: savedHost,
                            catalog: catalog,
                            editHost: { sheet = .edit(savedHost) },
                            removeHost: { removal = savedHost }
                        )
                    } else {
                        ContentUnavailableView("Host Unavailable", systemImage: "server.rack")
                    }
                case nil:
                    ContentUnavailableView("Choose a Host", systemImage: "server.rack")
                }
            }
            // A corrected bookmark invalidates the session path and any pending reads against it.
            .id(savedHost)
            .id(selection)
        }
        .environment(paneTranscripts)
        .navigationSplitViewStyle(.balanced)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json, .plainText, .data]) { result in
            switch result {
            case .success(let url): previewImport { try HostImport.read(from: url) }
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure: importError = "Unable to open host JSON."
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add:
                HostEditorView(save: catalog.add)
            case .edit(let host):
                HostEditorView(original: host) { try catalog.update($0, replacing: host) }
            case .review(let review):
                HostImportReviewView(plan: review.plan) { approved in
                    try catalog.commit(review, approveCorrections: approved)
                }
            }
        }
        .alert("Remove Saved Host?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { host in
            Button("Remove Host", role: .destructive) { remove(host) }
            Button("Cancel", role: .cancel) { removal = nil }
        } message: { host in
            Text("Remove the saved bookmark for \(host.name) from this device?")
        }
        .alert("Couldn’t Remove Host", isPresented: Binding(
            get: { removalError != nil }, set: { if !$0 { removalError = nil } }
        )) {
            Button("OK") { removalError = nil }
        } message: {
            Text(removalError ?? "")
        }
        .alert("Couldn’t Import Hosts", isPresented: Binding(
            get: { importError != nil }, set: { if !$0 { importError = nil } }
        )) {
            Button("OK") { importError = nil }
        } message: {
            Text(importError ?? "")
        }
    }

    private var selectedSavedHost: SavedHost? {
        guard case .saved(let id) = selection else { return nil }
        return catalog.hosts.first { $0.id == id }
    }

    private func remove(_ host: SavedHost) {
        do {
            try catalog.remove(host)
            if selection == .saved(host.id) { selection = nil }
        } catch {
            removalError = error.localizedDescription
        }
    }

    private func chooseFile() {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["RUWAC_UI_TEST_CATALOG"] != nil, let json = environment["RUWAC_UI_TEST_HOST_JSON"] {
            previewImport {
                let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
                try Data(json.utf8).write(to: file)
                defer { try? FileManager.default.removeItem(at: file) }
                return try HostImport.read(from: file)
            }
            return
        }
        #endif
        choosingFile = true
    }

    private func previewImport(read: @escaping @Sendable () throws -> [SavedHost]) {
        readingFile = true
        Task {
            defer { readingFile = false }
            do {
                let incoming = try await Task.detached(operation: read).value
                sheet = .review(try catalog.review(incoming))
            } catch {
                importError = (error as? HostCatalogError)?.localizedDescription ?? "Unable to read host JSON."
            }
        }
    }
}

struct HostMetadataRows: View {
    let host: SavedHost

    var body: some View {
        LabeledContent("Address", value: host.address)
        LabeledContent("SSH username", value: host.username.isEmpty ? "Not set" : host.username)
        LabeledContent("Authentication", value: host.auth.title)
        if !host.group.isEmpty { LabeledContent("Group", value: host.group) }
        LabeledContent("RUWAC executable", value: host.executable)
        LabeledContent("RUWAC socket", value: host.socket.isEmpty ? "Default" : host.socket)
        LabeledContent("Expected fingerprint", value: host.fingerprint.isEmpty ? "Not set" : host.fingerprint)
            .textSelection(.enabled)
    }
}

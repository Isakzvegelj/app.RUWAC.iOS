import SwiftUI
import UniformTypeIdentifiers

struct HostsView: View {
    private enum Selection: Hashable {
        case saved(String)
        case demo(DemoHost)
    }

    private enum Sheet: Identifiable {
        case add
        case review(HostImportReview)

        var id: String {
            switch self {
            case .add: "add"
            case .review(let review): review.id.uuidString
            }
        }
    }

    let catalog: HostCatalog
    @State private var selection: Selection?
    @State private var openHosts = OpenHostTabs()
    @State private var sheet: Sheet?
    @State private var choosingFile = false
    @State private var readingFile = false
    @State private var importError: String?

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
            ZStack {
                ForEach(openHosts.ids, id: \.self) { id in
                    if let host = catalog.hosts.first(where: { $0.id == id }) {
                        let active = selection == .saved(id)
                        NavigationStack {
                            SavedHostConnectionView(host: host, catalog: catalog)
                        }
                        .id(HostTabIdentity(host))
                        .environment(\.connectionTabActive, active)
                        .opacity(active ? 1 : 0)
                        .allowsHitTesting(active)
                        .accessibilityHidden(!active)
                        .zIndex(active ? 1 : 0)
                    }
                }
                if case .demo(let host) = selection {
                    NavigationStack { DemoHostView(host: host) }.id(host)
                } else if selectedSavedHost == nil {
                    ContentUnavailableView("Choose a Host", systemImage: "server.rack")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let host = selectedSavedHost, catalog.hosts.count > 1 || openHosts.ids.count > 1 {
                    connectionBar(host)
                }
            }
        }
        .onChange(of: selection, initial: true) { _, selected in
            if case .saved(let id) = selected { openHosts.open(id) }
        }
        .onChange(of: catalog.hosts.map(\.id)) { _, ids in
            openHosts.retain(ids)
        }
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
                AddHostView(save: catalog.add)
            case .review(let review):
                HostImportReviewView(plan: review.plan) { approved in
                    try catalog.commit(review, approveCorrections: approved)
                }
            }
        }
        .alert("Couldn’t Import Hosts", isPresented: Binding(
            get: { importError != nil }, set: { if !$0 { importError = nil } }
        )) {
            Button("OK") { importError = nil }
        } message: {
            Text(importError ?? "")
        }
    }

    private func connectionBar(_ active: SavedHost) -> some View {
        let titles = OpenHostTabs.titles(for: catalog.hosts)
        return HStack {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(openHosts.ids, id: \.self) { id in
                        if let host = catalog.hosts.first(where: { $0.id == id }) {
                            Button(titles[host.id] ?? host.name) { selection = .saved(id) }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("host-tab-" + id)
                                .accessibilityAddTraits(id == active.id ? .isSelected : [])
                        }
                    }
                }
            }
            Menu {
                ForEach(catalog.hosts) { host in
                    Button(titles[host.id] ?? host.name) { selection = .saved(host.id) }
                }
                Divider()
                Button("Close Current Tab", systemImage: "xmark") {
                    let next = openHosts.close(active.id)
                    selection = next.map { .saved($0) }
                }
            } label: {
                Label("Connection Tabs", systemImage: "square.on.square")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 4)
        .background(.bar)
    }

    private var selectedSavedHost: SavedHost? {
        guard case .saved(let id) = selection else { return nil }
        return catalog.hosts.first { $0.id == id }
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

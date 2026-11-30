import SwiftUI

struct HostEditorView: View {
    let original: SavedHost?
    let save: (SavedHost) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: SavedHost
    @State private var port: String
    @State private var saveError: String?

    init(original: SavedHost? = nil, save: @escaping (SavedHost) throws -> Void) {
        self.original = original
        self.save = save
        let initial = original ?? SavedHost(name: "", hostname: "", username: "", auth: .phoneKey)
        _draft = State(initialValue: initial)
        _port = State(initialValue: String(initial.port))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Host") {
                    TextField("Host name", text: $draft.name)
                        .accessibilityIdentifier("host-name")
                    TextField("Group (optional)", text: $draft.group)
                }
                Section("SSH") {
                    TextField("Hostname or IP address", text: $draft.hostname)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("host-address")
                    LabeledContent("SSH port") {
                        TextField("SSH port", text: $port)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                    }
                    TextField("SSH username", text: $draft.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("Authentication", selection: $draft.auth) {
                        ForEach(HostAuthentication.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                }
                Section("RUWAC") {
                    LabeledContent("Executable") {
                        TextField("Executable", text: $draft.executable)
                            .multilineTextAlignment(.trailing)
                    }
                    TextField("Socket (optional)", text: $draft.socket)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            .navigationTitle(original == nil ? "Add Host" : "Edit Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save Host", action: saveHost)
                }
            }
            .alert("Couldn’t Save Host", isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } }
            )) {
                Button("OK") { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    private func saveHost() {
        func trimmed(_ field: String) -> String { field.trimmingCharacters(in: .whitespacesAndNewlines) }
        var host = draft
        host.name = trimmed(draft.name)
        host.hostname = trimmed(draft.hostname)
        host.port = Int(port) ?? 0
        host.username = trimmed(draft.username)
        host.group = trimmed(draft.group)
        host.executable = trimmed(draft.executable)
        host.socket = trimmed(draft.socket)
        do {
            try save(host)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

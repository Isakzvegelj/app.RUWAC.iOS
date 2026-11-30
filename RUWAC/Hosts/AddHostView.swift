import SwiftUI

struct AddHostView: View {
    let save: (SavedHost) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var hostname = ""
    @State private var port = String(SavedHost.defaultPort)
    @State private var username = ""
    @State private var group = ""
    @State private var executable = SavedHost.defaultExecutable
    @State private var socket = ""
    @State private var auth = HostAuthentication.phoneKey
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Host") {
                    TextField("Host name", text: $name)
                        .accessibilityIdentifier("host-name")
                    TextField("Group (optional)", text: $group)
                }
                Section("SSH") {
                    TextField("Hostname or IP address", text: $hostname)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("host-address")
                    LabeledContent("SSH port") {
                        TextField("SSH port", text: $port)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                    }
                    TextField("SSH username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("Authentication", selection: $auth) {
                        ForEach(HostAuthentication.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                }
                Section("RUWAC") {
                    LabeledContent("Executable") {
                        TextField("Executable", text: $executable)
                            .multilineTextAlignment(.trailing)
                    }
                    TextField("Socket (optional)", text: $socket)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            .navigationTitle("Add Host")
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
        let host = SavedHost(
            name: trimmed(name), hostname: trimmed(hostname), port: Int(port) ?? 0, username: trimmed(username),
            group: trimmed(group), executable: trimmed(executable), socket: trimmed(socket), auth: auth
        )
        do {
            try save(host)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

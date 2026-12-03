import SwiftUI
import UIKit

struct EnrollPhoneKeySheet: View {
    let host: SavedHost
    let publicKey: String
    let enroll: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("SSH Account") {
                    Text(verbatim: host.login)
                    Text(verbatim: host.fingerprint)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                Section("Phone Public Key") {
                    Text(verbatim: publicKey)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                    Text("RUWAC adds this key to the account’s authorized_keys file. It switches this host to phone-key sign-in after the key succeeds on a separate pinned connection.")
                }
                Section {
                    SecureField("SSH password", text: $password)
                        .accessibilityIdentifier("ssh-enrollment-password")
                    Button("Install and Verify Key") {
                        let supplied = password
                        password = ""
                        dismiss()
                        enroll(supplied)
                    }
                    .disabled(password.isEmpty)
                } footer: {
                    Text("The enrollment password is used for this operation. Saved password settings are cleared only after key sign-in succeeds.")
                }
            }
            .navigationTitle("Enroll Phone SSH Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}


struct PhoneSSHKeySheet: View {
    let publicKey: String
    @Environment(\.dismiss) private var dismiss
    @State private var comment: String
    @State private var name: String
    @State private var failure: String?
    @FocusState private var editingName: Bool

    init(publicKey: String, comment: String) {
        self.publicKey = publicKey
        _comment = State(initialValue: comment)
        _name = State(initialValue: comment)
    }

    private var nameChanged: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines) != comment
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Key name", text: $name)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($editingName)
                    Button("Save Key Name", action: save)
                        .disabled(!nameChanged)
                    if let failure { Text(failure).foregroundStyle(.secondary) }
                } footer: {
                    Text("Renaming keeps the same key and its existing machine authorizations.")
                }
                Section {
                    let line = "\(publicKey) \(comment)"
                    Text(verbatim: line)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("phone-ssh-public-key")
                    Button("Copy Public Key", systemImage: "document.on.document") {
                        UIPasteboard.general.string = line
                    }
                    .disabled(nameChanged)
                } header: {
                    Text("Public SSH Key")
                } footer: {
                    Text("Add this public key to the SSH account before discovering sessions.")
                }
            }
            .navigationTitle("Phone SSH Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func save() {
        do {
            comment = try PhoneSSHKey.rename(name)
            name = comment
            editingName = false
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}

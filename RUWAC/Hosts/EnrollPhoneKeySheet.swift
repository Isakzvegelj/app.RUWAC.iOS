import NIOSSH
import SwiftUI

struct EnrollPhoneKeySheet: View {
    let host: SavedHost
    let key: NIOSSHPrivateKey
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
                    Text(verbatim: String(openSSHPublicKey: key.publicKey) + " RUWAC")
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

import SwiftUI

struct HostImportReviewView: View {
    let plan: HostImportPlan
    let commit: (Bool) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var approved = false
    @State private var commitError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("\(plan.added.count) new · \(plan.corrections.count) corrections · \(plan.skipped) already saved")
                        .font(.headline)
                        .accessibilityIdentifier("host-import-summary")
                }
                if !plan.corrections.isEmpty {
                    Section {
                        Toggle("Approve corrected connection details", isOn: $approved)
                            .accessibilityIdentifier("approve-host-corrections")
                        ForEach(plan.corrections) { correction in
                            DisclosureGroup {
                                Text("Saved").font(.headline)
                                HostMetadataRows(host: correction.previous)
                                Text("Incoming").font(.headline)
                                HostMetadataRows(host: correction.incoming)
                                if let bytes = correction.socketByteDifference {
                                    Text("These socket paths have different UTF-8 bytes.")
                                    LabeledContent("Saved bytes", value: bytes.saved)
                                    LabeledContent("Incoming bytes", value: bytes.incoming)
                                }
                            } label: {
                                Text(verbatim: correction.incoming.name)
                                Text(verbatim: "\(correction.previous.login) → \(correction.incoming.login)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("Corrections")
                    } footer: {
                        Text("Corrected hosts will need host-key verification again.")
                    }
                }
                if !plan.added.isEmpty {
                    Section("New hosts") {
                        ForEach(plan.added) { host in
                            DisclosureGroup {
                                HostMetadataRows(host: host)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: host.name)
                                    Text(verbatim: host.login)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Review Host Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import Hosts", action: importHosts)
                        .disabled(!plan.corrections.isEmpty && !approved)
                }
            }
            .alert("Couldn’t Import Hosts", isPresented: Binding(
                get: { commitError != nil }, set: { if !$0 { commitError = nil } }
            )) {
                Button("OK") { commitError = nil }
            } message: {
                Text(commitError ?? "")
            }
        }
    }

    private func importHosts() {
        do {
            try commit(approved)
            dismiss()
        } catch {
            commitError = error.localizedDescription
        }
    }
}

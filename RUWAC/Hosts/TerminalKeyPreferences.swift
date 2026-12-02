import SwiftUI

struct TerminalKeyPreferences: View {
    static let storageKey = "terminal-confirmed-keys"
    static let defaults = encode([.enter, .escape, .shiftLeft, .n, .ctrlC, .ctrlS])

    @AppStorage(Self.storageKey) private var storedKeys = Self.defaults
    @Environment(\.dismiss) private var dismiss

    static func keys(in saved: String) -> Set<TerminalKey> {
        Set(saved.split(separator: ",").compactMap { TerminalKey(rawValue: String($0)) })
    }

    private static func encode(_ keys: Set<TerminalKey>) -> String {
        TerminalKey.allCases.filter { keys.contains($0) }.map(\.rawValue).joined(separator: ",")
    }

    var body: some View {
        Form {
            Section {
                ForEach(TerminalKey.allCases) { key in
                    Toggle("Confirm \(key.label)", isOn: Binding(
                        get: { Self.keys(in: storedKeys).contains(key) },
                        set: { enabled in
                            var keys = Self.keys(in: storedKeys)
                            if enabled { keys.insert(key) } else { keys.remove(key) }
                            storedKeys = Self.encode(keys)
                        }
                    ))
                }
            } footer: {
                Text("Ask before sending the selected keys. Text drafts always require review.")
            }
            Button("Skip All Key Confirmations") { storedKeys = "" }
                .disabled(storedKeys.isEmpty)
            Button("Restore Defaults") { storedKeys = Self.defaults }
                .disabled(storedKeys == Self.defaults)
        }
        .navigationTitle("Terminal Key Confirmations")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}

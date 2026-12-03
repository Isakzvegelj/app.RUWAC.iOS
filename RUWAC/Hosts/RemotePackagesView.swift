import SwiftUI

enum RemotePackagesDestination: Hashable {
    case packages
}

struct RemotePackagesView: View {
    private struct Checked {
        let status: RemotePackageStatus
        let connection: SavedSSHTransport
    }

    private struct Pending: Identifiable {
        let review: PackageReview
        let connection: SavedSSHTransport
        var id: UUID { review.id }
    }

    let host: SavedHost
    let access: SavedHostAccess
    @Environment(\.scenePhase) private var scenePhase
    @State private var reviewed: Pending?
    @State private var confirming = false
    @State private var active: Pending?
    @State private var receipt: RemotePackageReceipt?
    @State private var issue: String?
    @State private var recheckRequired = false

    var body: some View {
        SavedHostRead(host: host, access: access, title: "RUWAC Packages", loadTitle: "Check Host Packages",
                      loadingTitle: "Checking Host Packages…", failureTitle: "Couldn’t Check Packages",
                      loadValue: { connection in
                          Checked(status: try await connection.inspectRemotePackages(), connection: connection)
                      }) { checked, refresh in
            Form {
                Section("SSH Host") {
                    Text(verbatim: host.login)
                    Text(verbatim: host.fingerprint).font(.caption.monospaced())
                }
                Section("Package Status") {
                    if checked.status.supported {
                        if let release = checked.status.debian {
                            LabeledContent("Debian release", value: release.tag)
                            Text(checked.status.installed ? "Managed by Debian packages" : "RUWAC is missing")
                            DisclosureGroup("Release Provenance") {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("Source commit")
                                    Text(verbatim: release.commit)
                                        .font(.footnote.monospaced())
                                        .textSelection(.enabled)
                                    Text("Package SHA-256")
                                    Text(verbatim: release.digest)
                                        .font(.footnote.monospaced())
                                        .textSelection(.enabled)
                                }
                            }
                        } else if let updater = checked.status.fedora {
                            LabeledContent("Installed Fedora RPM", value: updater.installed)
                            Text("Managed by the RUWAC package updater")
                        } else {
                            Text(checked.status.managed ? "Managed by Fedora packages" :
                                    (checked.status.installed ? "RUWAC is installed" : "RUWAC is missing"))
                        }
                        let operation: PackageReviewOperation = checked.status.installed ? .maintain : .install
                        Button(checked.status.installed ? "Review Package Maintenance" : "Review Installation") {
                            let review = PackageReview(verifiedHost: host, operation: operation,
                                                       debian: checked.status.debian, fedora: checked.status.fedora)
                            reviewed = Pending(review: review, connection: checked.connection)
                            confirming = true
                        }
                        .disabled(active != nil || recheckRequired)
                    } else if let reason = checked.status.reason {
                        Text(verbatim: reason)
                    } else {
                        Text("No supported RUWAC package source is available for this host.")
                    }
                    Button("Check Again") {
                        recheckRequired = false
                        refresh()
                    }
                    .disabled(active != nil)
                }
                if active != nil { ProgressView("Running Approved Package Operation…") }
                if let receipt { Text(verbatim: receipt.status) }
                if let issue { Text(verbatim: issue).foregroundStyle(.secondary) }
            }
        }
        .navigationBarBackButtonHidden(active != nil)
        .alert("Run the reviewed package operation?", isPresented: $confirming, presenting: reviewed) { pending in
            Button(pending.review.operation == .install ? "Install RUWAC" : "Maintain RUWAC Packages") {
                guard scenePhase == .active, active == nil, reviewed?.id == pending.id else { return }
                reviewed = nil
                issue = nil
                receipt = nil
                active = pending
            }
            Button("Cancel", role: .cancel) { reviewed = nil }
        } message: { pending in
            if let release = pending.review.debian {
                Text("On \(host.login), verify the published RUWAC \(release.tag) Debian package and authorize APT to install it. Existing terminals stay open.")
            } else if let updater = pending.review.fedora {
                Text("On \(host.login), check for an update to \(updater.installed) using the installed RUWAC package updater. Existing terminals stay open.")
            } else {
                Text("On \(host.login), RUWAC uses the shared zvegelj/apps COPR and this account’s passwordless sudo policy. It keeps existing terminals running.")
            }
        }
        .task(id: active?.id) {
            guard let active else { return }
            defer {
                if self.active?.id == active.id {
                    self.active = nil
                    recheckRequired = true
                }
            }
            do {
                receipt = try await active.connection.applyReviewedPackages(active.review)
            } catch let error as RemotePackageError {
                issue = error.localizedDescription
            } catch {
                issue = RemotePackageError.unconfirmed.localizedDescription
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { confirming = false; reviewed = nil }
        }
    }
}

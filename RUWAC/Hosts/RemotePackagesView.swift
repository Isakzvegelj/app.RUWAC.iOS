import SwiftUI

enum RemotePackagesDestination: Hashable {
    case packages
}

struct RemotePackagesView: View {
    private struct Checked {
        let status: RemotePackageStatus
        let connection: SavedSSHTransport
    }

    private struct UserCheck: Identifiable {
        let id = UUID()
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
    @State private var userCheck: UserCheck?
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
                        .disabled(active != nil || userCheck != nil || recheckRequired)
                    } else if checked.status.perUserAvailable == true && checked.status.installed {
                        Text("Per-user RUWAC installation")
                    } else if let reason = checked.status.reason {
                        Text(verbatim: reason)
                    } else {
                        Text("No supported RUWAC package source is available for this host.")
                    }
                    if checked.status.perUserAvailable == true {
                        Button(checked.status.installed ? "Check Per-User Update" : "Check Per-User Install") {
                            issue = nil
                            userCheck = UserCheck(connection: checked.connection)
                        }
                        .disabled(active != nil || userCheck != nil || recheckRequired)
                    }
                    Button("Check Again") {
                        recheckRequired = false
                        refresh()
                    }
                    .disabled(active != nil || userCheck != nil)
                }
                if userCheck != nil { ProgressView("Checking the Per-User Release…") }
                if let active {
                    if active.review.user?.buildsFromSource == true {
                        ProgressView("Building Reviewed RUWAC Source on the Host…")
                    } else {
                        ProgressView("Running Approved Package Operation…")
                    }
                }
                if let receipt { Text(verbatim: receipt.status) }
                if let issue { Text(verbatim: issue).foregroundStyle(.secondary) }
            }
        }
        .navigationBarBackButtonHidden(active != nil)
        .alert("Run the reviewed package operation?", isPresented: $confirming, presenting: reviewed) { pending in
            Button(approvalTitle(pending.review)) {
                guard scenePhase == .active, active == nil, reviewed?.id == pending.id else { return }
                reviewed = nil
                issue = nil
                receipt = nil
                active = pending
            }
            Button("Cancel", role: .cancel) { reviewed = nil }
        } message: { pending in
            if let release = pending.review.user {
                let current = release.installed.map { "Installed \($0)." } ?? "No existing per-user installation."
                if let digest = release.digest {
                    Text("On \(host.login), install the signed Fedora testing bundle \(release.tag) for this account. \(current) Running terminals keep their engine.\n\nCommit \(release.commit)\nSHA-256 \(digest)")
                } else {
                    Text("On \(host.login), build RUWAC \(release.tag) from the reviewed source commit and install it for this account. \(current) This can take several minutes. Running terminals keep their engine.\n\nCommit \(release.commit)")
                }
            } else if let release = pending.review.debian {
                Text("On \(host.login), verify the published RUWAC \(release.tag) Debian package and authorize APT to install it. Existing terminals stay open.")
            } else if let updater = pending.review.fedora {
                Text("On \(host.login), check for an update to \(updater.installed) using the installed RUWAC package updater. Existing terminals stay open.")
            } else {
                Text("On \(host.login), RUWAC uses the shared zvegelj/apps COPR and this account’s passwordless sudo policy. It keeps existing terminals running.")
            }
        }
        .task(id: userCheck?.id) {
            guard let check = userCheck else { return }
            defer { if userCheck?.id == check.id { userCheck = nil } }
            do {
                let status = try await check.connection.inspectPerUserPackages()
                guard !Task.isCancelled, userCheck?.id == check.id, scenePhase == .active else { return }
                guard let release = status.user, status.supported,
                      release.buildsFromSource == (release.digest == nil) else { throw RemotePackageError.unconfirmed }
                let operation: PackageReviewOperation = status.installed ? .maintain : .install
                reviewed = Pending(review: PackageReview(verifiedHost: host, operation: operation, user: release),
                                   connection: check.connection)
                confirming = true
            } catch {
                if !Task.isCancelled, userCheck?.id == check.id { issue = error.localizedDescription }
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
            if phase == .background {
                userCheck = nil
                confirming = false
                reviewed = nil
            }
        }
    }

    private func approvalTitle(_ review: PackageReview) -> LocalizedStringKey {
        if review.user?.buildsFromSource == true {
            return review.operation == .install ? "Build and Install for This Account" : "Build and Update for This Account"
        }
        if review.user != nil {
            return review.operation == .install ? "Install RUWAC for This Account" : "Update RUWAC for This Account"
        }
        return review.operation == .install ? "Install RUWAC" : "Maintain RUWAC Packages"
    }
}

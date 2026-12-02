import Foundation
import Testing
@testable import RUWAC

struct HostCatalogTests {
    @Test func portableDefaultsAndIPv6() throws {
        let hosts = try HostImport.parse(file("""
            {"name":"Pocket node","hostname":"fe80::1%eth0","id":"  "},
            {"name":"Work node","hostname":"WORK.example","port":22,"username":"operator","auth":"PHONE_KEY"}
            """))
        let first = try #require(hosts.first)
        #expect(UUID(uuidString: first.id) != nil)
        #expect(first.address == "[fe80::1%eth0]:9223")
        #expect(first.username.isEmpty)
        #expect(first.auth == .password)
        #expect(first.executable == "ruwac")
        #expect(hosts.last?.port == 22)
        #expect(hosts.last?.auth == .phoneKey)
    }

    @Test func rejectsInvalidAndSecretFieldsAndEnforcesBounds() throws {
        let badFields = [
            #""password":"synthetic""#, #""privateKey":"synthetic""#, #""credentialRef":"synthetic""#,
            #""port":"22""#, #""port":22.5"#, #""port":22.0"#, #""port":2.2e1"#, #""port":true"#,
            #""port":0"#, #""port":65536"#, #""username":"-bad""#, #""username":null"#,
            #""executable":"-bad""#, #""executable":"ruwac rpc""#, #""socket":"one\ntwo""#,
            #""fingerprint":"bad""#, #""id":"id\u0000""#, #""group":"a\u0085b""#, #""auth":"other""#,
            "\"group\":\"\(String(repeating: "😀", count: 101))\"",
            "\"id\":\"\(String(repeating: "x", count: 101))\"",
        ]
        for field in badFields {
            let input = file(#"{"name":"Node","hostname":"node.example",\#(field)}"#)
            #expect(throws: HostCatalogError.self, Comment(rawValue: field)) { try HostImport.parse(input) }
        }
        let badDocuments = [
            Data([0xff, 0xfe]), Data(#"{"schema":"wrong","hosts":[]}"#.utf8),
            Data(#"{"schema":"ruwac.hosts.v1","hosts":[],"command":"synthetic"}"#.utf8),
            file(""), file(#"{"name":"Node","hostname":"https://node.example"}"#),
            file(String(repeating: "{},", count: 1000) + "{}"),
            Data(repeating: 0, count: HostImport.maximumBytes + 1),
        ]
        for document in badDocuments {
            #expect(throws: HostCatalogError.self) { try HostImport.parse(document) }
        }
        let document = file(#"{"name":"Node","hostname":"node.example","port":65535}"#)
        let padding = Data(repeating: 0x20, count: HostImport.maximumBytes - document.count)
        #expect(try HostImport.parse(document + padding).count == 1)
    }

    @Test func duplicateIDsAndCaseInsensitiveEndpointsAreRejected() throws {
        let a = #"{"id":"one","name":"One","hostname":"NODE.example","username":"User"}"#
        let b = #"{"id":"one","name":"Two","hostname":"other.example","username":"User"}"#
        let c = #"{"id":"two","name":"Two","hostname":"node.example","username":"User"}"#
        let d = #"{"id":"two","name":"Two","hostname":"node.example","username":"user"}"#
        #expect(throws: HostCatalogError.message("Duplicate host IDs in file.")) {
            try HostImport.parse(file("\(a), \(b)"))
        }
        #expect(throws: HostCatalogError.message("Duplicate SSH endpoints in file.")) {
            try HostImport.parse(file("\(a), \(c)"))
        }
        #expect(try HostImport.parse(file("\(a), \(d)")).count == 2)
    }

    @Test @MainActor func skipsExistingMetadataAndCommitsApprovedCorrectionsAtomically() throws {
        let url = temporaryCatalogFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let catalog = HostCatalog(file: url)
        var saved = SavedHost(id: "saved", name: "Node", hostname: "node.example", username: "user", auth: .phoneKey)
        saved.fingerprint = "SHA256:" + String(repeating: "A", count: 43)
        try catalog.add(saved)
        let before = try Data(contentsOf: url)

        var duplicate = saved
        duplicate.name = "Imported name"
        duplicate.hostname = "NODE.example"
        duplicate.fingerprint = ""
        duplicate.auth = .password
        let skip = try catalog.review([duplicate])
        #expect(skip.plan.skipped == 1)
        try catalog.commit(skip, approveCorrections: false)
        #expect(try Data(contentsOf: url) == before)
        #expect(catalog.hosts == [saved])

        var correction = saved
        correction.id = "external-id"
        correction.name = "node"
        correction.port = 22
        correction.fingerprint = "SHA256:" + String(repeating: "B", count: 43)
        let newHost = SavedHost(name: "Extra", hostname: "extra.example", username: "")
        let review = try catalog.review([newHost, correction])
        #expect(review.plan.added == [newHost])
        #expect(review.plan.corrections.first?.previous == saved)
        #expect(throws: HostCatalogError.self) { try catalog.commit(review, approveCorrections: false) }
        #expect(try Data(contentsOf: url) == before)
        #expect(catalog.hosts == [saved])

        try catalog.commit(review, approveCorrections: true)
        correction.id = saved.id
        correction.fingerprint = ""
        #expect(catalog.hosts == [newHost, correction])
        #expect(HostCatalog(file: url).hosts == [newHost, correction])
    }

    @Test func rejectsAmbiguousMatchesAndMultipleCorrectionsForOneHost() throws {
        let a = SavedHost(id: "a", name: "Node", hostname: "node.example", username: "user")
        let b = SavedHost(id: "b", name: "Other", hostname: "other.example", username: "user")
        var ambiguous = a
        ambiguous.hostname = b.hostname
        #expect(throws: HostCatalogError.self) {
            try HostImportPlan(incoming: [ambiguous], existing: [a, b])
        }
        var first = a
        first.hostname = "one.example"
        var second = a
        second.id = "external"
        second.hostname = "two.example"
        #expect(throws: HostCatalogError.self) {
            try HostImportPlan(incoming: [first, second], existing: [a])
        }
    }

    @Test @MainActor func staleReviewAndUnreadableCatalogCannotOverwriteSavedHosts() throws {
        let url = temporaryCatalogFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let catalog = HostCatalog(file: url)
        let a = SavedHost(name: "One", hostname: "one.example", username: "")
        let b = SavedHost(name: "Two", hostname: "two.example", username: "")
        let review = try catalog.review([a])
        try catalog.add(b)
        #expect(throws: HostCatalogError.self) { try catalog.commit(review, approveCorrections: true) }
        #expect(HostCatalog(file: url).hosts == [b])

        let unreadable = Data("broken catalog".utf8)
        try unreadable.write(to: url)
        let invalid = HostCatalog(file: url)
        #expect(invalid.loadIssue != nil)
        #expect(throws: HostCatalogError.self) { try invalid.add(a) }
        #expect(try Data(contentsOf: url) == unreadable)
    }

    @Test @MainActor func byteDistinctSocketEditsClearTrustWithoutChangingTheBookmarkID() throws {
        let url = temporaryCatalogFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let catalog = HostCatalog(file: url)
        var saved = SavedHost(name: "Node", hostname: "node.example", username: "operator", socket: "/tmp/café ")
        saved.fingerprint = "SHA256:" + String(repeating: "A", count: 43)
        try catalog.add(saved)

        var edited = saved
        edited.socket = "/tmp/cafe\u{301} "
        try catalog.update(edited, replacing: saved)

        let persisted = try #require(HostCatalog(file: url).hosts.first)
        #expect(persisted.id == saved.id)
        #expect(persisted.socket.utf8.elementsEqual(edited.socket.utf8))
        #expect(persisted.fingerprint.isEmpty)
    }

    @Test @MainActor func metadataEditsKeepStableIdentityAndOnlyKeepPinsForTheSameEndpoint() throws {
        let url = temporaryCatalogFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let catalog = HostCatalog(file: url)
        var saved = SavedHost(name: "Node", hostname: "node.example", port: 22, username: "operator")
        saved.fingerprint = "SHA256:" + String(repeating: "A", count: 43)
        try catalog.add(saved)

        var draft = saved
        draft.id = "changed-id"
        draft.name = "Renamed node"
        draft.hostname = "NODE.example"
        draft.fingerprint = "SHA256:" + String(repeating: "B", count: 43)
        try catalog.update(draft, replacing: saved)
        let updated = try #require(catalog.hosts.first)
        #expect(updated.id == saved.id)
        #expect(updated.name == draft.name)
        #expect(updated.socket == draft.socket)
        #expect(updated.fingerprint == saved.fingerprint)

        draft.username = "other"
        try catalog.update(draft, replacing: updated)
        let differentAccount = try #require(catalog.hosts.first)
        #expect(differentAccount.id == saved.id)
        #expect(differentAccount.username == "other")
        #expect(differentAccount.fingerprint.isEmpty)
        #expect(HostCatalog(file: url).hosts == [differentAccount])

        try catalog.confirmFingerprint(saved.fingerprint, for: differentAccount)
        let pinnedAccount = try #require(catalog.hosts.first)
        draft.port = 2222
        try catalog.update(draft, replacing: pinnedAccount)
        #expect(catalog.hosts.first?.port == 2222)
        #expect(catalog.hosts.first?.fingerprint == "")
    }

    @Test @MainActor func staleHostChangesCannotWriteOrRemoveAReplacement() throws {
        let url = temporaryCatalogFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let catalog = HostCatalog(file: url)
        let saved = SavedHost(name: "Original", hostname: "node.example", username: "operator")
        let other = SavedHost(name: "Other", hostname: "other.example", username: "operator")
        try catalog.add(saved)
        try catalog.add(other)

        var edited = saved
        edited.name = "Updated"
        try catalog.update(edited, replacing: saved)
        let before = try Data(contentsOf: url)
        #expect(throws: HostCatalogError.self) { try catalog.update(saved, replacing: saved) }
        #expect(throws: HostCatalogError.self) { try catalog.remove(saved) }
        var invalid = edited
        invalid.port = 0
        #expect(throws: HostCatalogError.self) { try catalog.update(invalid, replacing: edited) }
        #expect(try Data(contentsOf: url) == before)

        try catalog.remove(edited)
        #expect(catalog.hosts == [other])
        #expect(HostCatalog(file: url).hosts == [other])
    }

    private func file(_ rows: String) -> Data {
        Data(#"{"schema":"ruwac.hosts.v1","hosts":[\#(rows)]}"#.utf8)
    }

    @Test @MainActor func editingAndRemovingOneOpenBookmarkKeepsTheNeighbor() throws {
        let file = temporaryCatalogFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let catalog = HostCatalog(file: file)
        let pin = "SHA256:" + String(repeating: "A", count: 43)
        let first = SavedHost(name: "First", hostname: "one", username: "user", fingerprint: pin)
        let second = SavedHost(name: "Second", hostname: "two", username: "user", fingerprint: pin)
        var tabs = OpenHostTabs()
        for host in [first, second] {
            try catalog.add(host)
            tabs.open(host.id)
        }
        var rename = second
        rename.name = "Renamed"
        try catalog.update(rename, replacing: second)
        let renamed = try #require(catalog.hosts.last)
        #expect(HostTabIdentity(renamed) == HostTabIdentity(second))
        var change = renamed
        change.hostname = "replacement"
        try catalog.update(change, replacing: renamed)
        let changed = try #require(catalog.hosts.last)
        #expect(changed.fingerprint.isEmpty && HostTabIdentity(changed) != HostTabIdentity(renamed))
        #expect(throws: HostCatalogError.self) { try catalog.remove(renamed) }
        try catalog.remove(changed)
        #expect(tabs.close(changed.id) == first.id)
        #expect(tabs.ids == [first.id])
        #expect(HostCatalog(file: file).hosts == [first])
    }

    private func temporaryCatalogFile() -> URL {
        URL.temporaryDirectory.appending(path: "\(UUID().uuidString)/Hosts.json")
    }
}

import Foundation
import Testing
@testable import RUWAC

@Suite
@MainActor
struct TerminalDeliveryJournalTests {
    @Test
    func markerIsDurableAndBoundToTheExactPinnedRouteAndProcess() throws {
        let catalog = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
            .appending(path: "Hosts.json")
        defer { try? FileManager.default.removeItem(at: catalog.deletingLastPathComponent()) }
        let journal = TerminalDeliveryJournal(catalog: catalog)
        var host = SavedHost(name: "Fixture", hostname: "fixture.invalid", username: "test")
        host.fingerprint = "SHA256:fixture"
        host.socket = "/tmp/caf\u{00e9}"
        func job(pane: String = "pane-a", start: UInt64 = 10, foreground: Int = 51) -> TerminalJob {
            TerminalJob(session: "session-a", window: "window-a", pane: pane, pid: 40, started: start,
                        phase: "running", ended: false, foreground: .init(pid: foreground, command: "codex"))
        }

        #expect(try journal.isPending(host: host, job: job()) == false)
        let marker = try journal.begin(host: host, job: job())
        #expect(try Data(contentsOf: marker) == Data([1]))
        #expect(marker.lastPathComponent.count == 64)

        let reopened = TerminalDeliveryJournal(catalog: catalog)
        #expect(try reopened.isPending(host: host, job: job()))
        var alternate = host
        alternate.socket = "/tmp/cafe\u{0301}"
        #expect(try reopened.isPending(host: alternate, job: job()) == false)
        alternate = host
        alternate.fingerprint = "SHA256:different"
        #expect(try reopened.isPending(host: alternate, job: job()) == false)
        #expect(try reopened.isPending(host: host, job: job(pane: "pane-b")) == false)
        #expect(try reopened.isPending(host: host, job: job(start: 11)) == false)
        #expect(try reopened.isPending(host: host, job: job(foreground: 52)) == false)

        try reopened.clear(host: host, job: job())
        #expect(try journal.isPending(host: host, job: job()) == false)
    }
}

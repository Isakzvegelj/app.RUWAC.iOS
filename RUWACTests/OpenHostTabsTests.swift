import Testing
@testable import RUWAC

struct OpenHostTabsTests {
    @Test func repeatedVisitsKeepOneTabAndClosureSelectsANeighbor() {
        var tabs = OpenHostTabs()
        for id in ["one", "two", "three", "one"] { tabs.open(id) }
        #expect(tabs.ids == ["one", "two", "three"])
        #expect(tabs.close("two") == "three")
        tabs.retain(["one", "four"])
        #expect(tabs.ids == ["one"])
        #expect(tabs.close("one") == nil)
        #expect(tabs.ids.isEmpty)
    }

    @Test func renamingOrRegroupingAHostKeepsItsOpenWorkspace() {
        let host = SavedHost(name: "Work", hostname: "node", username: "user")
        var edited = host
        edited.name = "Workshop"
        edited.group = "Lab"
        #expect(HostTabIdentity(host) == HostTabIdentity(edited))
        edited.auth = .phoneKey
        #expect(HostTabIdentity(host) != HostTabIdentity(edited))
        edited = host
        edited.port += 1
        #expect(HostTabIdentity(host) != HostTabIdentity(edited))
    }

    @Test func changedEndpointInvalidatesTheWorkspaceEvenForByteDistinctSocketNames() {
        let original = SavedHost(name: "Host", hostname: "node", username: "user", socket: "/tmp/é")
        var changed = original
        changed.socket = "/tmp/e\u{301}"
        #expect(HostTabIdentity(original) != HostTabIdentity(changed))
        changed = original
        changed.fingerprint = "different"
        #expect(HostTabIdentity(original) != HostTabIdentity(changed))
    }
}

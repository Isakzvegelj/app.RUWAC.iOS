import Testing
@testable import RUWAC

struct OpenHostTabsTests {
    @Test func switcherDistinguishesDuplicateNamesAcrossLoginsAndSocketRoutes() {
        let first = SavedHost(id: "one", name: "Build", hostname: "node", username: "work", socket: "/tmp/é")
        var second = first
        second.id = "two"
        second.socket = "/tmp/e\u{301}"
        var otherLogin = first
        otherLogin.id = "three"
        otherLogin.username = "other"
        let unique = SavedHost(id: "four", name: "Lab", hostname: "lab", username: "test")
        let hosts = [first, second, otherLogin, unique]
        let titles = OpenHostTabs.titles(for: hosts)
        #expect(titles["four"] == "Lab")
        #expect(titles["three"] == "Build · other@node:9223")
        #expect(titles["one"] == "Build · work@node:9223 · /tmp/é · one")
        #expect(titles["two"] == "Build · work@node:9223 · /tmp/e\u{301} · two")
        #expect(Set(titles.values).count == hosts.count)
        #expect(OpenHostTabs.titles(for: Array(hosts.reversed())) == titles)
    }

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

    @Test func catalogChangesFromAnotherWindowKeepTheNearestSurvivingTab() {
        var tabs = OpenHostTabs()
        for id in ["one", "two", "three", "four"] { tabs.open(id) }
        #expect(tabs.retain(["one", "four", "unopened"], selecting: "two") == "four")
        #expect(tabs.ids == ["one", "four"])
        #expect(tabs.retain(["one", "unopened"], selecting: "four") == "one")
        #expect(tabs.retain(["one", "unopened"], selecting: "one") == "one")
        #expect(tabs.retain(["unopened"], selecting: "one") == nil)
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

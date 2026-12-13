import Testing
import UIKit
@testable import HermesHQNative

@MainActor struct PaletteDrawerConfirmationRevisionTests {
    @Test func rejectedReturnCannotStickOrConsumeItsSuccessor() {
        var flight = MoreSearch.Flight()
        let first = flight.begin()
        flight.requestReturn()
        let second = flight.begin()
        flight.requestReturn()
        #expect(flight.finish(first, accepted: false) == nil)
        #expect(flight.pending)
        #expect(flight.finish(second, accepted: false) == false)
        #expect(!flight.pending)
        let third = flight.begin()
        #expect(flight.finish(third, accepted: true) == false)
        #expect(flight.finish(third, accepted: true) == nil)
    }

    @Test func sameAccountDoesNotAuthorizeChangedPermissionsOrderOrCatalog() {
        let owner = NSObject()
        func revision(readOnly: Bool = false, allGateways: Bool = false, tabs: [String] = ["tab-bots", "tab-jobs"], title: String = "Jobs") -> MoreSearchUI.Revision {
            let access = MoreSearchUI.Access(account: "gateway", services: ObjectIdentifier(owner), client: ObjectIdentifier(owner),
                                             capabilities: [], readOnly: readOnly, allGateways: allGateways, tabs: tabs)
            return MoreSearchUI.Revision(access: access, bots: [], pages: [.init(id: "tab-jobs", title: title)],
                                         actions: [], settings: [], sessions: [], recent: false)
        }
        #expect(revision() != revision(readOnly: true))
        #expect(revision() != revision(allGateways: true))
        #expect(revision() != revision(tabs: ["tab-jobs", "tab-bots"]))
        #expect(revision() != revision(title: "Other"))
    }

    @Test func tabIdentityIsNotItsPositionOrTitle() {
        let a = UIViewController(), b = UIViewController()
        a.tabBarItem.accessibilityIdentifier = "tab-a"
        b.tabBarItem.accessibilityIdentifier = "tab-b"
        a.tabBarItem.title = "Tool"
        b.tabBarItem.title = "Tool"
        let id = MoreSearchUI.tabID(a)
        #expect([b, a].first { MoreSearchUI.tabID($0) == id } === a)
        #expect(MoreSearchUI.tabID(b) != id)
    }

    @Test func exactSlashRevalidatesAndDenialDropsBothExactAndPrefixes() {
        var memory = CompletionMemory()
        let key = "slash|/m"
        let answer = ComposerDrawerModel.answer(["items": [["text": "model"]]], asked: "/m")
        memory.remember(key, answer)
        #expect(memory.suggestion(key) == answer)
        #expect(memory.wantsAsk(key, revalidate: true))
        memory.discardSlash()
        #expect(memory.suggestion(key) == nil)
        #expect(memory.suggestion("slash|/mo") == nil)
    }

    @Test func catalogMetadataChangeInvalidatesEvenIdenticalNames() {
        let old = CommandsCatalog(pairs: [("/tool", "Tool")])
        var changed = old
        changed.commands = ["/tool": .init(argumentMode: nil, desktop: "hidden")]
        #expect(CommandRevision(old) == CommandRevision(old))
        #expect(CommandRevision(old) != CommandRevision(changed))
    }

    @Test func removedSkillCannotReappearFromCompletion() {
        let answer = ComposerDrawerModel.answer(["items": [["text": "revoked", "kind": "skill"]]], asked: "/rev")
        let rows = ComposerDrawerModel.slashSections(text: "/rev", catalog: CommandsCatalog(pairs: []),
                                                    catalogLoading: false, isBotChat: false, remote: answer, recent: [])
        #expect(rows?.flatMap(\.rows).contains { $0.title == "/revoked" } != true)
    }

    @Test func runtimeChangeRejectsProfileFallback() {
        let fixture = MenusFixtureChat()
        let live = fixture.session
        let scope = CommandScope(live)
        CommandsCatalogCache.shared.store(CommandsCatalog(pairs: [("/old", "Old")]), for: live.commandsCatalogKey, profile: live.profile)
        live.runtimeSessionId = fixture.rid2
        #expect(scope != CommandScope(live))
        #expect(live.latestCommandsCatalog != nil)
        #expect(CommandScope(live).cached(live) == nil)
    }

    @Test func cancellationDuringSuspensionWinsOverLateConsent() async {
        let request = ChatMenus.ModelConfirmation()
        let ready = MenusGate()
        var late: AlertAnswer<Bool>?
        let task = Task { @MainActor in
            await request.wait(message: "Test") { _, answer in
                late = answer
                ready.release()
            }
        }
        await ready.wait()
        task.cancel()
        let result = await task.value
        #expect(!result)
        #expect(!request.begin(cancelled: false))
        late?.answer(true)
        request.cancel()
    }
}

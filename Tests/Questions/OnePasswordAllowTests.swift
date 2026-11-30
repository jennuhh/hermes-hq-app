// [1password-allow] Allow in 1Password: the add-on's answers, the page's steps against a stand-in add-on, the unlock
// sheet's button, and the Passwords page's line.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite("1Password: allow in its own app", .serialized)
struct OnePasswordAllowTests {
    typealias Wire = OnePasswordAllowWire

    /// A stand-in add-on: the calls it got, and the answers it gives in turn for each path.
    final class AddOn {
        var calls: [(path: String, method: String, body: [String: Any]?)] = []
        var answers: [String: [(Int, [String: Any]?)]] = [:]
        func call(_ path: String, _ method: String, _ body: [String: Any]?) async -> (status: Int, body: [String: Any]?) {
            calls.append((path, method, body))
            let key = "\(method) \(path)"
            guard var queue = answers[key], !queue.isEmpty else { return (404, nil) }
            let next = queue.count > 1 ? queue.removeFirst() : queue[0]
            answers[key] = queue
            return (next.0, next.1)
        }
    }

    let vaults: [[String: Any]] = [["id": "v-hermes", "name": "Hermes", "items": 6], ["id": "v-work", "name": "Work", "items": 1]]

    func settle(_ model: OnePasswordAllowModel, _ done: (OnePasswordAllowModel.Phase) -> Bool) async {
        for _ in 0..<400 where !done(model.phase) { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theAddOnsAnswersAreRead() {
        #expect(Wire.status(nil) == Wire.Status())
        #expect(Wire.status(["supported": true, "connected": true, "ours": true, "vaults": ["Hermes", "Work"], "bots": 3])
                == Wire.Status(supported: true, connected: true, ours: true, vaults: ["Hermes", "Work"], bots: 3))
        #expect(Wire.job(["job": "j", "state": "waiting"])?.job == .waiting)
        #expect(Wire.job(["job": "j", "state": "choose", "vaults": vaults, "account": "my.1password.example"])?.job
                == .choose([Wire.Vault(id: "v-hermes", name: "Hermes", items: 6), Wire.Vault(id: "v-work", name: "Work", items: 1)],
                           account: "my.1password.example"))
        #expect(Wire.job(["job": "j", "state": "done", "saved": 3, "vaults": [["id": "v-hermes", "name": "Hermes"]]])?.job
                == .done(bots: 3, vaults: ["Hermes"]))
        #expect(Wire.job(["job": "j", "state": "failed", "detail": "1Password wasn’t allowed.", "code": "denied"])?.job
                == .failed("1Password wasn’t allowed.", code: "denied"))
        #expect(Wire.job(["state": "waiting"]) == nil && Wire.job(["job": "j", "state": "odd"]) == nil && Wire.job(nil) == nil)
    }

    @Test func theWords() {
        #expect(Wire.list([]) == "" && Wire.list(["Hermes"]) == "Hermes" && Wire.list(["Hermes", "Work"]) == "Hermes and Work")
        #expect(Wire.list(["Hermes", "Work", "Family"]) == "Hermes, Work and Family")
        #expect(Wire.vaultDetail(Wire.Vault(id: "a", name: "A", items: 1)) == "1 item")
        #expect(Wire.vaultDetail(Wire.Vault(id: "a", name: "A", items: 12)) == "12 items")
        #expect(Wire.vaultDetail(Wire.Vault(id: "a", name: "A", items: nil)) == nil)
        #expect(Wire.doneLine(bots: 3, vaults: ["Hermes"]) == "Your 3 bots can fill logins from the Hermes vault from now on. Nobody is asked again.")
        #expect(Wire.doneLine(bots: 1, vaults: ["Hermes", "Work"]).hasPrefix("This bot can fill logins from Hermes and Work"))
        #expect(Wire.connectedLine(Wire.Status(supported: true, connected: true, ours: true, vaults: ["Hermes"]))
                == "On: bots fill logins from Hermes. Allowed for good.")
    }

    @Test func aVaultNamedHermesIsTickedAndOneVaultIsTheAnswer() {
        let hermes = Wire.Vault(id: "h", name: "hermes", items: 2), work = Wire.Vault(id: "w", name: "Work", items: 9)
        #expect(Wire.firstPick([hermes, work]) == ["h"] && Wire.firstPick([work]) == ["w"])
        #expect(Wire.firstPick([work, Wire.Vault(id: "f", name: "Family", items: nil)]).isEmpty)
        #expect(!Wire.offersNewVault([hermes, work]) && Wire.offersNewVault([work]) && Wire.offersNewVault([]))
    }

    @Test func allowThenPickThenDone() async {
        let addOn = AddOn()
        let route = Wire.route + "/allow"
        addOn.answers["POST \(route)"] = [(200, ["job": "j1", "state": "waiting"])]
        addOn.answers["GET \(route)/j1"] = [(200, ["job": "j1", "state": "waiting"]), (0, nil),
                                             (200, ["job": "j1", "state": "choose", "vaults": vaults, "account": "x"])]
        let model = OnePasswordAllowModel()
        model.call = addOn.call
        model.pause = .milliseconds(1)
        model.start()
        await settle(model) { if case .choose = $0 { true } else { false } }
        #expect(model.phase == .choose([Wire.Vault(id: "v-hermes", name: "Hermes", items: 6), Wire.Vault(id: "v-work", name: "Work", items: 1)]))
        #expect(model.picked == ["v-hermes"] && !model.makeNew && model.canGive)

        model.picked.insert("v-work")
        addOn.answers["POST \(route)/j1"] = [(200, ["job": "j1", "state": "making"])]
        addOn.answers["GET \(route)/j1"] = [(200, ["job": "j1", "state": "making"]),
                                             (200, ["job": "j1", "state": "done", "saved": 3, "vaults": vaults])]
        model.give()
        #expect(model.phase == .making)
        await settle(model) { if case .done = $0 { true } else { false } }
        #expect(model.phase == .done(bots: 3, vaults: ["Hermes", "Work"]))
        let sent = addOn.calls.first { $0.method == "POST" && $0.path == "\(route)/j1" }?.body
        #expect(Set(sent?["vaults"] as? [String] ?? []) == ["v-hermes", "v-work"] && sent?["create"] as? Bool == false)
        #expect(OnePasswordAllowModel.known.connected && OnePasswordAllowModel.known.vaults == ["Hermes", "Work"])
        OnePasswordAllowModel.known = Wire.Status()
    }

    @Test func noVaultsOffersANewOneAndNothingPickedGivesNothing() async {
        let addOn = AddOn()
        let route = Wire.route + "/allow"
        addOn.answers["POST \(route)"] = [(200, ["job": "j2", "state": "waiting"])]
        addOn.answers["GET \(route)/j2"] = [(200, ["job": "j2", "state": "choose", "vaults": [[String: Any]]()])]
        let model = OnePasswordAllowModel()
        model.call = addOn.call
        model.pause = .milliseconds(1)
        model.start()
        await settle(model) { if case .choose = $0 { true } else { false } }
        #expect(model.phase == .choose([]) && model.makeNew && model.canGive)
        model.makeNew = false
        #expect(!model.canGive)
        model.give()
        #expect(model.phase == .choose([]))   // nothing sent
        #expect(!addOn.calls.contains { $0.method == "POST" && $0.path.hasSuffix("/j2") })
    }

    @Test func notAllowedAndARefusedStartSayWhy() async {
        let addOn = AddOn()
        let route = Wire.route + "/allow"
        addOn.answers["POST \(route)"] = [(200, ["job": "j3", "state": "waiting"])]
        addOn.answers["GET \(route)/j3"] = [(200, ["job": "j3", "state": "failed", "detail": "1Password wasn’t allowed. Try again, then click Allow in 1Password.", "code": "denied"])]
        let model = OnePasswordAllowModel()
        model.call = addOn.call
        model.pause = .milliseconds(1)
        model.start()
        await settle(model) { if case .failed = $0 { true } else { false } }
        #expect(model.phase == .failed("1Password wasn’t allowed. Try again, then click Allow in 1Password.", code: "denied"))

        addOn.answers["POST \(route)"] = [(409, ["ok": false, "detail": "1Password’s command-line tool isn’t installed on this computer.", "code": "no-cli"])]
        model.start()
        await settle(model) { if case .failed(_, "no-cli") = $0 { true } else { false } }
        #expect(model.phase == .failed("1Password’s command-line tool isn’t installed on this computer.", code: "no-cli"))

        addOn.answers["POST \(route)"] = [(200, ["job": "j4", "state": "waiting"])]
        addOn.answers["GET \(route)/j4"] = [(404, nil)]   // Hermes restarted under it
        model.start()
        await settle(model) { if case .failed(_, "gone") = $0 { true } else { false } }
        #expect(model.phase == .failed("Hermes restarted before this finished. Try again.", code: "gone"))
    }

    @Test func anAddOnWithoutItIsNotSupported() async {
        let addOn = AddOn()
        #expect(await OnePasswordAllowModel.status(call: addOn.call) == Wire.Status())
        addOn.answers["GET \(Wire.route)?profile=ivy"] = [(200, ["supported": true, "connected": false])]
        #expect(await OnePasswordAllowModel.status(profile: "ivy", call: addOn.call).supported)
        addOn.answers["DELETE \(Wire.route)"] = [(200, ["ok": true, "removed": 2])]
        #expect(await OnePasswordAllowModel.disconnect(call: addOn.call))
        OnePasswordAllowModel.known = Wire.Status()
    }

    @Test func theUnlockSheetOpensOn1PasswordsAllowOnlyFor1PasswordAndOnlyWhenTheAddOnCan() {
        let asks = ValuePrompt(id: "srq-1", kind: .vaultUnlock, params: ["backend": "onepassword", "display_name": "1Password"])
        #expect(PromptSheetCopy.asksOnePassword(asks))
        #expect(!PromptSheetCopy.asksOnePassword(ValuePrompt(id: "", kind: .vaultUnlock, params: ["backend": "bitwarden"])))
        #expect(!PromptSheetCopy.asksOnePassword(ValuePrompt(id: "", kind: .vaultSaveLogin, params: ["backend": "onepassword"])))

        // An add-on that can't ask 1Password: the master password sheet, as it was.
        OnePasswordAllowModel.known = Wire.Status()
        let plain = PromptSheetController.make(asks, botName: "Ivy")
        plain.sheet.loadViewIfNeeded()
        plain.sheet.viewWillAppear(false)
        #expect(!plain.sheet.debugAllowOpened && plain.navigation.viewControllers.count == 1)
        plain.sheet.debugType(["hunter2-master"])
        #expect(plain.sheet.value == "hunter2-master")

        // One that can: the sheet is the Allow in 1Password page, with no master password field in sight.
        OnePasswordAllowModel.known = Wire.Status(supported: true)
        let allow = PromptSheetController.make(asks, botName: "Ivy")
        allow.sheet.loadViewIfNeeded()
        allow.sheet.viewWillAppear(false)
        #expect(allow.sheet.debugAllowOpened && allow.navigation.viewControllers.count == 1)   // in its place: no Back
        #expect(allow.navigation.topViewController !== allow.sheet)

        // Another manager's unlock never opens it.
        let other = PromptSheetController.make(ValuePrompt(id: "srq-2", kind: .vaultUnlock, params: ["backend": "bitwarden"]))
        other.sheet.loadViewIfNeeded()
        other.sheet.viewWillAppear(false)
        #expect(!other.sheet.debugAllowOpened && other.navigation.viewControllers.count == 1)
        OnePasswordAllowModel.known = Wire.Status()
        #expect(Wire.allowed.unicodeScalars.first?.value == 0x1D)   // never something a person types
    }

    @Test func awayFromTheComputerThePasswordIsSentOnceAndAWrongOneComesBackToTheBox() async {
        let addOn = AddOn()
        let route = Wire.route + "/allow"
        let model = OnePasswordAllowModel(byPassword: true)
        model.call = addOn.call
        model.pause = .milliseconds(1)
        model.resume()
        #expect(model.phase == .signIn(nil) && addOn.calls.isEmpty)   // nothing is asked of the computer

        addOn.answers["POST \(route)"] = [(200, ["job": "p1", "state": "waiting"])]
        addOn.answers["GET \(route)/p1"] = [(200, ["job": "p1", "state": "failed", "detail": "1Password didn’t take that password. Try again.", "code": "password"])]
        model.start(password: "not-it")
        await settle(model) { if case .signIn(.some) = $0 { true } else { false } }
        #expect(model.phase == .signIn("1Password didn’t take that password. Try again."))
        #expect(addOn.calls.first { $0.method == "POST" }?.body?["password"] as? String == "not-it")

        addOn.answers["POST \(route)"] = [(200, ["job": "p2", "state": "waiting"])]
        addOn.answers["GET \(route)/p2"] = [(200, ["job": "p2", "state": "choose", "vaults": vaults])]
        model.start(password: "correct horse")
        await settle(model) { if case .choose = $0 { true } else { false } }
        if case .choose(let found) = model.phase { #expect(found.count == 2) } else { Issue.record("not at the vaults") }
        #expect(Wire.status(["supported": true, "password": true]).password && !Wire.status(["supported": true]).password)
    }

    @Test func thePrivateVaultsLoginsMoveToMainOnlyOnATick() async {
        let addOn = AddOn()
        let route = Wire.route + "/allow"
        addOn.answers["POST \(route)"] = [(200, ["job": "m1", "state": "waiting"])]
        addOn.answers["GET \(route)/m1"] = [(200, ["job": "m1", "state": "choose", "vaults": vaults,
                                                     "private": ["name": "Private", "logins": 212]])]
        let model = OnePasswordAllowModel()
        model.call = addOn.call
        model.pause = .milliseconds(1)
        model.start()
        await settle(model) { if case .choose = $0 { true } else { false } }
        #expect(model.privateVault?.name == "Private" && model.privateVault?.logins == 212 && !model.movePrivate)   // never ticked for you
        #expect(Wire.giveTitle(moving: nil) == "Give Access" && Wire.giveTitle(moving: 212) == "Move 212 logins and Give Access")
        #expect(Wire.giveTitle(moving: 1) == "Move 1 login and Give Access" && Wire.moveTitle("Private") == "Move Private Logins to Main")
        let words = Wire.moveWords(name: "Private", logins: 212)
        #expect(words.contains("212 logins move into a vault of your own named Main") && words.contains("Nothing is deleted"))

        model.picked = []
        #expect(!model.canGive)
        model.movePrivate = true
        #expect(model.canGive)   // Private alone is enough
        addOn.answers["POST \(route)/m1"] = [(200, ["job": "m1", "state": "making"])]
        addOn.answers["GET \(route)/m1"] = [(200, ["job": "m1", "state": "moving", "moved": 30, "unmoved": 1, "total": 212]),
                                             (200, ["job": "m1", "state": "making"]),
                                             (200, ["job": "m1", "state": "done", "saved": 3, "unmoved": 1,
                                                    "vaults": [["id": "v-main", "name": "Main"]]])]
        model.give()
        await settle(model) { if case .done = $0 { true } else { false } }
        #expect(model.phase == .done(bots: 3, vaults: ["Main"]) && model.unmoved == 1)
        #expect(addOn.calls.first { $0.method == "POST" && $0.path.hasSuffix("/m1") }?.body?["move_private"] as? Bool == true)
        #expect(Wire.job(["job": "j", "state": "moving", "moved": 30, "unmoved": 1, "total": 212])?.job == .moving(moved: 31, total: 212))
        #expect(Wire.movingLine(moved: 31, total: 212) == "Moving logins to Main… 31 of 212")
        #expect(Wire.unmovedLine(1, name: "Private") == " 1 login wouldn’t move and is still in Private.")
        #expect(Wire.privateVault(["private": ["name": "Private", "logins": 0]]) == nil)
        #expect(Wire.privateVault(["job": "j", "state": "choose"]) == nil)   // an add-on before 0.9.94: no row
        OnePasswordAllowModel.known = Wire.Status()
    }

    @Test func withoutTheTickNothingMovesAndChangingVaultsKeepsTheOnesInUse() async {
        let addOn = AddOn()
        let route = Wire.route + "/allow"
        addOn.answers["POST \(route)"] = [(200, ["job": "m2", "state": "waiting"])]
        addOn.answers["GET \(route)/m2"] = [(200, ["job": "m2", "state": "choose", "vaults": vaults,
                                                     "private": ["name": "Private", "logins": 212]])]
        let model = OnePasswordAllowModel()
        model.call = addOn.call
        model.pause = .milliseconds(1)
        model.start()
        await settle(model) { if case .choose = $0 { true } else { false } }
        model.picked = ["v-hermes"]
        addOn.answers["POST \(route)/m2"] = [(200, ["job": "m2", "state": "making"])]
        addOn.answers["GET \(route)/m2"] = [(200, ["job": "m2", "state": "done", "saved": 3, "vaults": [["id": "v-hermes", "name": "Hermes"]]])]
        model.give()
        await settle(model) { if case .done = $0 { true } else { false } }
        #expect(addOn.calls.first { $0.method == "POST" && $0.path.hasSuffix("/m2") }?.body?["move_private"] == nil)
        let both = [Wire.Vault(id: "h", name: "Hermes", items: 1), Wire.Vault(id: "w", name: "Work", items: 1)]
        #expect(Wire.firstPick(both, connected: ["Work"]) == ["w"] && Wire.firstPick(both, connected: []) == ["h"])
        OnePasswordAllowModel.known = Wire.Status()
    }

    func settle(_ model: OnePasswordMoveModel, _ done: (OnePasswordMoveModel.Phase) -> Bool) async {
        for _ in 0..<400 where !done(model.phase) { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func oneApprovalMovesThatOneLogin() async {
        let addOn = AddOn()
        let route = Wire.route + "/move"
        let model = OnePasswordMoveModel(origin: "https://www.shop.example/identity/signin")
        model.call = addOn.call
        model.pause = .milliseconds(1)
        #expect(model.phase == .signIn(nil) && model.site == "shop.example" && addOn.calls.isEmpty)

        addOn.answers["POST \(route)"] = [(200, ["job": "f1", "state": "waiting"])]
        addOn.answers["GET \(route)/f1"] = [(200, ["job": "f1", "state": "found", "site": "shop.example",
                                                     "matches": [["id": "i1", "title": "Example Shop", "user": "me@example.com", "vault": "Private"]]])]
        model.find(password: "correct horse")
        await settle(model) { if case .found = $0 { true } else { false } }
        let match = Wire.Match(id: "i1", title: "Example Shop", user: "me@example.com", vault: "Private")
        #expect(model.phase == .found([match]) && model.picked == "i1")   // one login: it is the one
        let sent = addOn.calls.first { $0.method == "POST" && $0.path == route }?.body
        #expect(sent?["password"] as? String == "correct horse" && sent?["origin"] as? String == "https://www.shop.example/identity/signin")
        // What the approval does is said before the button.
        #expect(Wire.moveLine(match, to: "Hermes") == "Moves “Example Shop” out of your Private vault into your Hermes vault, where your bots can read it. Only this login. It stays yours, and you can move it back in 1Password.")
        #expect(!addOn.calls.contains { $0.method == "POST" && $0.path == "\(route)/f1" })   // nothing moved yet

        addOn.answers["POST \(route)/f1"] = [(200, ["job": "f1", "state": "moving"])]
        addOn.answers["GET \(route)/f1"] = [(200, ["job": "f1", "state": "moving"]), (200, ["job": "f1", "state": "done", "moved_to": "Hermes"])]
        model.move()
        await settle(model) { if case .done = $0 { true } else { false } }
        #expect(model.phase == .done("Hermes"))
        #expect(addOn.calls.first { $0.method == "POST" && $0.path == "\(route)/f1" }?.body?["item"] as? String == "i1")
    }

    @Test func severalLoginsWaitForAPickAndNoLoginOrAWrongPasswordSaySo() async {
        let addOn = AddOn()
        let route = Wire.route + "/move"
        let model = OnePasswordMoveModel(origin: "https://shop.example")
        model.call = addOn.call
        model.pause = .milliseconds(1)
        addOn.answers["POST \(route)"] = [(200, ["job": "f2", "state": "waiting"])]
        addOn.answers["GET \(route)/f2"] = [(200, ["job": "f2", "state": "found", "matches": [
            ["id": "i1", "title": "Shop (me)", "user": "me@example.com", "vault": "Private"],
            ["id": "i2", "title": "Shop (work)", "user": "work@example.com", "vault": "Private"]]])]
        model.find(password: "pw")
        await settle(model) { if case .found = $0 { true } else { false } }
        #expect(model.picked == nil)
        model.move()
        if case .found = model.phase {} else { Issue.record("moved without a pick") }

        addOn.answers["GET \(route)/f2"] = [(200, ["job": "f2", "state": "failed", "detail": "1Password has no login for shop.example outside the vaults your bots already read.", "code": "none"])]
        model.find(password: "pw")
        await settle(model) { if case .failed = $0 { true } else { false } }
        #expect(model.phase == .failed("1Password has no login for shop.example outside the vaults your bots already read.", code: "none"))

        addOn.answers["GET \(route)/f2"] = [(200, ["job": "f2", "state": "failed", "detail": "1Password didn’t take that password. Try again.", "code": "password"])]
        model.find(password: "nope")
        await settle(model) { if case .signIn(.some) = $0 { true } else { false } }
        #expect(model.phase == .signIn("1Password didn’t take that password. Try again."))
    }

    @Test func theLoginSheetIsTheSitesOwnBoxesAndAFillSendsItWithMovingAsTheOtherWay() {
        let asks = ValuePrompt(id: "srq-9", kind: .vaultSaveLogin, params: ["origin": "https://www.shop.example", "site": "www.shop.example"])
        #expect(PromptSheetCopy.offersMove(asks))
        #expect(!PromptSheetCopy.offersMove(ValuePrompt(id: "", kind: .vaultUnlock, params: [:])))
        #expect(PromptSheetCopy.make(asks).title == "Save Your shop.example Login?")   // no "www." to cut the title

        // An add-on that can't: plain fields, no move, as before.
        OnePasswordAllowModel.known = Wire.Status()
        let plain = PromptSheetController.make(asks, botName: "Ivy")
        plain.sheet.loadViewIfNeeded()
        #expect(!plain.sheet.debugWebFields && !plain.sheet.debugMoveOffered && plain.navigation.topViewController === plain.sheet)

        // One that can: the boxes are the site's own page, the sheet stays the sheet, and moving is offered under it.
        OnePasswordAllowModel.known = Wire.Status(supported: true, move: true, password: true, connected: true, ours: true, vaults: ["Hermes"])
        let sheet = PromptSheetController.make(asks, botName: "Ivy")
        sheet.sheet.loadViewIfNeeded()
        sheet.sheet.viewWillAppear(false)
        #expect(sheet.sheet.debugWebFields && sheet.sheet.debugMoveOffered)
        #expect(sheet.navigation.topViewController === sheet.sheet && !sheet.sheet.debugAllowOpened)

        final class Catch: PromptSheetDelegate {
            var answers: [String] = []
            func promptSheet(_ sheet: PromptSheetController, answer value: String) { answers.append(value) }
            func promptSheetTucked(_ sheet: PromptSheetController) {}
        }
        let caught = Catch()
        sheet.sheet.delegate = caught
        sheet.sheet.debugWebFill("m", "", filled: false)                       // typing: nothing is sent
        sheet.sheet.debugWebFill("me@example.com", "hunter2", filled: false)
        #expect(caught.answers.isEmpty && sheet.sheet.value?.contains("hunter2") == true)
        sheet.sheet.debugWebFill("me@example.com", "hunter2", filled: true)    // a password manager filled both: sent at once
        #expect(caught.answers.count == 1 && caught.answers[0].contains("me@example.com"))

        // An address that isn't https, and the Mac, keep plain fields.
        #expect(LoginWebFields.address("http://shop.example") == nil && LoginWebFields.address("shop") == nil)
        #expect(LoginWebFields.address("https://www.shop.example/sign-in?next=1")?.absoluteString == "https://www.shop.example/")
        #expect(LoginWebFields.page(font: 17).contains("autocomplete=\"current-password\"") && !LoginWebFields.page(font: 17).contains("://"))   // nothing is fetched from anywhere
        OnePasswordAllowModel.known = Wire.Status()
        #expect(Wire.site("https://www.shop.example/a") == "shop.example")
        #expect(Wire.movedAnswer.contains("hermes-hq:moved") && Wire.status(["move": true]).move)
    }

    @Test func aTuckedPagePicksTheSameRequestUp() async {
        let addOn = AddOn()
        let route = Wire.route + "/allow"
        addOn.answers["POST \(route)"] = [(200, ["job": "j5", "state": "waiting"])]
        addOn.answers["GET \(route)/j5"] = [(200, ["job": "j5", "state": "waiting"])]
        let model = OnePasswordAllowModel()
        model.call = addOn.call
        model.pause = .milliseconds(1)
        model.resume()   // first show: asks
        await settle(model) { $0 == .waiting }
        model.stop()     // the sheet is tucked
        addOn.answers["GET \(route)/j5"] = [(200, ["job": "j5", "state": "choose", "vaults": vaults])]
        model.resume()   // opened again: the same request, not a second one
        await settle(model) { if case .choose = $0 { true } else { false } }
        #expect(addOn.calls.filter { $0.method == "POST" }.count == 1)
        if case .choose(let found) = model.phase { #expect(found.count == 2) } else { Issue.record("not at the vaults") }
    }

    @Test func thePasswordsPagesLine() throws {
        func source(_ json: String) throws -> VaultSource { try #require(VaultSource(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))) }
        let locked = try source(#"{"name":"onepassword","display_name":"1Password","enabled":true,"needs_unlock":true,"unlocked":false,"installed":true}"#)
        let open = try source(#"{"name":"onepassword","display_name":"1Password","enabled":true,"needs_unlock":true,"unlocked":true,"installed":true}"#)
        let off = try source(#"{"name":"onepassword","display_name":"1Password","enabled":false,"needs_unlock":true,"unlocked":false,"installed":true}"#)
        let can = Wire.Status(supported: true)
        #expect(PasswordsLayout.sourceLine(locked, onePassword: nil) == VaultSource.subtitle(locked))
        #expect(PasswordsLayout.sourceLine(locked, onePassword: can) == "On, but locked: allow it in 1Password so bots can fill logins.")
        #expect(PasswordsLayout.sourceLine(open, onePassword: can) == "On: unlocked for now. Allow it in 1Password and bots aren’t asked again.")
        #expect(PasswordsLayout.sourceLine(off, onePassword: can) == VaultSource.subtitle(off))
        #expect(PasswordsLayout.sourceLine(open, onePassword: Wire.Status(supported: true, connected: true, ours: true, vaults: ["Hermes", "Work"]))
                == "On: bots fill logins from Hermes and Work. Allowed for good.")
    }
}

// The stand-in holds the main chat as a scheduled job does. Both messages stay in that chat.
import XCTest

extension SessionsTests {
    /// The `prompt.submit` and `session.create` calls the stand-in has taken, in order.
    private func rpcCalls(_ method: String) -> [[String: Any]] {
        let rpc = ((try? account.control("/__fixture/state")) ?? [:])["rpc"] as? [[String: Any]] ?? []
        return rpc.filter { $0["method"] as? String == method }.compactMap { $0["params"] as? [String: Any] }
    }

    /// The chats (runtime ids) a `prompt.submit` with these words went to.
    private func chatsSent(_ text: String) -> Set<String> {
        Set(rpcCalls("prompt.submit").filter { $0["text"] as? String == text }.compactMap { $0["session_id"] as? String })
    }

    @MainActor func test111_BusyChatKeepsBothMessagesInOrder() throws {
        let question = "What time is the flight?"
        let answer = "The flight leaves at 9:40."
        fixture("/__fixture/mode", ["prompts": "hold", "threads": "reply", "owned": true, "answer": answer])
        let app = launch()
        app.buttons["Bots"].firstMatch.tap()
        let bot = app.cells["bot-row-research"]
        XCTAssertTrue(bot.waitForExistence(timeout: 15), "the Research row")
        bot.tap()
        XCTAssertTrue(app.tables["chat.table"].waitForExistence(timeout: 10), "the bot's chat opens")
        Thread.sleep(forTimeInterval: 1.0)
        type(app, question, send: true)

        let waiting = app.descendants(matching: .any)["chat.ownerWait"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 8))
        let original = try XCTUnwrap(chatsSent(question).first)
        let followUp = "Use the new schedule."
        type(app, followUp, send: true)
        XCTAssertTrue(app.descendants(matching: .any)["chat.queue.item"].waitForExistence(timeout: 5))
        XCTAssertTrue(chatsSent(followUp).isEmpty)
        XCTAssertFalse(app.descendants(matching: .any)["composer.busyThread"].exists)
        shot(app, "busy-chat-waiting")

        fixture("/__fixture/mode", ["owned": false, "prompts": "reply", "answer": answer])
        XCTAssertTrue(waitUntil(25) { !self.chatsSent(followUp).isEmpty })
        XCTAssertEqual(chatsSent(question), [original])
        XCTAssertEqual(chatsSent(followUp), [original])
        XCTAssertEqual(rpcCalls("prompt.submit").filter { $0["text"] as? String == followUp }.count, 1)
        XCTAssertFalse(rpcCalls("session.create").contains { $0["messages"] != nil })
        XCTAssertFalse(app.descendants(matching: .any)["chat.sendFailure"].exists)
        XCTAssertFalse(waiting.exists)
        XCTAssertEqual(app.textViews["composer.text"].value as? String ?? "", "")
        shot(app, "busy-chat-follow-up")
    }
}

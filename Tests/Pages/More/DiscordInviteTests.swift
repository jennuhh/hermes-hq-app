import Foundation
import Testing
@testable import HermesHQNative

@MainActor
struct DiscordInviteTests {
    @Test func inviteReturnsOnTheTwentiethLaunchAfterEachDismissal() {
        let suite = "DiscordInviteTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: "hqn.more.discordInvite.closed")
        HQCommunity.recordLaunch(in: defaults)
        #expect(!HQCommunity.cardClosed(in: defaults))

        func checkReminder() {
            #expect(HQCommunity.cardClosed(in: defaults))
            for launch in 1..<20 {
                HQCommunity.recordLaunch(in: defaults)
                #expect(HQCommunity.cardClosed(in: defaults), "Hidden on launch \(launch)")
            }
            HQCommunity.recordLaunch(in: defaults)
            #expect(!HQCommunity.cardClosed(in: defaults))
            HQCommunity.recordLaunch(in: defaults)
            #expect(!HQCommunity.cardClosed(in: defaults))
        }

        // A dismissal saved before launch counting started gets the same full interval.
        defaults.set(true, forKey: "hqn.more.discordInvite.closed.v2")
        checkReminder()
        HQCommunity.setCardClosed(true, in: defaults)
        checkReminder()
    }
}

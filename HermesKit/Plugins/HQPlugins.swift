// [hq-plugins] Hermes HQ's own plugins that anyone can add: the ones in HQ's public plugins repository that are not
// part of the app's setup (hermes-hq-push and hermes-hq-browser are; the app installs and updates those itself).
// Owner 2026-11-27: Proactivity was public but listed nowhere, so nobody but the owner could find it. They show as
// "From Hermes HQ" on the Plugins tab and in the Marketplace, and install with the call Install from Git uses
// (`plugins.manage install {identifier}`): the newest version from the repository. They are not in Nous's catalog and
// the pages say so, since "Nous reviewed this exact version" is not true of them. After that they are ordinary
// plugins: Hermes's own list says when one has an update (`PluginUpdateReminder`).
// Proactivity also has its own page, Settings › Proactivity (Beta) (`ProactivityBetaPage`, build 1348), with an
// install button and its switch; this list is where someone browsing for plugins finds it, and it points there.

import Foundation

extension PluginCatalogEntry {
    static let hqRepo = "https://github.com/mrcharlesiv/hermes-hq-plugins"

    /// In the order they are shown.
    static let fromHermesHQ: [PluginCatalogEntry] = [proactivity, gbrain]

    static let proactivity = hq(
        name: ProactivityBeta.pluginName, title: "Proactivity", category: .automation, beta: true, requiresHermes: ">=0.22",
        // [proactivity-080] The truth as of 0.8: what it does, what it reads (the same disclosure every turn-on screen
        // shows) and the five tools the plugin really adds.
        description: """
        Your bot keeps an eye on what you’ve left open (replies you owe, deadlines, trips) and tells you in its chat: \
        a brief check-in each morning, and a heads-up when something can’t wait. It only reads; it never sends, books \
        or changes anything for you. It is off until you turn it on, and nothing is posted in quiet hours.
        """ + " Disclosure — " + ProactivityBeta.disclosure,
        tools: ["proactive_task_deck", "proactive_loop_resolve", "proactive_cli_read", "proactive_radar_alert", "proactive_not_this"],
        addsPage: true, setupNote: "It stays off until you turn it on in Settings › Proactivity (Beta).")

    nonisolated static let gbrainPluginName = "hermes-hq-gbrain"
    // Keep the original dashboard row ID so saved Quick Actions follow the permanent destination.
    nonisolated static let gbrainRowID = "plugin-page." + gbrainPluginName
    nonisolated static let gbrainDisclosure = "The bot can search and read GBrain. Results may be sent to its model. GBrain may use its configured providers for hybrid search and sync. Bot writes and automatic recall are off by default."

    static let gbrain = hq(
        name: gbrainPluginName, title: "GBrain", category: .memory, beta: true, requiresHermes: ">=0.22",
        description: """
        Search your knowledge base, follow links between pages and recall saved facts. \
        This plugin connects HQ to GBrain on the computer running Hermes.
        """ + " Disclosure — " + gbrainDisclosure,
        tools: ["gbrain_query", "gbrain_get_page", "gbrain_recall", "gbrain_remember", "gbrain_put_page"],
        addsPage: true, setupNote: "GBrain must also be installed and initialized on the computer running Hermes. Open GBrain in HQ for setup instructions.")

    private static func hq(name: String, title: String, category: PluginCatalogCategory, beta: Bool, requiresHermes: String,
                           description: String, tools: [String], addsPage: Bool, setupNote: String?) -> PluginCatalogEntry {
        PluginCatalogEntry(
            name: name, description: description, repo: hqRepo, sha: "", subdir: name, tier: hqTier, category: category,
            maintainer: "HQ", version: "", requiresHermes: requiresHermes, platforms: [], providesTools: tools, requiresEnv: [],
            docsURL: URL(string: "\(hqRepo)/tree/main/\(name)#readme"), image: nil, stars: nil, addedAt: nil, updatedAt: nil,
            readmeURL: URL(string: "https://raw.githubusercontent.com/mrcharlesiv/hermes-hq-plugins/main/\(name)/README.md"),
            shownTitle: title, beta: beta, addsPage: addsPage, setupNote: setupNote)
    }

    /// HQ's plugins that answer `query` (all of them for no words), in their own order.
    static func hermesHQ(matching query: String) -> [PluginCatalogEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? fromHermesHQ : fromHermesHQ.filter { $0.score(q) > 0 }
    }

    /// Under a list of them.
    static let hermesHQFooter = "Made by HQ. These are not in the Hermes Marketplace, so Nous has not reviewed them."
}

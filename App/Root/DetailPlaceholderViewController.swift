// [m9/ipad] The right pane with nothing open (docs/spec/3x-ipad.md §6, D8): a quiet placeholder. It never opens a
// chat by itself (opening one marks it read). In Projects the words follow the directory or the open folder.
// Colours are the theme's (HQPalette), so Desktop Look, skins and High Contrast reach it. Its background follows the
// list beside it (grouped for More, the page elsewhere). The pane only suggests choosing an item
// when the list has items. A list posts `listStateChanged` when its empty state changes (the roster loads, the store answers), so the words keep up.

import UIKit

/// UX study #89: a list whose empty state is not its `contentUnavailableConfiguration` (Sessions' list background,
/// Artifacts' state cell) says whether it is empty, and posts `listStateChanged` when that flips.
@MainActor
protocol PaneListEmptiness: AnyObject {
    var paneListIsEmpty: Bool { get }
}

final class DetailPlaceholderViewController: UIViewController {
    private let detail = UILabel()
    private let heading = UILabel()
    private let symbol = UIImageView()
    private let stack = UIStackView()
    /// The list beside it shows an empty (or can't-load) state: only "Nothing Selected" shows.
    private var listIsEmpty = false
    /// The list it last followed: its `listStateChanged` posts re-run `follow(list:)`.
    private weak var followed: UIViewController?

    /// Posted by a list (object: the list) when its `contentUnavailableConfiguration` changes.
    static let listStateChanged = Notification.Name("hq.pane.listStateChanged")

    /// Takes the background of `list` (the screen on show in the left pane) and notes whether it is empty.
    func follow(list: UIViewController?) {
        followed = list
        takeColour(of: list)
        listIsEmpty = (list as? PaneListEmptiness)?.paneListIsEmpty ?? (list?.contentUnavailableConfiguration != nil)
        if DeviceWord.isMac { return followOnMac(list) }
        let words = Self.projectWords(for: list) ?? (title: "Nothing Selected", detail: "Choose an item from the list.")
        HQEmptyState.styleSymbol(symbol, symbol: symbolName)
        heading.text = words.title
        detail.text = words.detail
        detail.isHidden = listIsEmpty
        stack.accessibilityLabel = listIsEmpty ? words.title : words.title + ". " + words.detail
    }

    /// [mac] Stress test 2026-10-28 #7, #67: the words name what the list beside it holds ("No Chat Open, Choose a bot
    /// to open its chat"), not "an item". [mac] Round 2: the pane shows them beside an empty list too: a blank pane
    /// (Jobs, Artifacts) read as broken. Other iPad lists keep their generic prompt.
    /// [mac-audit G] Owner 2026-11-02 (Mac audit #18): beside an empty list the pane says nothing. "No Jobs" with its
    /// New Job… button and "No Job Selected" beside it were two empty states at once (Jobs, Artifacts, Kanban); the
    /// list's own state, with its button, is the one that shows, as Notes leaves the note pane blank beside an empty
    /// folder. The pane keeps the list's background, so the window still reads as one.
    /// Mac polish #4: the Bots list is folded into the sidebar on the Mac, so its own state ("Couldn’t Load Bots" with
    /// Try Again, No Bots Yet, every bot hidden) stood on a list nobody sees, beside a blank pane: the pane shows it.
    private func followOnMac(_ list: UIViewController?) {
        #if targetEnvironment(macCatalyst)
        let mirrorBots = MacSidebar.botsInSidebar
        #else
        let mirrorBots = true
        #endif
        contentUnavailableConfiguration = mirrorBots ? (list as? BotsViewController).flatMap { bots -> (any UIContentConfiguration)? in
            if let state = Self.foldedListState(BackdropState.unwrap(bots.contentUnavailableConfiguration)) { return state }
            // [Mac AAA 2026-11-16] The folded list's offline state; it exists on the Mac only.
            #if targetEnvironment(macCatalyst)
            return bots.macOfflineState
            #else
            return nil
            #endif
        } : nil
        let words = Self.macWords(for: list)
        HQEmptyState.styleSymbol(symbol, symbol: symbolName)
        heading.text = words?.title
        detail.text = words?.detail
        detail.isHidden = false
        stack.isHidden = listIsEmpty || words == nil || contentUnavailableConfiguration != nil
        stack.accessibilityLabel = words.map { $0.title + ". " + $0.detail }
    }

    /// [mac] The folded Bots list's state as the pane shows it. Show Hidden Bots is left out: it opens the list's Hidden
    /// section, and the sidebar never lists hidden bots, so it would only take the words away.
    private static func foldedListState(_ state: (any UIContentConfiguration)?) -> (any UIContentConfiguration)? {
        guard var state = state as? UIContentUnavailableConfiguration else { return state }
        if state.text == BotListEmpty.allHiddenTitle {
            state.button = .plain()
            state.buttonProperties.primaryAction = nil
        }
        return state
    }

    private static func projectWords(for list: UIViewController?) -> (title: String, detail: String)? {
        guard let sessions = list as? SessionsViewController else { return nil }
        if sessions.isProjectDirectory {
            let action = DeviceWord.isMac ? "click" : "tap"
            return ("Choose a project", "Open a project to see its chats, or \(action) + beside it to start one.")
        }
        if sessions.isProjectPage {
            return ("No Chat Open", "Choose a chat or start a new one in this project.")
        }
        return nil
    }

    /// [mac] The pane's title and line for the list on show in the left pane. Mac polish #57: nil, a blank pane, beside
    /// a place that isn't a list to choose from (the Tools: Files, Changes, Terminal, Status & Maintenance, Spawn Tree,
    /// Star Map), where "Choose an item from the list" named a list that isn't there. The pages whose rows open beside
    /// them (Settings, Profiles, Messaging, Webhooks …) keep "Choose an item": a blank pane there read as broken.
    /// [mac-ten] Owner 2026-11-11 ("weird UI issues"): one word for the same state. The pane said "No Chat Open" beside
    /// Sessions, "No Job Selected" beside Jobs, "No Artifact Selected", "No Task Selected" beside Kanban and "No Task
    /// Open" beside Tasks. A click in the list opens the thing here, so every one says "Open".
    static func macWords(for list: UIViewController?) -> (title: String, detail: String)? {
        if let words = projectWords(for: list) { return words }
        return switch list {
        case is BotsViewController: ("No Chat Open", "Choose a bot to open its chat.")
        case is SessionsViewController: ("No Chat Open", "Choose a chat from the list.")
        case is JobsViewController: ("No Job Open", "Choose a job from the list.")
        case let tiles as ArtifactsViewController where tiles.pinnedOnly: ("No Tile Open", "Choose a tile to open it.")
        case is ArtifactsViewController: ("No Artifact Open", "Choose an artifact from the list.")
        case is KanbanViewController: ("No Task Open", "Choose a task to see its details.")
        case is TasksViewController: ("No Task Open", "Choose a task to see its steps.")   // [tasks]
        case is MoreViewController: ("Nothing Open", "Choose a page from the list.")
        // [mac-ui-issues] Owner 2026-11-09 ("really refine the app"): the Tools whose rows open beside them said
        // nothing, so half the window was blank with no hint that anything opens there. They name what does. The
        // Tools that are a page of their own (Terminal, Usage, Spawn Tree, Star Map) take the whole room instead.
        case let files as MoreWorkspaceController where files.navigationController?.viewControllers.first === files:
            files.title == "Changes" ? ("No Change Open", "Choose a changed file to see what changed.")
                                     : ("No File Open", "Choose a file to see it here.")
        case let page? where page.viewIfLoaded?.accessibilityIdentifier == "command-center.page":
            ("Nothing Open", "Recent Logs and the messaging apps open here.")
        case is MarketplaceController: ("Nothing Open", "Choose something in Marketplace to see its details.")
        case let page? where (page.navigationController?.viewControllers ?? [page]).contains(where: isTool): nil
        default: ("Nothing Open", "Choose an item from the list.")
        }
    }

    /// [mac] Mac polish #57: the Tools' pages (and Status & Maintenance's Usage, Kanban's board list), by class or by
    /// the page's identifier. A page pushed from one (Recent Logs) is on a Tool's stack, so it is blank beside it too.
    /// Marketplace and the plugin pages under it are Tools on the Mac now (#33), so they are blank beside them too.
    private static let toolPages: Set<String> = ["command-center.page", "more-usage.page", "spawn-tree.page", "starmap.page"]
    private static func isTool(_ page: UIViewController) -> Bool {
        switch page {
        case is MoreWorkspaceController, is TerminalViewController, is KanbanBoardListController,
             is MarketplaceController, is PluginWebPageController: true
        default: page.viewIfLoaded?.accessibilityIdentifier.map(toolPages.contains) ?? false
        }
    }

    /// The list's colour, or the page's while it has none of its own yet.
    private func takeColour(of list: UIViewController?) {
        var color = list?.viewIfLoaded?.backgroundColor
        #if targetEnvironment(macCatalyst)
        if let drawn = list.flatMap(Self.drawnColour) { color = drawn }
        #endif
        let next = color == nil || color == .clear ? HQPalette.panePage : color
        if view.backgroundColor != next { view.backgroundColor = next }
    }

    #if targetEnvironment(macCatalyst)
    /// [mac] Mac polish #58: the colour a page shows where its view's own isn't it. The Terminal's view is the plain
    /// page (white in the iOS look light) under its grey bar and dark panel; Marketplace's hosting view keeps the
    /// system background (a neutral grey in the dark looks) under its grouped list. Both show the grouped page, as
    /// Files and Changes beside them do.
    private static func drawnColour(of list: UIViewController) -> UIColor? {
        switch list {
        case is TerminalViewController, is MarketplaceController: HQPalette.groupedPage
        default: nil
        }
    }
    #endif

    /// [mac] Mac polish #58: a list often takes its colour as it first loads or shows, after `follow` read it (Files,
    /// Changes, Terminal and Kanban the first time, in the iOS look light: a white pane beside a grey list). Its stack's
    /// layout comes after that, and says so (`MacSidebar.neighbourMayChange`).
    @objc private func listLaidOut() {
        guard let followed else { return }
        takeColour(of: followed)
    }

    @objc private func listChanged(_ note: Notification) {
        guard let list = followed, note.object as? UIViewController === list else { return }
        follow(list: list)
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        if let followed { follow(list: followed) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if view.backgroundColor == nil { view.backgroundColor = HQPalette.panePage }
        navigationItem.largeTitleDisplayMode = .never
        #if targetEnvironment(macCatalyst)
        clearBar()   // [mac-polish-1209] no grey band over the empty pane
        #endif
        NotificationCenter.default.addObserver(self, selector: #selector(listChanged), name: Self.listStateChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshFonts), name: Theme.didChange, object: nil)
        registerForTraitChanges([ThemeGenerationTrait.self, UITraitPreferredContentSizeCategory.self]) { (vc: DetailPlaceholderViewController, _) in
            vc.refreshFonts()
        }
        #if targetEnvironment(macCatalyst)
        NotificationCenter.default.addObserver(self, selector: #selector(listLaidOut), name: MacSidebar.neighbourMayChange, object: nil)
        #endif

        // [design-study step 2] The one empty state's symbol, title, line and gaps (`HQEmptyState`), on every device.
        HQEmptyState.styleSymbol(symbol, symbol: symbolName)
        if heading.text == nil { heading.text = "Nothing Selected" }   // [mac] `follow` may have named it already
        HQEmptyState.styleTitle(heading)
        if detail.text == nil { detail.text = "Choose an item from the list." }
        HQEmptyState.styleText(detail)
        detail.isHidden = listIsEmpty

        [symbol, heading, detail].forEach(stack.addArrangedSubview)
        HQEmptyState.styleStack(stack, symbol: symbol)
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = listIsEmpty ? "Nothing Selected" : "Nothing Selected. Choose an item from the list."
        stack.accessibilityIdentifier = "pane.placeholder"
        view.addSubview(stack)
        // [mac] Stress test 2026-10-28 #67: the title holds the pane's middle, so a dropped or wrapped line under it
        // never moves it between tabs; the iPad centres the whole stack as before.
        // [mac] #9: lifted like the lists' own empty states (`MacInset.emptyLift`).
        let centre = DeviceWord.isMac ? heading.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor, constant: -MacInset.emptyLift)
                                      : stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            centre,
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: dp(24)),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -dp(24)),
        ])
        if DeviceWord.isMac {
            // [Mac AAA 2026-11-17] At 150 % in a laptop window "Nothing Open" stood one syllable a line ("Noth / ing /
            // Ope / n"): centred in the stack, the words took their own width, and a multi-line label's own width can
            // be the narrow one it was first laid out at (the pane collapsed at launch). On the Mac the block takes the
            // room it has, up to the empty states' one measure (`MacInset.emptyMeasure`), and the words wrap in it,
            // centred, at whole words.
            stack.alignment = .fill
            let wide = stack.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -dp(48))
            wide.priority = .defaultHigh
            measure.isActive = true
            wide.isActive = true
            for label in [heading, detail] { label.lineBreakMode = .byWordWrapping }
        }
    }

    /// Match the next choice in Projects. Keep the neutral pane for the other iPad tabs.
    private var symbolName: String {
        if let sessions = followed as? SessionsViewController {
            if sessions.isProjectDirectory { return "folder" }
            if sessions.isProjectPage { return "bubble.left.and.bubble.right" }
        }
        return DeviceWord.isMac ? "bubble.left.and.bubble.right" : "sidebar.right"
    }

    #if targetEnvironment(macCatalyst)
    /// [mac-polish-1209] The pane's bar, made clear: in the Desktop Look the stack's frosted bar drew a blank grey band
    /// across the empty pane's top, closed by a coloured rule, with nothing in it. The empty pane is one plain surface
    /// in both looks now. Set on this page's own item, so a page that takes its place keeps the stack's bar.
    private func clearBar() {
        let clear = UINavigationBarAppearance()
        clear.configureWithTransparentBackground()
        clear.backgroundColor = nil
        clear.backgroundEffect = nil
        clear.shadowColor = .clear
        clear.shadowImage = UIImage()
        let item = navigationItem
        item.standardAppearance = clear
        item.scrollEdgeAppearance = clear
        item.compactAppearance = clear
        item.compactScrollEdgeAppearance = clear
    }
    #endif

    /// [Mac AAA 2026-11-17] The block's widest: the empty states' measure at the current UI Scale.
    private lazy var measure = stack.widthAnchor.constraint(lessThanOrEqualToConstant: MacInset.emptyMeasure)

    @objc private func refreshFonts() {
        HQEmptyState.styleSymbol(symbol, symbol: symbolName)
        HQEmptyState.styleTitle(heading)
        HQEmptyState.styleText(detail)
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard DeviceWord.isMac else { return }
        if measure.constant != MacInset.emptyMeasure { measure.constant = MacInset.emptyMeasure }
        hqPlaceMacEmptyTitle()   // a folded list's state (offline, no bots) level with the lists' own, at the measure
    }
}

// The Kanban tab's data (docs/spec/1x-pages.md §4): the chosen board's snapshot painted from disk, then read; boards,
// bots and the fallback assignee; optimistic writes that undo only the failed task (R21, §4.5); live updates over the
// plugin's `/events` WebSocket while the page shows and the app is active (coalesced into fresh board reads, with a
// backstop poll and automatic fallback to 30 s polling when `/events` is unavailable); plus reads after each write, on
// foreground and on a board switch.

import Foundation
import Observation

nonisolated struct KanbanStoreTiming: Sendable {
    var poll: Duration = .seconds(30)
    /// Gentle backstop poll while `/events` is live (keeps relative ages fresh and catches board-level renames/deletes).
    var pollWhenLive: Duration = .seconds(60)
    /// Coalesce bursts of `/events` frames into one board read.
    var eventCoalesce: Duration = .milliseconds(350)
    /// Keepalive WebSocket ping cadence and pong timeout for half-open detection.
    var pingEvery: Duration = .seconds(25)
    var pingTimeout: Duration = .seconds(10)
    /// Exponential backoff between failed `/events` reconnect attempts.
    var retryBase: Duration = .seconds(1)
    var retryMax: Duration = .seconds(30)
    var boardsStale: TimeInterval = 30
    var profilesStale: TimeInterval = 60
    /// [perf] gateway.ready skips its board read when one landed this recently (the return's own read).
    var boardFresh: TimeInterval = 5
    /// [offline] §6.2: the wait before a failed board read is asked once more.
    var retryDelay: Duration = QueryRetry.delay
    static let standard = KanbanStoreTiming()
}

@MainActor @Observable
final class KanbanStore {
    typealias EventsDialer = @Sendable ([URLQueryItem]) async throws -> any KanbanEventsSocketing

    /// A batch of live events received for a board (empty `taskIds` means a full resync after reconnect/foreground).
    struct LiveBatch: Sendable, Equatable {
        var board: String
        var taskIds: Set<String>
        var kinds: Set<String>
        var cursor: Int?
    }

    let api: KanbanAPI
    let account: GatewayAccount
    let directory: URL?
    let timing: KanbanStoreTiming
    var readOnlyGateway = false

    /// The board the user picked ('' = the server's current board).
    private(set) var slug: String
    private(set) var boards: KanbanBoards?
    /// The shown board's snapshot (optimistic edits applied).
    private(set) var board: KanbanBoard?
    private(set) var boardError: String?
    private(set) var loadingBoard = false
    private(set) var profiles: [KanbanProfile] = []
    /// `default_assignee` ('' when unset: an unassigned Ready task never runs).
    private(set) var fallback = ""
    /// `resolved_default_assignee` (New Task's preselection).
    private(set) var resolvedDefault = "default"
    /// True while the `/events` WebSocket for the current board is open and confirmed alive.
    private(set) var eventsLive = false
    @ObservationIgnored private var lastEvent: ContinuousClock.Instant?
    /// A pong only confirms transport. Lengthen the fallback only after actual delivery.
    var eventsHealthy: Bool {
        eventsLive && lastEvent.map { $0.duration(to: .now) < timing.poll } == true
    }
    /// The chip the user picked, per board (memory only; survives tab switches).
    private var pickedStatus: [String: String] = [:]

    @ObservationIgnored var onChange: (() -> Void)?
    /// A write failed: the gateway's detail (the board puts back only that task).
    @ObservationIgnored var onWriteFailed: ((String) -> Void)?
    /// A write was refused before sending (read-only gateway, a locked status).
    @ObservationIgnored var onNotice: ((String) -> Void)?
    @ObservationIgnored var onWriteSucceeded: (() -> Void)?

    @ObservationIgnored private let dialEvents: EventsDialer?
    @ObservationIgnored private var liveObservers: [UUID: @MainActor (LiveBatch) -> Void] = [:]
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var appActive = true
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var eventsSocket: (any KanbanEventsSocketing)?
    @ObservationIgnored private var eventsGeneration = 0
    @ObservationIgnored private var eventCursor: Int?
    @ObservationIgnored private var boardEventId: Int?
    @ObservationIgnored private var eventFailures = 0
    @ObservationIgnored private var eventsUnsupported = false
    @ObservationIgnored private var pendingBoardsRefresh = false
    @ObservationIgnored private var eventThrottle: ChangeThrottle!
    @ObservationIgnored private var boardGeneration = 0
    @ObservationIgnored private var boardsReadAt: Date?
    @ObservationIgnored private var profilesReadAt: Date?
    /// The last board read that landed (gateway.ready right after a return's read skips its own).
    @ObservationIgnored private var boardReadOKAt: Date?
    @ObservationIgnored private var boardsInFlight = false
    @ObservationIgnored private var profilesInFlight = false
    @ObservationIgnored private var nextToken = 1

    nonisolated static func slugKey(_ account: GatewayAccount) -> String { "pages.kanbanBoard.\(account.id)" }

    init(api: KanbanAPI, account: GatewayAccount, directory: URL?, timing: KanbanStoreTiming = .standard,
         dialEvents: EventsDialer? = nil) {
        self.api = api
        self.account = account
        self.directory = directory
        self.timing = timing
        if let dialEvents {
            self.dialEvents = dialEvents
        } else if let sockets = api.client as? any GatewayKanbanSockets {
            self.dialEvents = { query in try await sockets.kanbanEventsSocket(query: query) }
        } else {
            self.dialEvents = nil
        }
        slug = UserDefaults.standard.string(forKey: Self.slugKey(account)) ?? ""
        eventThrottle = ChangeThrottle(
            gap: { [timing] in timing.eventCoalesce },
            allowed: { [weak self] in
                guard let self else { return false }
                return self.visible && self.appActive && self.writesInFlight == 0
            },
            action: { [weak self] in await self?.runEventRefresh() }
        )
    }

    @discardableResult
    func addLiveObserver(_ handler: @escaping @MainActor (LiveBatch) -> Void) -> UUID {
        let id = UUID()
        liveObservers[id] = handler
        return id
    }

    func removeLiveObserver(_ id: UUID) {
        liveObservers[id] = nil
    }

    func acknowledge(task id: String, board: String) {
        guard board == slug, !id.isEmpty else { return }
        notifyLiveObservers(LiveBatch(board: board, taskIds: [id], kinds: ["ack"], cursor: eventCursor))
    }

    private func resyncDetails() {
        notifyLiveObservers(LiveBatch(board: slug, taskIds: [], kinds: ["resync"], cursor: eventCursor))
    }

    private func notifyLiveObservers(_ batch: LiveBatch) {
        for observer in liveObservers.values { observer(batch) }
    }

    @ObservationIgnored private var prepared = false

    /// The board page is about to draw: paint the boards list and the chosen board from disk (read here, not at
    /// launch: P-NAV-6).
    func prepare() {
        guard !prepared else { return }
        prepared = true
        if boards == nil, let url = boardsURL, let cached = PagesCache.read(PagesCached<KanbanBoards>.self, url) { boards = cached.value }
        if board == nil { paintBoardFromCache() }
    }

    // MARK: Cache

    private var boardsURL: URL? { directory?.appending(path: "kanban-boards.json") }
    private func boardURL(_ slug: String) -> URL? {
        directory?.appending(path: "kanban-board-\(slug.isEmpty ? "_current" : PagesCache.safeName(slug)).json")
    }

    private func paintBoardFromCache() {
        if let url = boardURL(slug), let cached = PagesCache.read(PagesCached<KanbanBoard>.self, url) { board = cached.value }
        else { board = nil }
    }

    // MARK: Derived

    /// The board key a chip pick is remembered under ('' resolves to the server's current slug when known).
    var boardKey: String { slug.isEmpty ? (boards?.current ?? "") : slug }

    var currentMeta: KanbanBoardMeta? { boards?.boards.first { $0.slug == boardKey } }

    var boardTitle: String {
        let meta = currentMeta
        return KanbanModel.boardTitle(slug: meta?.slug ?? boardKey, name: meta?.name)
    }

    func picked(_ status: String?) { pickedStatus[boardKey] = status; onChange?() }
    var pickedChip: String? { pickedStatus[boardKey] }

    /// The board name for a profile ("default" → "Hermes", via `name`), "No One" for none.
    func botName(_ name: String?, display: (String) -> String) -> String {
        guard let name, !name.isEmpty else { return "No One" }
        return display(name)
    }

    // MARK: Visibility, polling and live events

    func setVisible(_ shown: Bool) {
        visible = shown
        if shown {
            prepare()
            startPolling()
            refreshLists(force: false)
            Task { [weak self] in
                guard let self else { return }
                await self.readBoard()
                if self.visible && self.appActive {
                    self.resyncDetails()
                    self.startEventsIfNeeded()
                }
            }
        } else {
            pollTask?.cancel()
            pollTask = nil
            stopEvents()
        }
    }

    func appDidBecomeActive() {
        appActive = true
        guard visible else { return }
        eventFailures = 0
        stopEvents()
        startPolling()
        refreshLists(force: false)
        Task { [weak self] in
            guard let self else { return }
            await self.readBoard()
            if self.visible && self.appActive {
                self.notifyLiveObservers(LiveBatch(board: self.slug, taskIds: [], kinds: ["resync"], cursor: self.eventCursor))
                self.startEventsIfNeeded()
            }
        }
    }

    func appDidEnterBackground() {
        appActive = false
        pollTask?.cancel()
        pollTask = nil
        stopEvents()
    }

    /// [perf] A return reads on becoming active and gateway.ready follows a redial: one board read, not two. The
    /// board is read again unless the return's read already landed (one sent before the network was up failed, or is
    /// still waiting, and this read supersedes it).
    func gatewayReady() {
        eventsUnsupported = false
        eventFailures = 0
        guard visible else { return }
        let needsBoard = boardReadOKAt.map({ Date().timeIntervalSince($0) >= timing.boardFresh }) ?? true
        if needsBoard {
            Task { [weak self] in
                guard let self else { return }
                await self.readBoard()
                if self.visible && self.appActive {
                    self.notifyLiveObservers(LiveBatch(board: self.slug, taskIds: [], kinds: ["resync"], cursor: self.eventCursor))
                    self.restartEventsIfNeeded()
                }
            }
        } else if appActive {
            resyncDetails()
            restartEventsIfNeeded()
        }
        refreshLists(force: false)
    }

    /// A healthy socket can silently stop delivering while pongs keep arriving.
    /// Check at the ordinary fallback cadence, without doing a read on healthy ticks.
    static func waitForPoll(timing: KanbanStoreTiming, healthy: () -> Bool,
                            wait: (Duration) async -> Void = { await PowerPolls.wait($0, floor: .zero) }) async {
        var remaining = healthy() ? timing.pollWhenLive : timing.poll
        while !Task.isCancelled, remaining > .zero, timing.poll > .zero {
            let step = min(remaining, timing.poll)
            await wait(step)
            remaining -= step
            guard !Task.isCancelled, remaining > .zero, healthy() else { return }
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let timing = self?.timing else { return }
                await Self.waitForPoll(timing: timing, healthy: { self?.eventsHealthy == true })
                guard !Task.isCancelled, let self else { return }
                if self.visible && self.appActive { await self.readBoard() }
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        stopEvents()
    }

    // MARK: Live `/events` stream ([kanban-live])

    private func startEventsIfNeeded() {
        guard visible, appActive, dialEvents != nil, !eventsUnsupported, eventsTask == nil else { return }
        eventsGeneration += 1
        let generation = eventsGeneration
        let board = slug
        eventsTask = Task { [weak self] in
            await self?.runEvents(generation: generation, board: board)
        }
    }

    /// Dial right away if `/events` is not currently live (interrupting any backoff wait on reconnect).
    private func restartEventsIfNeeded() {
        guard visible, appActive, dialEvents != nil, !eventsUnsupported else { return }
        if eventsLive { return }
        stopEvents()
        startEventsIfNeeded()
    }

    private func stopEvents() {
        eventsGeneration += 1
        eventsTask?.cancel()
        eventsTask = nil
        eventsSocket?.close()
        eventsSocket = nil
        eventThrottle.cancel()
        pendingBoardsRefresh = false
        setEventsLive(false)
    }

    private func setEventsLive(_ live: Bool) {
        guard live != eventsLive else { return }
        eventsLive = live
        if !live { lastEvent = nil }
        if visible && appActive {
            if live && eventFailures > 0 { resyncDetails() }
            startPolling()
        }
    }

    private func backoffDelay(attempt: Int) -> Duration {
        let factor = 1 << min(max(attempt - 1, 0), 5)
        let scaled = timing.retryBase * factor
        return min(scaled, timing.retryMax)
    }

    private func runEvents(generation: Int, board: String) async {
        defer {
            if generation == eventsGeneration {
                eventsTask = nil
                setEventsLive(false)
            }
        }
        while !Task.isCancelled, generation == eventsGeneration, visible, appActive, !eventsUnsupported, board == slug {
            guard let dial = dialEvents else { return }
            let since = eventCursor
            let query = KanbanEventsWire.query(board: board, since: since)
            var opened: (any KanbanEventsSocketing)?
            var sawFrame = false
            var confirmedAt: ContinuousClock.Instant?
            do {
                let socket = try await dial(query)
                opened = socket
                guard !Task.isCancelled, generation == eventsGeneration, visible, appActive, board == slug else {
                    socket.close()
                    return
                }
                eventsSocket = socket
                let hadPriorFailure = eventFailures > 0
                let pinger = Task { [weak self] in
                    await self?.pingEvents(socket: socket, generation: generation, hadPriorFailure: hadPriorFailure, hadCursor: since != nil) {
                        confirmedAt = .now
                    }
                }
                defer { pinger.cancel() }
                while !Task.isCancelled, generation == eventsGeneration, board == slug {
                    let text = try await socket.receive()
                    guard generation == eventsGeneration, board == slug else { break }
                    guard let frame = KanbanEventsWire.parse(text) else { continue }
                    sawFrame = true
                    if !eventsLive { setEventsLive(true) }
                    eventFailures = 0
                    handleEventsFrame(frame, board: board)
                }
            } catch let failure as GatewayFailure where failure == .connectionChanged {
                opened?.close()
                if eventsSocket === opened { eventsSocket = nil }
                setEventsLive(false)
                return
            } catch {}

            let closeCode = opened?.closeCode
            let refusedStatus = opened?.refusedStatus
            opened?.close()
            if eventsSocket === opened { eventsSocket = nil }
            setEventsLive(false)

            guard !Task.isCancelled, generation == eventsGeneration, visible, appActive, board == slug else { return }

            let ending = KanbanEventsWire.ending(code: closeCode, refused: refusedStatus)
            switch ending {
            case .unsupported:
                eventsUnsupported = true
                AppLog.note("pages", "kanban events socket unsupported (status \(refusedStatus ?? 0)); falling back to polling")
                return
            case .policyViolation:
                AppLog.note("pages", "kanban events socket closed (1008); refreshing boards and backing off")
                Task { [weak self] in await self?.readBoards() }
                eventFailures += 1
                try? await Task.sleep(for: backoffDelay(attempt: eventFailures))
            case .retry:
                // Reset backoff only when the connection carried traffic or stayed healthy long enough to rule out an
                // accept-then-close loop.
                if sawFrame || confirmedAt.map({ $0.duration(to: .now) >= min(timing.retryBase, .seconds(2)) }) == true {
                    eventFailures = 1
                } else {
                    eventFailures += 1
                }
                let delay = backoffDelay(attempt: eventFailures)
                AppLog.trace("pages", "kanban events socket ended (code \(closeCode.map(String.init) ?? "none")), retrying in \(delay)")
                try? await Task.sleep(for: delay)
            }
        }
    }

    private func pingEvents(socket: any KanbanEventsSocketing, generation: Int, hadPriorFailure: Bool, hadCursor: Bool,
                            onConfirmed: @escaping @MainActor () -> Void) async {
        // Initial ping confirms the HTTP 101 upgrade actually succeeded on URLSessionWebSocketTask before marking live.
        if timing.pingTimeout > .zero {
            let ok = await socket.ping(timeout: timing.pingTimeout)
            guard !Task.isCancelled, generation == eventsGeneration, eventsSocket === socket else { return }
            guard ok else {
                socket.close()
                return
            }
            onConfirmed()
            if !eventsLive { setEventsLive(true) }
            if hadPriorFailure && !hadCursor { eventThrottle.mark() }
        }
        guard timing.pingEvery > .zero else { return }
        while !Task.isCancelled, generation == eventsGeneration, eventsSocket === socket {
            await PowerPolls.wait(timing.pingEvery, floor: .zero)
            guard !Task.isCancelled, generation == eventsGeneration, eventsSocket === socket else { return }
            let ok = await socket.ping(timeout: timing.pingTimeout)
            guard !Task.isCancelled, generation == eventsGeneration, eventsSocket === socket else { return }
            if ok {
                eventFailures = 0
            } else {
                AppLog.note("pages", "kanban events socket ping timed out; reconnecting")
                socket.close()
                return
            }
        }
    }

    private func handleEventsFrame(_ frame: KanbanEventsWire.Frame, board: String) {
        if let cursor = frame.cursor {
            let previous = eventCursor
            eventCursor = max(eventCursor ?? cursor, cursor)
            // Missing first, interior or trailing events (including cursor-only frames).
            // Unknown IDs require resyncing open sheets, not fetching every board task.
            if let previous, cursor > previous {
                let received = Set(frame.events.lazy.map(\.id).filter { $0 > previous && $0 <= cursor })
                let span = cursor.subtractingReportingOverflow(previous)
                if span.overflow || span.partialValue != received.count {
                    lastEvent = nil
                    resyncDetails()
                    pendingBoardsRefresh = true
                    eventThrottle.mark()
                    return
                }
            }
        }
        guard !frame.events.isEmpty else { return }
        lastEvent = .now
        let taskIds = Set(frame.events.compactMap(\.taskId))
        let kinds = Set(frame.events.map(\.kind))
        notifyLiveObservers(LiveBatch(board: board, taskIds: taskIds, kinds: kinds, cursor: frame.cursor))

        if let cursor = frame.cursor, let applied = boardEventId, cursor <= applied {
            return
        }
        if frame.events.contains(where: \.changesBoardCounts) {
            pendingBoardsRefresh = true
        }
        eventThrottle.mark()
    }

    private func runEventRefresh() async {
        guard visible, appActive, writesInFlight == 0 else { return }
        let refreshBoards = pendingBoardsRefresh
        pendingBoardsRefresh = false
        if let cur = eventCursor, let applied = boardEventId, cur <= applied, !refreshBoards { return }
        await readBoard()
        if refreshBoards { await readBoards() }
    }

    // MARK: Reads

    /// Board now; boards if > 30 s old; bots and fallback if > 60 s old (`force`: all of them).
    func refreshAll(force: Bool) {
        Task { await readBoard() }
        refreshLists(force: force)
    }

    /// Pull to refresh: every list again, and the board read awaited. The reason when that read failed while a board
    /// is still shown (it stays as saved), else nil.
    func pullToRefresh() async -> String? {
        refreshLists(force: true)
        let failure = await readBoard()
        return board != nil ? failure : nil
    }

    /// Boards if > 30 s old, bots and fallback if > 60 s old; a list already being read is not asked again.
    private func refreshLists(force: Bool) {
        if force || (!boardsInFlight && boardsReadAt.map({ Date().timeIntervalSince($0) > timing.boardsStale }) ?? true) {
            Task { await readBoards() }
        }
        if force || (!profilesInFlight && profilesReadAt.map({ Date().timeIntervalSince($0) > timing.profilesStale }) ?? true) {
            Task { await readProfiles() }
        }
    }

    /// The reason when this read failed; nil when it landed or a newer read superseded it (that read reports its own).
    @discardableResult
    func readBoard() async -> String? {
        boardGeneration += 1
        let generation = boardGeneration, slug = self.slug
        let previousBoardEventId = boardEventId
        loadingBoard = true
        if board == nil { onChange?() }
        let start = ContinuousClock.now
        do {
            // [offline] §6.2: one quick retry, none after a timeout or while the gateway cannot be reached.
            let api = self.api
            let fresh = try await QueryRetry.read(delay: timing.retryDelay) { try await api.board(slug) }
            guard generation == boardGeneration, slug == self.slug else { return nil }
            let changed = board != fresh || boardError != nil || loadingBoard
            board = fresh
            boardReadOKAt = Date()
            boardError = nil
            loadingBoard = false
            if let latest = fresh.latestEventId {
                // REST advanced beyond the socket: the socket can still answer pings while losing events.
                if let cursor = eventCursor, latest > cursor || (previousBoardEventId.map { latest < $0 } ?? false) {
                    lastEvent = nil
                    resyncDetails()
                }
                boardEventId = latest
                if let prev = previousBoardEventId, latest < prev {
                    // The board's event log reset to a lower id: re-baseline cursor.
                    eventCursor = latest
                } else {
                    eventCursor = max(eventCursor ?? latest, latest)
                }
                if let cur = eventCursor, latest >= cur, !pendingBoardsRefresh {
                    eventThrottle.cancel()
                }
            }
            eventThrottle.noteRan()
            if changed {
                if let url = boardURL(slug) { PagesCache.write(PagesCached(at: Date().timeIntervalSince1970 * 1000, value: fresh), to: url) }
                onChange?()
            }
            if let cur = eventCursor, let latest = fresh.latestEventId, latest < cur {
                eventThrottle.mark()
            } else {
                eventThrottle.pump()
            }
            AppLog.trace("pages", "kanban board \(slug.isEmpty ? "(current)" : slug) read in \(AppLog.ms(since: start)) ms: \(fresh.columns.count) columns, \(fresh.allTasks.count) tasks")
            return nil
        } catch {
            guard generation == boardGeneration, slug == self.slug, !(error is CancellationError) else { return nil }
            boardReadOKAt = nil   // gateway.ready reads again: the last word on this board is a failure
            boardError = PagesREST.reason(error)
            loadingBoard = false
            onChange?()
            AppLog.note("pages", "kanban board \(slug.isEmpty ? "(current)" : slug) read failed after \(AppLog.ms(since: start)) ms: \(boardError ?? "")")
            return boardError
        }
    }

    func readBoards() async {
        boardsInFlight = true
        defer { boardsInFlight = false }
        do {
            let fresh = try await api.boards()
            let changed = boards != fresh
            boards = fresh
            boardsReadAt = Date()
            if changed, let url = boardsURL { PagesCache.write(PagesCached(at: Date().timeIntervalSince1970 * 1000, value: fresh), to: url) }
            // A picked board that no longer exists falls back to the current one.
            if !slug.isEmpty, !fresh.boards.contains(where: { $0.slug == slug }) { select(board: "") }
            if changed { onChange?() }
        } catch {}
    }

    func readProfiles() async {
        profilesInFlight = true
        defer { profilesInFlight = false }
        async let people = try? api.profiles()
        async let orchestration = try? api.orchestration()
        if let list = await people { profiles = list; profilesReadAt = Date() }
        if let o = await orchestration { fallback = o.fallback; resolvedDefault = o.resolved }
        onChange?()
    }

    /// A board pick: the server's current board stores ''.
    func select(board next: String) {
        let stored = next == boards?.current ? "" : next
        guard stored != slug else { return }
        AppLog.trace("pages", "kanban board switch \(slug.isEmpty ? "(current)" : slug) -> \(stored.isEmpty ? "(current)" : stored)")
        stopEvents()
        eventCursor = nil
        boardEventId = nil
        eventsUnsupported = false
        eventFailures = 0
        slug = stored
        boardReadOKAt = nil   // an earlier board's read says nothing about this one
        UserDefaults.standard.set(stored, forKey: Self.slugKey(account))
        boardGeneration += 1
        boardError = nil
        paintBoardFromCache()
        onChange?()
        Task { [weak self] in
            guard let self else { return }
            await self.readBoard()
            if self.visible && self.appActive { self.startEventsIfNeeded() }
        }
    }

    // MARK: Writes (optimistic, §4.5)

    private func refused() -> Bool {
        if readOnlyGateway {
            AppLog.note("config", "kanban write refused: gateway is read-only")
            onNotice?(JobsStore.readOnlyNotice)
            return true
        }
        return false
    }

    /// Optimistic writes on their way.
    @ObservationIgnored private var writesInFlight = 0

    /// Cancel the board's in-flight read, apply `edit`, send `write` on the board it started on, then read the board
    /// and the boards list again whatever happens. A failure puts back only this task (R21). `silent`: no success
    /// haptic (archive: its Undo pill is the feedback, §2.6). `failed`: the caller tells the failure itself (an alert
    /// with Try Again, UX study #134) in place of `onWriteFailed`'s short notice.
    @discardableResult
    private func optimistic(_ id: String, action: String, silent: Bool = false, edit: (KanbanBoard, Int) -> KanbanBoard,
                            failed: ((String) -> Void)? = nil,
                            write: @escaping (String) async throws -> Void) async -> Bool {
        let started = slug
        boardGeneration += 1
        nextToken += 1
        let token = nextToken
        let before = board
        let after = before.map { edit($0, token) }
        if let after { board = after; onChange?() }
        let start = ContinuousClock.now
        writesInFlight += 1
        defer {
            // Audit 863 (08c-6): the board is read again once the last of quick writes has landed; a read after the
            // first put the second card back where it was until its own read moved it again.
            writesInFlight -= 1
            if writesInFlight == 0 { Task { await self.readBoard() } }
            Task { await self.readBoards() }
        }
        do {
            try await write(started)
            acknowledge(task: id, board: started)
            AppLog.trace("config", "kanban \(action) \(AppLog.tag(id)) ok in \(AppLog.ms(since: start)) ms")
            if !silent { onWriteSucceeded?() }
            return true
        } catch {
            if let before, let after, let now = board, slug == started {
                board = KanbanModel.restoreTask(now: now, before: before, after: after, id: id)
                onChange?()
            }
            let reason = PagesREST.reason(error)
            AppLog.note("config", "kanban \(action) \(AppLog.tag(id)) failed after \(AppLog.ms(since: start)) ms: \(reason)")
            (failed ?? onWriteFailed)?(reason)
            return false
        }
    }

    func move(_ task: KanbanTask, to: String) async {
        guard task.status != to else { return }
        if KanbanModel.isLocked(to) { onNotice?(KanbanModel.lockedReason(to)); return }
        if refused() { return }
        let api = self.api
        await optimistic(task.id, action: "move to \(to)", edit: { KanbanModel.moveCard($0, task.id, to: to, token: $1) }) { board in
            try await api.patch(task.id, ["status": .string(to)], board: board)
        }
    }

    /// "" unassigns (the gateway's reassign takes an empty profile as none).
    func assign(_ task: KanbanTask, to profile: String) async {
        let next = profile.isEmpty ? nil : profile
        guard task.assignee != next else { return }
        if refused() { return }
        let api = self.api
        await optimistic(task.id, action: "reassign", edit: { KanbanModel.editCard($0, task.id, token: $1) { $0.assignee = next } }) { board in
            try await api.reassign(task.id, profile: profile, board: board)
        }
    }

    /// Archive: removed at once; on success the caller shows the Undo pill. Returns the board it left (for Undo).
    func archive(_ task: KanbanTask) async -> String? {
        if refused() { return nil }
        let api = self.api, started = slug
        let ok = await optimistic(task.id, action: "archive", silent: true, edit: { board, _ in KanbanModel.removeCard(board, task.id) }) { board in
            try await api.patch(task.id, ["status": "archived"], board: board)
        }
        return ok ? started : nil
    }

    /// Undo an archive on the board it left. Returns the gateway's reason when it failed (the caller offers Try Again).
    @discardableResult
    func unarchive(_ task: KanbanTask, to status: String, board: String) async -> String? {
        var failure: String?
        let start = ContinuousClock.now
        do {
            try await api.patch(task.id, ["status": .string(status)], board: board)
            AppLog.trace("config", "kanban unarchive \(AppLog.tag(task.id)) ok in \(AppLog.ms(since: start)) ms")
        } catch {
            failure = PagesREST.reason(error)
            AppLog.note("config", "kanban unarchive \(AppLog.tag(task.id)) failed after \(AppLog.ms(since: start)) ms: \(failure ?? "")")
        }
        await readBoard()
        await readBoards()
        return failure
    }

    /// `failed`: the reason goes to the caller (an alert with Try Again) in place of the board's notice.
    func delete(_ task: KanbanTask, failed: ((String) -> Void)? = nil) async -> Bool {
        if refused() { return false }
        let api = self.api
        return await optimistic(task.id, action: "delete", edit: { board, _ in KanbanModel.removeCard(board, task.id) }, failed: failed) { board in
            try await api.delete(task.id, board: board)
        }
    }

    /// New Task (§4.7). Throws the gateway's reason; returns a warning to show, if any.
    func create(title: String, body: String, assignee: String?, priority: Int, skills: [String], start: String,
                goalMode: Bool) async throws -> String? {
        if readOnlyGateway {
            AppLog.note("config", "kanban create task refused: gateway is read-only")
            throw PagesMessageError(JobsStore.readOnlyNotice)
        }
        var fields: [String: JSONValue] = ["title": .string(title.pgTrim), "priority": .number(Double(priority)),
                                           "triage": .bool(start == "triage"), "goal_mode": .bool(goalMode)]
        let details = body.pgTrim
        if !details.isEmpty { fields["body"] = .string(details) }
        if let assignee, !assignee.isEmpty { fields["assignee"] = .string(assignee) }
        if !skills.isEmpty { fields["skills"] = .array(skills.map { .string($0) }) }
        let started = slug
        let startTime = ContinuousClock.now
        do {
            let created = try await api.create(.object(fields), board: started)
            if let task = created.task, task.status != start {
                _ = try? await api.patch(task.id, ["status": .string(start)], board: started)
            }
            pickedStatus[boardKey] = start
            Task { await readBoard() }
            Task { await readBoards() }
            AppLog.trace("config", "kanban create task \(AppLog.tag(created.task?.id)) ok in \(AppLog.ms(since: startTime)) ms, warning \(created.warning != nil)")
            return created.warning
        } catch {
            AppLog.note("config", "kanban create task failed after \(AppLog.ms(since: startTime)) ms: \(PagesREST.reason(error))")
            throw error
        }
    }

    // MARK: Board writes ([kanban-boards] owner 2026-11-22)

    /// The board slug a write names: '' (the server's current board) resolves to its slug.
    private func resolved(_ slug: String) -> String { slug.isEmpty ? (boards?.current ?? "") : slug }

    /// Renames a board; the list shows the new name at once and is read again whatever happens. Returns the gateway's
    /// reason when it failed (the caller shows it with Try Again).
    func renameBoard(_ slug: String, to name: String) async -> String? {
        let target = resolved(slug), title = name.pgTrim
        guard !target.isEmpty, !title.isEmpty else { return nil }
        if readOnlyGateway {
            AppLog.note("config", "kanban rename board refused: gateway is read-only")
            return JobsStore.readOnlyNotice
        }
        let before = boards
        if var list = boards, let i = list.boards.firstIndex(where: { $0.slug == target }) {
            list.boards[i].name = title
            boards = list
            onChange?()
        }
        let start = ContinuousClock.now, api = self.api
        let outcome = await Result.of { try await api.renameBoard(target, to: title) }
        var failure: String?
        if case .failure(let error) = outcome {
            failure = PagesREST.reason(error)
            boards = before
            onChange?()
            AppLog.note("config", "kanban rename board \(AppLog.tag(target)) failed after \(AppLog.ms(since: start)) ms: \(failure ?? "")")
        } else {
            AppLog.trace("config", "kanban rename board \(AppLog.tag(target)) ok in \(AppLog.ms(since: start)) ms")
        }
        await readBoards()
        return failure
    }

    /// Deletes a board (the gateway archives it, so it can be recovered there). It leaves the list at once; when it was
    /// the board on screen, the page goes to the server's current one. Returns the gateway's reason when it failed.
    func deleteBoard(_ slug: String) async -> String? {
        let target = resolved(slug)
        guard !target.isEmpty else { return nil }
        if target == KanbanModel.defaultBoardSlug { return KanbanModel.defaultBoardKept }
        if readOnlyGateway {
            AppLog.note("config", "kanban delete board refused: gateway is read-only")
            return JobsStore.readOnlyNotice
        }
        let before = boards
        let wasShown = boardKey == target
        if var list = boards {
            list.boards.removeAll { $0.slug == target }
            if list.current == target { list.current = KanbanModel.defaultBoardSlug }
            boards = list
            onChange?()
        }
        let start = ContinuousClock.now, api = self.api
        let outcome = await Result.of { try await api.deleteBoard(target) }
        if case .failure(let error) = outcome {
            let failure = PagesREST.reason(error)
            boards = before
            onChange?()
            AppLog.note("config", "kanban delete board \(AppLog.tag(target)) failed after \(AppLog.ms(since: start)) ms: \(failure)")
            await readBoards()
            return failure
        }
        AppLog.trace("config", "kanban delete board \(AppLog.tag(target)) ok in \(AppLog.ms(since: start)) ms")
        if let url = boardURL(target) { try? FileManager.default.removeItem(at: url) }
        await readBoards()
        if wasShown {
            // The page leaves the gone board for the server's current one (the gateway falls back to default).
            if self.slug.isEmpty {
                stopEvents()
                eventCursor = nil
                boardEventId = nil
                eventsUnsupported = false
                eventFailures = 0
                boardGeneration += 1
                board = nil
                onChange?()
                await readBoard()
                if visible && appActive { startEventsIfNeeded() }
            } else {
                select(board: "")
            }
        }
        return nil
    }

    func reset() {
        stop()
        eventCursor = nil
        boardEventId = nil
        eventsUnsupported = false
        eventFailures = 0
        board = nil
        boards = nil
    }
}

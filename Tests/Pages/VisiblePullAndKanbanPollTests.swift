import Testing
import UIKit
@testable import HermesHQNative

@MainActor struct VisiblePullAndKanbanPollTests {
    @Test(arguments: [true, false])
    func pullWaitsForBothReads(companionLast: Bool) async throws {
        let host = try PullTestHost()
        defer { host.close() }
        let cycle = ListPullCycle(), scroll = host.scroll, control = host.control
        control.beginRefreshing()
        try #require(control.isRefreshing)
        let list = Gate(), companion = Gate()
        defer { list.release(); companion.release() }
        let pull = cycle.refresh(scroll) { await list.read() } companion: { await companion.read() }
        try #require(await waitUntil { list.started && companion.started })
        let first = companionLast ? list : companion
        first.release()
        try #require(await waitUntil { first.finished })
        #expect(control.isRefreshing)
        (companionLast ? companion : list).release()
        await pull.value
        #expect(!control.isRefreshing)
    }

    @Test func cancelledOldPullCannotEndNewGeneration() async throws {
        let host = try PullTestHost()
        defer { host.close() }
        let cycle = ListPullCycle(), scroll = host.scroll, control = host.control
        control.beginRefreshing()
        try #require(control.isRefreshing)
        let old = Gate()
        defer { old.release() }
        let task = cycle.refresh(scroll) {} companion: { await old.read() }
        try #require(await waitUntil { old.started })
        let next = cycle.begin(scroll)
        task.cancel()
        old.release()
        await task.value
        #expect(old.cancelled)
        #expect(control.isRefreshing)
        cycle.finish(next)
        #expect(!control.isRefreshing)
    }

    @MainActor private final class Gate {
        private let stream = AsyncStream<Void>.makeStream()
        var started = false, finished = false, cancelled = false
        func read() async {
            started = true
            for await _ in stream.stream { break }
            cancelled = Task.isCancelled
            finished = true
        }
        func release() { stream.continuation.finish() }
    }

    @Test func silentStreamFallsBackOnFirstOrdinaryTick() async {
        let timing = KanbanStoreTiming(poll: .seconds(3), pollWhenLive: .seconds(8))
        var ticks: [Duration] = []
        await KanbanStore.waitForPoll(timing: timing, healthy: { ticks.isEmpty }) { ticks.append($0) }
        #expect(ticks == [.seconds(3)])
        ticks.removeAll()
        await KanbanStore.waitForPoll(timing: timing, healthy: { true }) { ticks.append($0) }
        #expect(ticks == [.seconds(3), .seconds(3), .seconds(2)])
    }

    @Test func cancelledPollDoesNotSleepAgain() async {
        let task = Task {
            var ticks = 0
            await KanbanStore.waitForPoll(timing: .standard, healthy: { true }) { _ in
                ticks += 1
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return ticks
        }
        #expect(await task.value == 1)
    }
}

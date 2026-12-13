// [quick-actions] Native live widget cards, Mini action tiles, and collapsible Section Headers for Favorites.
// Reuses Hermes HQ's own card grammar (`GoalRing`, `GoalTeamFaces`, `HeadImage`, `GroupAvatar`, `TasksWidgetFrame`,
// `BotList.secondLine`, `KanbanModel`, Swift Charts) with theme-aware colors and Dynamic Type scaling.

import Charts
import SwiftUI
import UIKit

// MARK: - Section Header

struct FavoriteSectionHeaderView: View {
    var title: String
    var collapsed: Bool
    var itemCount: Int
    var editing: Bool

    var body: some View {
        HStack(spacing: dp(8)) {
            // [design-study step 2] The one section header's words (`HQSectionTitle`): mixed case in the Native look,
            // capitals only in the Desktop Look (it forced capitals in every look); a folded section's count after it.
            HQSectionTitle(title.isEmpty ? "Section" : title, count: collapsed && itemCount > 0 ? itemCount : nil)
            Spacer(minLength: 8)
            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                .font(Font.hq(.caption, weight: .semibold))
                .foregroundStyle(Color.hqLabel3)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, dp(4))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - Mini Action Tile (compact 4-across launcher strip)

struct QuickTileMiniFace: View {
    var name: String
    var symbol: String
    var color: UIColor
    var dimmed = false
    var botAvatar: (profile: String, head: JSONValue?)? = nil
    var badge: FavoritesLiveModel.PageBadge? = nil
    var running = false
    var feedback: FavoritesLiveModel.ActionFeedback? = nil

    var body: some View {
        let iconSide = HQFont.scaled(32)
        VStack(spacing: dp(6)) {
            ZStack(alignment: .topTrailing) {
                if let botAvatar {
                    HeadImage(raw: botAvatar.head, profile: botAvatar.profile, size: iconSide)
                        .frame(width: iconSide, height: iconSide)
                } else {
                    QuickTileIcon(symbol: symbol, color: color, side: iconSide)
                }
                if running {
                    ProgressView().controlSize(.mini)
                        .padding(dp(4))
                        .background(Circle().fill(Color(uiColor: HQPalette.card)))
                        .offset(x: dp(6), y: -4)
                } else if let feedback {
                    Image(systemName: feedback.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(Font.hq(.caption2, weight: .bold))
                        .foregroundStyle(feedback.ok ? Color.hqGreen : Color.hqRed)
                        .background(Circle().fill(Color(uiColor: HQPalette.card)))
                        .offset(x: dp(5), y: -4)
                } else if let badge {
                    TileBadgePill(badge: badge)
                        .offset(x: dp(6), y: -4)
                }
            }
            Text(name.isEmpty ? " " : name)
                .font(Font.hq(.caption, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, dp(6))
        .padding(.vertical, dp(8))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .opacity(dimmed ? 0.4 : 1)
    }
}

// MARK: - Shared Card Chrome Helpers

struct TileBadgePill: View {
    var badge: FavoritesLiveModel.PageBadge

    private var fill: Color {
        switch badge.tone {
        case .tint: Color.hqTint
        case .orange: Color.hqOrange
        case .red: Color.hqRed
        case .spinner: Color.hqFill3
        }
    }

    var body: some View {
        if badge.tone == .spinner {
            ProgressView().controlSize(.mini)
                .padding(dp(4))
                .background(Circle().fill(Color.hqFill3))
        } else if let text = badge.text, !text.isEmpty {
            Text(text)
                .font(Font.hq(.caption2, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, dp(6))
                .padding(.vertical, dp(2))
                .background(Capsule().fill(fill))
                .accessibilityHidden(true)
        } else {
            Circle().fill(fill).frame(width: dp(8), height: dp(8))
                .accessibilityHidden(true)
        }
    }
}

private struct LiveCardHeader<Trailing: View>: View {
    var symbol: String
    var tint: Color
    var title: String
    var detail: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: dp(8)) {
            Image(systemName: symbol)
                .font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(title)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            trailing()
        }
    }
}

private extension LiveCardHeader where Trailing == EmptyView {
    init(symbol: String, tint: Color, title: String, detail: String? = nil) {
        self.init(symbol: symbol, tint: tint, title: title, detail: detail, trailing: { EmptyView() })
    }
}

// MARK: - 1. Live Tasks Card

struct FavoriteTasksCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var dimmed: Bool
    var siblingNeedsYouSize: QuickTileSize? = nil
    var onOpenTask: (String) -> Void
    var onAddTask: () -> Void

    private var viewKey: String { tile.taskView?.nilIfEmpty ?? "today" }

    /// Packs as many task rows as cleanly fit inside the card's vertical budget, accounting for 1-line vs 2-line (note)
    /// rows and the optional "+N more" footer so 1-line lists fill the card while 2-line lists never overflow.
    static func visibleRowCount(hasNotes: [Bool], total: Int, size: QuickTileSize) -> Int {
        guard !hasNotes.isEmpty else { return 0 }
        switch size {
        case .mini: return 1
        case .small: return min(hasNotes.count, 2)
        case .wide, .banner, .tallCard, .large, .extraLarge:
            let budget = size.rowSpan > 1 ? 300 : 158
            var best = 1
            var used = 0
            for (index, hasNote) in hasNotes.enumerated() {
                let rowH = hasNote ? 34 : 22
                used += (index == 0 ? 0 : 6) + rowH
                let count = index + 1
                let footerH = total > count ? 24 : 0
                if used + footerH <= budget {
                    best = count
                } else {
                    break
                }
            }
            return best
        }
    }

    var body: some View {
        let _ = Theme.touch()
        let snapshot = model.tasksFrame(viewKey: viewKey)
        let title = tile.name.isEmpty ? (snapshot?.name ?? "Today") : tile.name
        let tint = Color(uiColor: QuickTileLook.color(tile.tint))
        let symbol = snapshot.map { TasksNavigationLayout.symbol(for: $0.view, sections: TasksHub.current?.sections ?? []) } ?? "checklist"
        let excludedTaskIds: Set<String> = {
            guard let nySize = siblingNeedsYouSize else { return [] }
            let attention = model.attentionItems(hasTodayTasksCard: viewKey == "today")
            let nyLimit = FavoriteNeedsYouCard.visibleLimit(for: attention.count, size: nySize)
            return Set(attention.prefix(nyLimit).compactMap { item -> String? in
                if case .taskWaiting(let taskId) = item.kind { return taskId }
                return nil
            })
        }()

        VStack(alignment: .leading, spacing: dp(8)) {
            LiveCardHeader(symbol: symbol, tint: tint, title: title) {
                if let frame = snapshot?.frame {
                    HStack(spacing: dp(6)) {
                        if !model.isGatewayOnline {
                            Text("Cached")
                                .font(Font.hq(.caption2, weight: .medium))
                                .foregroundStyle(Color.hqLabel2)
                                .padding(.horizontal, dp(6))
                                .padding(.vertical, dp(2))
                                .background(Capsule().fill(Color.hqFill3))
                        }
                        if frame.total > 0 {
                            Text("\(frame.total)")
                                .font(Font.hq(.caption, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(frame.waiting > 0 ? Color.hqOrange : Color.hqLabel2)
                                .padding(.horizontal, dp(8))
                                .padding(.vertical, dp(2))
                                .background(Capsule().fill(frame.waiting > 0 ? Color.hqOrange.opacity(0.12) : Color.hqFill3))
                        }
                        if size != .small {
                            Button { onAddTask() } label: {
                                Image(systemName: "plus.circle.fill")
                                    .font(Font.hq(.body))
                                    .foregroundStyle(Color.hqTint)
                                    .contentShape(Rectangle().inset(by: -6))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Add Task")
                        }
                    }
                }
            }

            if let frame = snapshot?.frame {
                let allRows = frame.sections.flatMap(\.rows)
                let preferred = excludedTaskIds.isEmpty ? allRows : allRows.filter { !excludedTaskIds.contains($0.id) }
                let rows = preferred.isEmpty ? allRows : preferred
                if rows.isEmpty {
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: dp(4)) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(Font.hq(.title3))
                            .foregroundStyle(Color.hqGreen)
                            .accessibilityHidden(true)
                        Text(frame.empty)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                } else if size == .small {
                    let headline = TasksWidgetLayout.headline(frame, view: title)
                    HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                        Text("\(headline.number)")
                            .font(Font.hq(.title2, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(headline.waiting ? Color.hqOrange : Color.hqLabel)
                        Text(headline.waiting ? "waiting" : "open")
                            .font(Font.hq(.caption))
                            .foregroundStyle(headline.waiting ? Color.hqOrange : Color.hqLabel2)
                    }
                    let limit = Self.visibleRowCount(
                        hasNotes: rows.map { !($0.note ?? "").isEmpty },
                        total: frame.total,
                        size: size
                    )
                    VStack(alignment: .leading, spacing: dp(6)) {
                        ForEach(Array(rows.prefix(limit))) { row in
                            taskRow(row, compact: true)
                        }
                    }
                    Spacer(minLength: 0)
                } else {
                    let limit = Self.visibleRowCount(
                        hasNotes: rows.map { !($0.note ?? "").isEmpty },
                        total: frame.total,
                        size: size
                    )
                    VStack(alignment: .leading, spacing: dp(6)) {
                        ForEach(Array(rows.prefix(limit))) { row in
                            taskRow(row, compact: false)
                        }
                    }
                    let overflow = max(0, frame.total - min(rows.count, limit))
                    if overflow > 0 {
                        Text("+\(overflow) more")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                            .padding(.top, dp(2))
                    }
                    Spacer(minLength: 0)
                }
            } else {
                Spacer(minLength: 0)
                Text("Open Tasks to connect your list.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(dimmed ? 0.4 : 1)
    }

    @ViewBuilder
    private func taskRow(_ row: TasksWidgetRow, compact: Bool) -> some View {
        HStack(alignment: .center, spacing: dp(8)) {
            Button { model.toggleTaskDone(row.id) } label: {
                Image(systemName: row.done ? "checkmark.circle.fill" : "circle")
                    .font(Font.hq(compact ? .footnote : .callout))
                    .foregroundStyle(row.done ? Color.hqTint : (row.late ? Color.hqRed : Color.hqLabel3))
                    .frame(width: compact ? nil : HQFont.scaled(22), height: compact ? nil : HQFont.scaled(22))
                    .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mark \(row.title) Done")

            Button { onOpenTask(row.id) } label: {
                HStack(spacing: dp(6)) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title)
                            .font(Font.hq(compact ? .caption : .footnote, weight: .semibold))
                            .foregroundStyle(row.done ? Color.hqLabel2 : Color.hqLabel)
                            .strikethrough(row.done, color: Color.hqLabel3)
                            .lineLimit(1)
                        if !compact, let note = row.note, !note.isEmpty {
                            Text(note)
                                .font(Font.hq(.caption2))
                                .foregroundStyle(row.tone == "needsYou" ? Color.hqOrange : Color.hqLabel2)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 2)
                    if !compact, let when = row.when, !when.isEmpty {
                        Text(when)
                            .font(Font.hq(.caption2))
                            .foregroundStyle(row.late ? Color.hqRed : Color.hqLabel2)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 2. Live Goal Card

struct FavoriteGoalCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var dimmed: Bool

    var body: some View {
        let _ = Theme.touch()
        let goal = model.goalModel(tile.goalId)
        VStack(alignment: .leading, spacing: dp(10)) {
            if let goal {
                HStack(alignment: .center, spacing: dp(10)) {
                    GoalRing(fraction: goal.fraction, color: goal.color, size: HQFont.scaled(size == .small ? 32 : 38), quiet: goal.greyRing)
                    VStack(alignment: .leading, spacing: dp(2)) {
                        Text(tile.name.isEmpty ? goal.title : tile.name)
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(goal.quiet ? Color.hqLabel2 : Color.hqLabel)
                            .lineLimit(size == .small ? 2 : 1)
                        HStack(spacing: dp(4)) {
                            Text(goal.line)
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel2)
                                .lineLimit(1)
                            if let pace = goal.pace {
                                Text("· \(pace.words)")
                                    .font(Font.hq(.caption, weight: .medium))
                                    .foregroundStyle(pace.tone.ink)
                                    .lineLimit(1)
                            }
                        }
                        if let stall = goal.stall, size != .small {
                            Text(stall)
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqOrange)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if size != .small, !goal.team.isEmpty {
                        GoalTeamFaces(team: goal.team, look: goal.look, waits: goal.waits, size: HQFont.scaled(22))
                    }
                }

                Spacer(minLength: 0)

                if let next = goal.next {
                    Divider().overlay(Color.hqStroke)
                    HStack(spacing: dp(8)) {
                        Button { model.toggleTaskDone(next.id) } label: {
                            Image(systemName: goal.ticking ? "checkmark.circle.fill" : "circle")
                                .font(Font.hq(.callout))
                                .foregroundStyle(goal.ticking ? Color.hqTint : Color.hqLabel3)
                                .contentShape(Rectangle().inset(by: -8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Mark \(next.title) Done")
                        Text(next.title)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(goal.ticking ? Color.hqLabel2 : Color.hqLabel)
                            .strikethrough(goal.ticking, color: Color.hqLabel3)
                            .lineLimit(size == .small ? 2 : 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if goal.planWaits {
                    Divider().overlay(Color.hqStroke)
                    Label(GoalShelfNext.planWords, systemImage: "list.bullet.rectangle")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqOrange)
                        .lineLimit(1)
                }
            } else {
                LiveCardHeader(symbol: "target", tint: Color.hqGreen, title: tile.name.isEmpty ? "Goal" : tile.name)
                Spacer(minLength: 0)
                Text("Choose an active goal in Edit.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(dimmed ? 0.4 : 1)
    }
}

// MARK: - 3. Dynamic "Needs You / Active Now" Card

struct FavoriteNeedsYouCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var hasTodayTasksCard: Bool = false
    var onSelect: (FavoritesLiveModel.AttentionItem) -> Void
    var onRetryJob: ((String, String) -> Void)? = nil

    static func visibleLimit(for total: Int, size: QuickTileSize) -> Int {
        switch size {
        case .small: 2
        case .wide, .banner: total == 4 ? 4 : 3
        case .tallCard: 6
        case .large, .extraLarge: 7
        case .mini: 1
        }
    }

    var body: some View {
        let _ = Theme.touch()
        let items = model.attentionItems(hasTodayTasksCard: hasTodayTasksCard)
        let shownLimit = Self.visibleLimit(for: items.count, size: size)
        let urgentCount = items.count(where: \.urgent)
        let title = tile.name.isEmpty ? "Needs You" : tile.name

        VStack(alignment: .leading, spacing: dp(8)) {
            LiveCardHeader(
                symbol: urgentCount > 0 ? "bell.badge.fill" : "checkmark.seal.fill",
                tint: urgentCount > 0 ? Color.hqOrange : Color.hqGreen,
                title: title
            ) {
                if !items.isEmpty {
                    Text("\(items.count)")
                        .font(Font.hq(.caption, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(urgentCount > 0 ? Color.hqOrange : Color.hqLabel2)
                        .padding(.horizontal, dp(8))
                        .padding(.vertical, dp(2))
                        .background(Capsule().fill(urgentCount > 0 ? Color.hqOrange.opacity(0.12) : Color.hqFill3))
                } else if let subs = model.activeSubagents, subs > 0 {
                    Text("\(subs) active")
                        .font(Font.hq(.caption2, weight: .semibold))
                        .foregroundStyle(Color.hqTintText)
                }
            }

            if items.isEmpty {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text("All Caught Up")
                        .font(Font.hq(.headline))
                        .foregroundStyle(Color.hqLabel)
                    Text("Approvals, waiting tasks, failed jobs, and active bots appear here.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: dp(6)) {
                    ForEach(Array(items.prefix(shownLimit))) { item in
                        HStack(spacing: dp(8)) {
                            if case .taskWaiting(let taskId) = item.kind {
                                Button { model.toggleTaskDone(taskId) } label: {
                                    Image(systemName: model.tickingTasks.contains(taskId) ? "checkmark.circle.fill" : "circle")
                                        .font(Font.hq(.callout))
                                        .foregroundStyle(model.tickingTasks.contains(taskId) ? Color.hqTint : Color.hqLabel3)
                                        .frame(width: HQFont.scaled(22), height: HQFont.scaled(22))
                                        .contentShape(Rectangle().inset(by: -6))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Mark \(item.title) Done")
                            } else if let profile = item.profile {
                                HeadImage(raw: item.head, profile: profile, size: HQFont.scaled(22))
                                    .frame(width: HQFont.scaled(22), height: HQFont.scaled(22))
                            } else {
                                Image(systemName: item.symbol)
                                    .font(Font.hq(.footnote, weight: .semibold))
                                    .foregroundStyle(item.urgent ? Color.hqRed : Color.hqTint)
                                    .frame(width: HQFont.scaled(22), height: HQFont.scaled(22))
                            }
                            Button { onSelect(item) } label: {
                                HStack(spacing: dp(4)) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title)
                                            .font(Font.hq(.footnote, weight: .semibold))
                                            .foregroundStyle(Color.hqLabel)
                                            .lineLimit(1)
                                        Text(item.detail)
                                            .font(Font.hq(.caption2))
                                            .foregroundStyle(detailColor(for: item))
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 2)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if case .jobAttention(let key) = item.kind, let onRetryJob, size != .small {
                                Button { onRetryJob(key, item.title) } label: {
                                    Text("Retry")
                                        .font(Font.hq(.caption2, weight: .semibold))
                                        .foregroundStyle(Color.hqTintText)
                                        .padding(.horizontal, dp(8))
                                        .padding(.vertical, dp(4))
                                        .background(Capsule().fill(Color.hqFill3))
                                }
                                .buttonStyle(.plain)
                            } else {
                                Image(systemName: "chevron.right")
                                    .font(Font.hq(.caption2, weight: .semibold))
                                    .foregroundStyle(Color.hqLabel3)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
                if items.count > shownLimit {
                    Text("+\(items.count - shownLimit) more")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .padding(.top, dp(2))
                }
                Spacer(minLength: 0)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func detailColor(for item: FavoritesLiveModel.AttentionItem) -> Color {
        switch item.kind {
        case .jobAttention: Color.hqRed
        case .botInput, .botAttention: Color.hqOrange
        case .taskWaiting: item.urgent ? Color.hqOrange : Color.hqLabel2
        case .botWorking: Color.hqTintText
        }
    }
}

// MARK: - 4. Live Bot Card (with Avatar, Live Status & Quick Actions)

struct FavoriteBotCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var dimmed: Bool
    var onMemo: () -> Void
    var onTalk: () -> Void
    var onNewChat: () -> Void

    var body: some View {
        let _ = Theme.touch()
        let bot = model.bot(tile.bot)
        let name = tile.name.isEmpty ? (bot?.name ?? tile.botName ?? "Bot") : tile.name
        let fallbackTone: BotList.Tone = .secondary
        let line = bot.map(BotList.secondLine) ?? (text: dimmed ? "Not on this gateway" : "Tap to open chat", tone: fallbackTone)
        let lineColor: Color = switch line.tone {
        case .attention: Color.hqOrange
        case .tint: Color.hqTintText
        case .secondary: Color.hqLabel2
        }
        let faceSize = HQFont.scaled(size == .small ? 42 : 46)

        VStack(alignment: .leading, spacing: dp(10)) {
            HStack(alignment: .top, spacing: dp(10)) {
                ZStack(alignment: .topTrailing) {
                    HeadImage(raw: bot?.head, profile: bot?.id ?? tile.bot ?? "default", size: faceSize)
                        .frame(width: faceSize, height: faceSize)
                    if bot?.needsInput != nil || bot?.attention != nil {
                        Circle().fill(Color.hqOrange).frame(width: dp(11), height: dp(11))
                            .overlay(Circle().stroke(Color(uiColor: HQPalette.card), lineWidth: dp(2)))
                    } else if bot?.unread == true {
                        Circle().fill(Color.hqTint).frame(width: dp(10), height: dp(10))
                            .overlay(Circle().stroke(Color(uiColor: HQPalette.card), lineWidth: dp(2)))
                    }
                }
                VStack(alignment: .leading, spacing: dp(4)) {
                    HStack(spacing: dp(6)) {
                        Text(name)
                            .font(Font.hq(.headline))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(1)
                        if bot?.isWorking == true {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    Text(line.text)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(lineColor)
                        .lineLimit(size == .small ? 3 : 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 0)

            if size != .small && !dimmed {
                HStack(spacing: dp(8)) {
                    quickPill("Memo", symbol: "mic.fill", tint: Color.hqRed, action: onMemo)
                    quickPill("Talk", symbol: "waveform", tint: Color.hqGreen, action: onTalk)
                    quickPill("New", symbol: "square.and.pencil", tint: Color.hqTint, action: onNewChat)
                }
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(dimmed ? 0.4 : 1)
    }

    private func quickPill(_ title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: dp(4)) {
                Image(systemName: symbol)
                    .font(Font.hq(.caption2, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(Font.hq(.caption, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
            }
            .padding(.horizontal, dp(10))
            .padding(.vertical, dp(6))
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: dp(10), style: .continuous).fill(Color.hqFill3))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 5. Live Group Chat Card

struct FavoriteGroupChatCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var dimmed: Bool

    var body: some View {
        let _ = Theme.touch()
        let room = model.room(tile.roomKey)
        let title = tile.name.isEmpty ? (room?.name ?? tile.roomName ?? "Group Chat") : tile.name
        let faceSize = HQFont.scaled(size == .small ? 40 : 44)

        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(alignment: .top, spacing: dp(10)) {
                ZStack(alignment: .topTrailing) {
                    GroupAvatar(image: room?.image, faces: room?.faces ?? [], size: faceSize)
                    if room?.unread == true {
                        Circle().fill(Color.hqTint).frame(width: dp(10), height: dp(10))
                            .overlay(Circle().stroke(Color(uiColor: HQPalette.card), lineWidth: dp(2)))
                    }
                }
                VStack(alignment: .leading, spacing: dp(2)) {
                    HStack(spacing: dp(6)) {
                        Text(title)
                            .font(Font.hq(.headline))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(size == .small ? 2 : 1)
                        if room?.running == true { ProgressView().controlSize(.mini) }
                    }
                    if let room {
                        Text("\(room.memberCount) \(room.memberCount == 1 ? "bot" : "bots")")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        Text("Group Chat")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
            if let line = room?.line, !line.isEmpty {
                Text(line)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(size == .small ? 2 : 3)
            } else {
                Text("Tap to open group chat")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(dimmed ? 0.4 : 1)
    }
}

// MARK: - 6. Pinned Chat Session Card

struct FavoriteChatSessionCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var dimmed: Bool

    var body: some View {
        let _ = Theme.touch()
        let session = model.session(id: tile.sessionId, profile: tile.bot)
        let bot = model.bot(session?.profile ?? tile.bot)
        let title = tile.name.isEmpty ? (session?.title ?? tile.sessionTitle ?? "Chat") : tile.name
        let botLabel = bot?.name ?? tile.botName ?? "Hermes"
        let snippet: String = {
            if let input = session?.inputDetail, !input.isEmpty { return input }
            if let step = session?.step, !step.isEmpty { return LiveSteps.line(step) }
            if let preview = session?.preview, !preview.isEmpty { return preview }
            if let meta = session?.metadata, !meta.isEmpty { return meta }
            return "Chat with \(botLabel)"
        }()

        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(spacing: dp(8)) {
                HeadImage(raw: bot?.head, profile: bot?.id ?? tile.bot ?? "default", size: HQFont.scaled(28))
                    .frame(width: HQFont.scaled(28), height: HQFont.scaled(28))
                VStack(alignment: .leading, spacing: 1) {
                    Text(botLabel)
                        .font(Font.hq(.caption, weight: .semibold))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                    if let branch = session?.branch, !branch.isEmpty {
                        Text(branch)
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqLabel3)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if session?.isRunning == true {
                    ProgressView().controlSize(.mini)
                } else if session?.unread == true {
                    Circle().fill(Color.hqTint).frame(width: dp(9), height: dp(9))
                }
            }
            Text(title)
                .font(Font.hq(.headline))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(2)
            Spacer(minLength: 0)
            Text(snippet)
                .font(Font.hq(.footnote))
                .foregroundStyle(session?.inputDetail != nil ? Color.hqOrange : Color.hqLabel2)
                .lineLimit(size == .small ? 2 : 3)
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(dimmed ? 0.4 : 1)
    }
}

// MARK: - 7. Live Job Status / Upcoming Jobs Card

struct FavoriteJobCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var dimmed: Bool
    var onRunNow: (String, String) -> Void

    var body: some View {
        let _ = Theme.touch()
        if let jobKey = tile.job, !jobKey.isEmpty {
            singleJobBody(jobKey: jobKey)
        } else {
            upcomingBody
        }
    }

    private func singleJobBody(jobKey: String) -> some View {
        let info = model.job(jobKey)
        let title = tile.name.isEmpty ? (info?.title ?? tile.jobName ?? "Job") : tile.name
        let running = info?.running ?? model.runningTiles.contains(tile.id)
        let failed = info?.attention.failed ?? false
        let dismissed = info?.attention.dismissed ?? false
        let paused = info.map { JobActions.isPaused($0.job) } ?? false
        let dotColor: Color = running ? Color.hqTint : failed ? Color.hqRed : paused || dismissed ? Color.hqLabel3 : Color.hqGreen
        let statusText: String = {
            if running { return "Running…" }
            if failed { return "Last run failed" }
            if paused { return "Paused" }
            if dismissed { return info?.attention.overdue == nil ? "Scheduled" : "Overdue" }
            if let job = info?.job, let note = JobWords.lastRunNote(job) { return note }
            return "Scheduled"
        }()
        let scheduleLine = info.map { JobWords.rowSubtitle($0.job, running: running) } ?? "Open Jobs to sync"

        return VStack(alignment: .leading, spacing: dp(8)) {
            LiveCardHeader(symbol: "bolt.fill", tint: Color.hqOrange, title: title) {
                if running {
                    ProgressView().controlSize(.mini)
                } else {
                    Circle().fill(dotColor).frame(width: dp(9), height: dp(9))
                }
            }
            let compactLines = (size.isWideSpan && size.rowSpan == 1) ? 1 : 2
            Text(statusText)
                .font(Font.hq(.footnote, weight: .medium))
                .foregroundStyle(failed ? Color.hqRed : Color.hqLabel)
                .lineLimit(compactLines)
            Text(scheduleLine)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(compactLines)
            Spacer(minLength: 0)
            if !dimmed {
                Button { onRunNow(jobKey, title) } label: {
                    Label(running ? "Running…" : "Run Now", systemImage: "play.fill")
                        .font(Font.hq(.caption, weight: .semibold))
                        .foregroundStyle(Color.hqTintText)
                        .padding(.horizontal, dp(10))
                        .padding(.vertical, dp(6))
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: dp(10), style: .continuous).fill(Color.hqFill3))
                }
                .buttonStyle(.plain)
                .disabled(running)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(dimmed ? 0.4 : 1)
    }

    private var upcomingBody: some View {
        let limit = size == .small ? 2 : (size.rowSpan > 1 ? 6 : 4)
        let items = model.upcomingJobs(limit: limit)
        let title = tile.name.isEmpty ? "Upcoming Jobs" : tile.name

        return VStack(alignment: .leading, spacing: dp(8)) {
            LiveCardHeader(symbol: "calendar.badge.clock", tint: Color.hqOrange, title: title) {
                let running = items.count(where: \.running)
                if running > 0 {
                    ProgressView().controlSize(.mini)
                }
            }
            if items.isEmpty {
                Spacer(minLength: 0)
                Text("No scheduled jobs yet.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: dp(6)) {
                    ForEach(items, id: \.job.key) { entry in
                        let dot: Color = entry.running ? Color.hqTint : entry.failed ? Color.hqRed : entry.overdue ? Color.hqOrange : Color.hqGreen
                        let schedule = JobWords.rowSubtitle(entry.job, running: false)
                        let subtitle: String = {
                            if entry.running { return "Running…" }
                            if let reason = entry.reason { return "\(reason) · \(schedule)" }
                            return schedule
                        }()
                        HStack(spacing: dp(8)) {
                            Circle()
                                .fill(dot)
                                .frame(width: dp(7), height: dp(7))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.title)
                                    .font(Font.hq(.footnote, weight: .semibold))
                                    .foregroundStyle(Color.hqLabel)
                                    .lineLimit(1)
                                Text(subtitle)
                                    .font(Font.hq(.caption2))
                                    .foregroundStyle(entry.failed ? Color.hqRed : entry.overdue ? Color.hqOrange : Color.hqLabel2)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            if (entry.failed || entry.overdue) && !entry.running && size != .small && !dimmed {
                                Button { onRunNow(entry.job.key, entry.title) } label: {
                                    Text("Retry")
                                        .font(Font.hq(.caption2, weight: .semibold))
                                        .foregroundStyle(Color.hqTintText)
                                        .padding(.horizontal, dp(8))
                                        .padding(.vertical, dp(4))
                                        .background(Capsule().fill(Color.hqFill3))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(dimmed ? 0.4 : 1)
    }
}

// MARK: - 8. Live Kanban Board / Column Card

struct FavoriteKanbanCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var dimmed: Bool

    var body: some View {
        let _ = Theme.touch()
        let snap = model.kanbanSnapshot(boardSlug: tile.boardSlug, columnStatus: tile.columnStatus)
        let title = tile.name.isEmpty ? (snap?.title ?? tile.boardName ?? "Kanban") : tile.name
        let maxCards = size == .small ? 2 : (size.rowSpan > 1 ? 6 : 3)

        VStack(alignment: .leading, spacing: dp(8)) {
            LiveCardHeader(
                symbol: "rectangle.split.3x1.fill",
                tint: Color.hqOrange,
                title: title,
                detail: tile.columnStatus.map(KanbanModel.label)
            )

            if let snap {
                if size != .small, tile.columnStatus == nil {
                    HStack(spacing: dp(6)) {
                        ForEach(["blocked", "running", "review", "ready"], id: \.self) { col in
                            let count = snap.counts[col] ?? 0
                            if count > 0 {
                                Text("\(KanbanModel.label(col)) \(count)")
                                    .font(Font.hq(.caption2, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(col == "blocked" ? Color.hqOrange : Color.hqLabel2)
                                    .padding(.horizontal, dp(8))
                                    .padding(.vertical, dp(2))
                                    .background(Capsule().fill(Color.hqFill3))
                            }
                        }
                    }
                }
                if snap.tasks.isEmpty {
                    Spacer(minLength: 0)
                    Text("No active cards.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                    Spacer(minLength: 0)
                } else {
                    VStack(alignment: .leading, spacing: dp(6)) {
                        ForEach(Array(snap.tasks.prefix(maxCards))) { task in
                            HStack(spacing: dp(6)) {
                                Circle()
                                    .fill(task.status == "blocked" ? Color.hqOrange : task.status == "running" ? Color.hqTint : Color.hqLabel3)
                                    .frame(width: dp(6), height: dp(6))
                                Text(task.title)
                                    .font(Font.hq(.footnote))
                                    .foregroundStyle(Color.hqLabel)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                if size != .small {
                                    Text(KanbanModel.label(task.status))
                                        .font(Font.hq(.caption2))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            } else {
                Spacer(minLength: 0)
                Text("Open Kanban to load your board.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(dimmed ? 0.4 : 1)
    }
}

// MARK: - 9. Live Gateway Status & Maintenance Glance Card

struct FavoriteGatewayStatusCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize

    var body: some View {
        let _ = Theme.touch()
        let status = model.gatewayStatus
        let online = model.isGatewayOnline
        let up = (status?.gatewayRunning ?? online) && online
        let downCount = status?.platforms.count(where: \.isDown) ?? 0
        let degraded = up && downCount > 0
        let statusDot: Color = !up ? Color.hqRed : degraded ? Color.hqOrange : Color.hqGreen
        let title = tile.name.isEmpty ? "Gateway" : tile.name

        VStack(alignment: .leading, spacing: dp(8)) {
            LiveCardHeader(symbol: "gauge.with.dots.needle.67percent", tint: statusDot, title: title) {
                HStack(spacing: dp(6)) {
                    if degraded && size != .small {
                        Text("\(downCount) down")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .foregroundStyle(Color.hqOrange)
                    } else if !online && status != nil {
                        Text("Offline")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .foregroundStyle(Color.hqRed)
                    }
                    Circle().fill(statusDot).frame(width: dp(9), height: dp(9))
                }
            }

            if let status {
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    Text(degraded ? "Degraded" : status.gatewayWords)
                        .font(Font.hq(.title3, weight: .semibold))
                        .foregroundStyle(degraded ? Color.hqOrange : Color.hqLabel)
                        .lineLimit(1)
                    if size != .small {
                        Text(status.versionWords)
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(1)
                    }
                }

                HStack(spacing: dp(12)) {
                    statChip(label: "Active", value: status.sessionsWords)
                    if let subs = model.activeSubagents {
                        statChip(label: "Helpers", value: "\(subs)")
                    }
                }

                Spacer(minLength: 0)

                if !status.platforms.isEmpty {
                    HStack(spacing: dp(6)) {
                        ForEach(Array(status.platforms.prefix(size == .small ? 2 : 4))) { platform in
                            HStack(spacing: dp(4)) {
                                Circle()
                                    .fill(platform.isUp ? Color.hqGreen : platform.isDown ? Color.hqRed : Color.hqLabel3)
                                    .frame(width: dp(6), height: dp(6))
                                Text(platform.name)
                                    .font(Font.hq(.caption2))
                                    .foregroundStyle(Color.hqLabel2)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, dp(6))
                            .padding(.vertical, dp(4))
                            .background(Capsule().fill(Color.hqFill3))
                        }
                    }
                } else if let version = status.version, !version.isEmpty {
                    Text(status.versionWords)
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                        .padding(.horizontal, dp(8))
                        .padding(.vertical, dp(4))
                        .background(Capsule().fill(Color.hqFill3))
                }
            } else {
                Spacer(minLength: 0)
                if model.statusLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Text(up ? "Connected" : "Offline")
                        .font(Font.hq(.headline))
                        .foregroundStyle(Color.hqLabel2)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func statChip(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(Font.hq(.subheadline, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.hqLabel)
            Text(label)
                .font(Font.hq(.caption2))
                .foregroundStyle(Color.hqLabel2)
        }
    }
}

// MARK: - 10. Live Usage Overview Card (with Swift Charts sparkline)

struct FavoriteUsageCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize

    private var days: Int { tile.days ?? 7 }

    var body: some View {
        let _ = Theme.touch()
        let report = model.usageByDays[days]
        let title = tile.name.isEmpty ? "Usage" : tile.name

        VStack(alignment: .leading, spacing: dp(8)) {
            LiveCardHeader(symbol: "chart.bar.fill", tint: Color.hqTint, title: title) {
                Text("\(days)d")
                    .font(Font.hq(.caption2, weight: .semibold))
                    .foregroundStyle(Color.hqLabel2)
                    .padding(.horizontal, dp(6))
                    .padding(.vertical, dp(2))
                    .background(Capsule().fill(Color.hqFill3))
            }

            if let report {
                let hasCost = (report.cost ?? 0) > 0.004
                HStack(alignment: .firstTextBaseline, spacing: size == .small ? dp(10) : dp(14)) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(UsageFormat.compact(report.tokens))
                            .font(Font.hq(.title3, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text("tokens")
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqLabel2)
                    }
                    if hasCost, let cost = report.cost {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(UsageFormat.cost(cost))
                                .font(Font.hq(.subheadline, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Color.hqLabel)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Text("est. cost")
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqLabel2)
                        }
                    }
                    if (!hasCost || size != .small), let sessions = report.sessions, sessions > 0 {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(UsageFormat.compact(sessions))
                                .font(Font.hq(.subheadline, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(Color.hqLabel)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Text("chats")
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqLabel2)
                        }
                    }
                }

                Spacer(minLength: 0)

                if !report.daily.isEmpty {
                    let bars = Array(report.daily.suffix(size == .small ? 7 : 14))
                    Chart(bars) { day in
                        BarMark(x: .value("Day", day.id), y: .value("Tokens", day.tokens))
                            .foregroundStyle(Color.hqTint.gradient)
                            .cornerRadius(dp(4))
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis(.hidden)
                    .frame(height: size.rowSpan > 1 ? dp(90) : dp(42))
                    .accessibilityHidden(true)
                }
            } else {
                Spacer(minLength: 0)
                if model.usageLoadingDays.contains(days) {
                    ProgressView().controlSize(.small)
                } else {
                    Text(model.isGatewayOnline ? "No usage data yet." : "Offline")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - 11. Live Approvals & Questions Card

struct FavoriteApprovalsCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var onOpenBot: (String) -> Void

    var body: some View {
        let _ = Theme.touch()
        let items = model.openApprovals()
        let title = tile.name.isEmpty ? "Approvals" : tile.name

        VStack(alignment: .leading, spacing: dp(8)) {
            LiveCardHeader(
                symbol: items.isEmpty ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
                tint: items.isEmpty ? Color.hqGreen : Color.hqOrange,
                title: title
            ) {
                if !items.isEmpty {
                    Text("\(items.count)")
                        .font(Font.hq(.caption, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.hqOrange)
                        .padding(.horizontal, dp(8))
                        .padding(.vertical, dp(2))
                        .background(Capsule().fill(Color.hqOrange.opacity(0.12)))
                }
            }

            if let first = items.first {
                VStack(alignment: .leading, spacing: dp(6)) {
                    HStack(spacing: dp(8)) {
                        if let profile = first.profile {
                            HeadImage(raw: first.head, profile: profile, size: HQFont.scaled(22))
                                .frame(width: HQFont.scaled(22), height: HQFont.scaled(22))
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(first.title)
                                .font(Font.hq(.footnote, weight: .semibold))
                                .foregroundStyle(Color.hqLabel)
                                .lineLimit(size == .small ? 2 : 1)
                            Text(first.detail)
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqLabel2)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)

                    if first.isApproval {
                        HStack(spacing: dp(8)) {
                            Button { model.answerApproval(first.id, choice: .once, expectedDigest: first.approvalDigest) } label: {
                                Label("Allow", systemImage: "checkmark")
                                    .font(Font.hq(.caption, weight: .semibold))
                                    .foregroundStyle(Color.hqOnTintFill)
                                    .padding(.horizontal, dp(10))
                                    .padding(.vertical, dp(6))
                                    .frame(maxWidth: .infinity)
                                    .background(RoundedRectangle(cornerRadius: dp(10), style: .continuous).fill(Color.hqTintFill))
                            }
                            .buttonStyle(.plain)
                            .disabled(first.answering)

                            Button { model.answerApproval(first.id, choice: .deny, expectedDigest: first.approvalDigest) } label: {
                                Text("Deny")
                                    .font(Font.hq(.caption, weight: .semibold))
                                    .foregroundStyle(Color.hqRed)
                                    .padding(.horizontal, dp(10))
                                    .padding(.vertical, dp(6))
                                    .frame(maxWidth: .infinity)
                                    .background(RoundedRectangle(cornerRadius: dp(10), style: .continuous).fill(Color.hqFill3))
                            }
                            .buttonStyle(.plain)
                            .disabled(first.answering)
                        }
                    } else if let profile = first.profile {
                        Button { onOpenBot(profile) } label: {
                            Label("Answer Question", systemImage: "bubble.left.fill")
                                .font(Font.hq(.caption, weight: .semibold))
                                .foregroundStyle(Color.hqTintText)
                                .padding(.horizontal, dp(10))
                                .padding(.vertical, dp(6))
                                .frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: dp(10), style: .continuous).fill(Color.hqFill3))
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text("No Approvals Waiting")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    Text("Tool permissions and bot questions show here for one-tap answers.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - 12. Live Active Runs & Subagents Card

struct FavoriteActiveRunsCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var onOpenBot: (String) -> Void

    private var maxItems: Int {
        switch size {
        case .small: 2
        case .wide, .banner: 4
        case .tallCard: 6
        case .large, .extraLarge: 8
        case .mini: 1
        }
    }

    var body: some View {
        let _ = Theme.touch()
        let runs = model.activeRunItems()
        let title = tile.name.isEmpty ? "Active Now" : tile.name

        VStack(alignment: .leading, spacing: dp(8)) {
            LiveCardHeader(symbol: "bolt.horizontal.circle.fill", tint: runs.isEmpty ? Color.hqLabel2 : Color.hqTint, title: title) {
                if !runs.isEmpty {
                    HStack(spacing: dp(6)) {
                        ProgressView().controlSize(.mini)
                        Text("\(runs.count)")
                            .font(Font.hq(.caption, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.hqTintText)
                    }
                }
            }

            if runs.isEmpty {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text("All Quiet")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    Text("Running bots and background helpers stream live here.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: dp(6)) {
                    ForEach(Array(runs.prefix(maxItems))) { run in
                        Button { onOpenBot(run.profile) } label: {
                            HStack(spacing: dp(8)) {
                                HeadImage(raw: run.head, profile: run.profile, size: HQFont.scaled(22))
                                    .frame(width: HQFont.scaled(22), height: HQFont.scaled(22))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(run.title)
                                        .font(Font.hq(.footnote, weight: .semibold))
                                        .foregroundStyle(Color.hqLabel)
                                        .lineLimit(1)
                                    Text(run.detail)
                                        .font(Font.hq(.caption2))
                                        .foregroundStyle(Color.hqTintText)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 2)
                                if run.isSubagent && size != .small {
                                    Text("Helper")
                                        .font(Font.hq(.caption2, weight: .medium))
                                        .foregroundStyle(Color.hqLabel2)
                                        .padding(.horizontal, dp(6))
                                        .padding(.vertical, dp(2))
                                        .background(Capsule().fill(Color.hqFill3))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - 13. Live Inline Ask / Quick Chat Card

struct FavoriteInlineAskCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var dimmed: Bool
    var onOpenChat: (String) -> Void
    @State private var draft = ""

    var body: some View {
        let _ = Theme.touch()
        let profile = tile.bot ?? model.bots.first?.id ?? "default"
        let bot = model.bot(profile)
        let botName = bot?.name ?? tile.botName ?? "Hermes"
        let title = tile.name.isEmpty ? "Ask \(botName)" : tile.name
        let state = model.inlineAskByTile[tile.id]

        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(spacing: dp(8)) {
                HeadImage(raw: bot?.head, profile: profile, size: HQFont.scaled(24))
                    .frame(width: HQFont.scaled(24), height: HQFont.scaled(24))
                Text(title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                if state == nil && size != .small {
                    Text("· replies inline")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if state?.sending == true {
                    ProgressView().controlSize(.mini)
                } else if state != nil {
                    Button { model.clearInlineAsk(tileId: tile.id) } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Reply")
                }
            }

            if let state {
                if state.sending {
                    Text("“\(state.prompt)”")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                    Text("\(botName) is thinking…")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqTintText)
                } else if let error = state.error {
                    Text(error)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                        .lineLimit(2)
                } else if let reply = state.reply {
                    Text(reply)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(size.rowSpan > 1 ? 6 : 2)
                }
                Spacer(minLength: 0)
                HStack(spacing: dp(8)) {
                    Button { onOpenChat(profile) } label: {
                        Label("Open Chat", systemImage: "arrow.up.forward")
                            .font(Font.hq(.caption, weight: .semibold))
                            .foregroundStyle(Color.hqTintText)
                            .padding(.horizontal, dp(10))
                            .padding(.vertical, dp(6))
                            .background(Capsule().fill(Color.hqFill3))
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 0)
                }
            } else {
                Spacer(minLength: 0)
                HStack(spacing: dp(6)) {
                    TextField("Ask \(botName) anything…", text: $draft)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel)
                        .submitLabel(.send)
                        .onSubmit { submit(profile: profile, botName: botName) }
                        .padding(.horizontal, dp(10))
                        .padding(.vertical, dp(8))
                        .background(RoundedRectangle(cornerRadius: dp(10), style: .continuous).fill(Color.hqFill3))
                        .disabled(dimmed)
                    Button { submit(profile: profile, botName: botName) } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(Font.hq(.title3))
                            .foregroundStyle(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.hqLabel3 : Color.hqTint)
                    }
                    .buttonStyle(.plain)
                    .disabled(dimmed || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send to \(botName)")
                }
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(dimmed ? 0.4 : 1)
    }

    private func submit(profile: String, botName: String) {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        draft = ""
        model.sendInlineAsk(tileId: tile.id, profile: profile, botName: botName, prompt: prompt)
    }
}

// MARK: - 14. Live Browser & Screen Peek Card

struct FavoriteLivePeekCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var onOpenBrowser: (String) -> Void
    var onOpenScreen: (String) -> Void

    var body: some View {
        let _ = Theme.touch()
        let active = model.livePeekItems()
        let lead = tile.bot.flatMap { model.bot($0) } ?? model.bots.first
        let title = tile.name.isEmpty ? "Browser & Screen" : tile.name

        let tealTint = Color(uiColor: QuickTileLook.color(.teal))
        VStack(alignment: .leading, spacing: dp(8)) {
            LiveCardHeader(symbol: "display", tint: active.isEmpty ? Color.hqLabel2 : tealTint, title: title) {
                if !active.isEmpty {
                    Text("Live")
                        .font(Font.hq(.caption2, weight: .bold))
                        .foregroundStyle(tealTint)
                        .padding(.horizontal, dp(8))
                        .padding(.vertical, dp(2))
                        .background(Capsule().fill(tealTint.opacity(0.12)))
                } else if let lead, size != .small {
                    Text(lead.name)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                }
            }

            if let first = active.first {
                HStack(spacing: dp(8)) {
                    HeadImage(raw: first.head, profile: first.profile, size: HQFont.scaled(24))
                        .frame(width: HQFont.scaled(24), height: HQFont.scaled(24))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(first.botName)
                            .font(Font.hq(.footnote, weight: .semibold))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(1)
                        Text(first.browserLine ?? "Using its screen")
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button {
                        if first.usingComputer { onOpenScreen(first.profile) } else { onOpenBrowser(first.profile) }
                    } label: {
                        Text("Watch")
                            .font(Font.hq(.caption, weight: .semibold))
                            .foregroundStyle(Color.hqOnTintFill)
                            .padding(.horizontal, dp(10))
                            .padding(.vertical, dp(6))
                            .background(Capsule().fill(Color.hqTintFill))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                if let lead, size != .small {
                    HStack(spacing: dp(8)) {
                        Button { onOpenBrowser(lead.id) } label: {
                            Label("Watch Browser", systemImage: "safari.fill")
                                .font(Font.hq(.caption, weight: .semibold))
                                .foregroundStyle(Color.hqLabel)
                                .padding(.horizontal, dp(10))
                                .padding(.vertical, dp(6))
                                .frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: dp(10), style: .continuous).fill(Color.hqFill3))
                        }
                        .buttonStyle(.plain)
                        Button { onOpenScreen(lead.id) } label: {
                            Label("Bot Screen", systemImage: "display")
                                .font(Font.hq(.caption, weight: .semibold))
                                .foregroundStyle(Color.hqLabel)
                                .padding(.horizontal, dp(10))
                                .padding(.vertical, dp(6))
                                .frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: dp(10), style: .continuous).fill(Color.hqFill3))
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Text("No active browser or screen sessions.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                }
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - 15. Live Proactivity Card

// [proactivity-080] One row layout for every kind of item: icon, title, a "why or when" line, and one named action
// (Start, Done, Helpful, Open). Tapping a row opens the bot's chat at its newest deck, not the web page. "Not This" is
// in each row's long-press menu on every tile size. The header turns orange only when something waits on you.
struct FavoriteProactivityCard: View {
    var tile: QuickTile
    var model: FavoritesLiveModel
    var size: QuickTileSize
    var dimmed: Bool
    var editing: Bool = false
    var maxRowsOverride: Int? = nil
    var onOpenProactivity: (String) -> Void
    var onOpenSettings: (String) -> Void
    var onStartTask: (String, ProactiveDeckCards.Task) -> Void
    var onCheckIn: (String) -> Void
    var onTurnOn: (String) -> Void
    /// [proactivity-080] Opens the bot's chat at its newest deck. Nil (previews): rows open the Proactivity page.
    var onOpenChat: ((String) -> Void)? = nil
    /// [proactivity-080] A short notice after Not This ("Hidden · Fewer like this", maybe with Undo).
    var onNotice: ((Notice) -> Void)? = nil

    /// [proactivity-080] What the card asks its page to say.
    struct Notice {
        var words: String
        var action: (title: String, run: () -> Void)?
    }

    enum Entry: Identifiable {
        case task(ProactiveDeckCards.Task)
        case find(ProactivityBeta.Find)
        case loop(ProactivityBeta.OpenLoop)

        var id: String {
            switch self {
            case .task(let t): "task:\(t.id)"
            case .find(let f): "find:\(f.id)"
            case .loop(let l): "loop:\(l.id)"
            }
        }
    }

    /// [proactivity-080] A row's one action, named in words (the old lone checkmark meant either Helpful or Done).
    enum RowAction: Equatable {
        case start, done, helpful, open

        var title: String {
            switch self {
            case .start: "Start"
            case .done: "Done"
            case .helpful: "Helpful"
            case .open: "Open"
            }
        }
    }

    enum RowTone: Equatable { case waiting, info, overdue, quiet }

    /// [proactivity-080] Everything a row draws, worked out once so every kind of item shares one layout.
    struct RowLook: Equatable {
        var symbol: String
        var tone: RowTone
        var title: String
        /// Why it is here, or when it is due.
        var detail: String?
        var action: RowAction
    }

    static func look(_ entry: Entry, zone: TimeZone = .current, now: Date = Date()) -> RowLook {
        switch entry {
        case .task(let task):
            let why = task.source ?? task.pitch
            return RowLook(symbol: ProactiveDeckCards.glyph(for: task.icon), tone: .waiting, title: task.title,
                           detail: why.isEmpty ? nil : why, action: .start)
        case .find(let find):
            return RowLook(symbol: find.symbol, tone: find.urgent ? .waiting : .info, title: find.title,
                           detail: findDetail(find), action: find.hasDraft ? .open : (find.isSaidInChat ? .helpful : .done))
        case .loop(let loop):
            let overdue = loop.isOverdue(now: now)
            let when = loop.subtitle(now: now, zone: zone)
            return RowLook(symbol: overdue ? "exclamationmark.circle" : "circle", tone: overdue ? .overdue : .quiet,
                           title: loop.title, detail: (when?.isEmpty ?? true) ? nil : when, action: .done)
        }
    }

    static func findDetail(_ find: ProactivityBeta.Find) -> String {
        if find.urgent { return "Time-sensitive" }
        if find.isSaidInChat { return "Sent to chat" }
        if let why = find.why, !why.isEmpty { return why }
        if !find.summary.isEmpty { return find.summary }
        return "Waiting for you"
    }

    /// [proactivity-080] The usage metric, the same words as the Settings page: "Nudges Today" (against Extra Nudges a
    /// Day; today's count, which resets at the plugin's local midnight) when finds go to chat, else "Suggestions Today".
    /// Shown and spoken with the same words.
    static func usageMetric(_ status: ProactivityBeta.Status) -> (label: String, value: String) {
        (ProactivityBeta.usageTodayLabel(status), ProactivityBeta.messagesTodayWords(status))
    }

    /// [proactivity-080] The header's color: orange only while something waits on you.
    enum HeaderTone: Equatable { case muted, busy, waiting }

    static func headerTone(enabled: Bool, checking: Bool, waiting: Int) -> HeaderTone {
        guard enabled else { return .muted }
        if checking { return .busy }
        return waiting > 0 ? .waiting : .muted
    }

    static func waitingCount(_ overview: ProactivityBeta.Overview) -> Int {
        max(overview.status.waiting, overview.pendingTasks.count + overview.waitingFinds.count)
    }

    static func visibleLimit(for total: Int, size: QuickTileSize) -> Int {
        guard total > 0 else { return 0 }
        switch size {
        case .mini, .small: return 1
        case .wide, .banner: return min(total, 3)
        case .tallCard, .large, .extraLarge: return min(total, 5)
        }
    }

    static func entries(from overview: ProactivityBeta.Overview) -> [Entry] {
        var out: [Entry] = []
        out.append(contentsOf: overview.pendingTasks.map(Entry.task))
        out.append(contentsOf: overview.waitingFinds.map(Entry.find))
        out.append(contentsOf: overview.openLoops.map(Entry.loop))
        return out
    }

    private var isNarrow: Bool { size == .small || size == .tallCard }

    var body: some View {
        let _ = Theme.touch()
        let profile = model.resolvedProactivityProfile(for: tile.bot)
        let botName = model.botName(profile)
        let phase = model.proactivityPhase(for: profile)
        let busy = model.proactivityBusyProfiles.contains(profile)
        let title = tile.name.isEmpty ? "Proactivity" : tile.name
        let showBotDetail = !isNarrow && ((tile.bot?.isEmpty == false) || model.bots.filter { !$0.hidden }.count > 1)
        let detail = showBotDetail ? botName : nil

        VStack(alignment: .leading, spacing: dp(6)) {
            header(title: title, detail: detail, phase: phase, busy: busy)

            switch phase {
            case .loading:
                Spacer(minLength: 0)
                HStack(spacing: dp(8)) {
                    ProgressView().controlSize(.small)
                    Text("Checking Proactivity…")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)

            case .notInstalled:
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text("Not Installed")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    Text("Install Proactivity in Settings for morning check-ins and open items.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                if size != .small && !dimmed {
                    Button { onOpenSettings(profile) } label: {
                        Label("Set Up Proactivity", systemImage: ProactivityBeta.symbol)
                            .font(Font.hq(.caption, weight: .semibold))
                            .foregroundStyle(Color.hqTintText)
                            .padding(.horizontal, dp(10))
                            .padding(.vertical, dp(6))
                            .frame(maxWidth: .infinity)
                            .background(RoundedRectangle(cornerRadius: dp(10), style: .continuous).fill(Color.hqFill3))
                    }
                    .buttonStyle(.plain)
                }

            case .failed(let message):
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text(model.isGatewayOnline ? "Couldn’t load" : "Offline")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    Text(model.isGatewayOnline ? message : "Connect to check Proactivity status.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)

            case .ready(let overview):
                if !overview.status.enabled {
                    offBody(profile: profile, botName: botName, busy: busy)
                } else if size == .small {
                    smallReadyBody(overview: overview, profile: profile, busy: busy)
                } else {
                    expandedReadyBody(overview: overview, profile: profile, busy: busy)
                }
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(dimmed ? 0.4 : 1)
        .allowsHitTesting(!editing)
    }

    @ViewBuilder
    private func header(title: String, detail: String?, phase: FavoritesLiveModel.ProactivityPhase, busy: Bool) -> some View {
        let tint: Color = {
            guard case .ready(let overview) = phase else { return Color.hqLabel2 }
            switch Self.headerTone(enabled: overview.status.enabled, checking: overview.status.checkingInNow || busy,
                                   waiting: Self.waitingCount(overview)) {
            case .muted: return Color.hqLabel2
            case .busy: return Color.hqTint
            case .waiting: return Color.hqOrange
            }
        }()

        LiveCardHeader(symbol: ProactivityBeta.symbol, tint: tint, title: title, detail: detail) {
            if case .ready(let overview) = phase {
                let status = overview.status
                let waiting = Self.waitingCount(overview)
                HStack(spacing: dp(6)) {
                    if !model.isGatewayOnline {
                        Text("Cached")
                            .font(Font.hq(.caption2, weight: .medium))
                            .foregroundStyle(Color.hqLabel2)
                            .padding(.horizontal, dp(6))
                            .padding(.vertical, dp(2))
                            .background(Capsule().fill(Color.hqFill3))
                    }
                    if status.checkingInNow || busy {
                        ProgressView().controlSize(.mini)
                    } else if !status.enabled {
                        Text("Off")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .foregroundStyle(Color.hqLabel2)
                            .padding(.horizontal, dp(8))
                            .padding(.vertical, dp(2))
                            .background(Capsule().fill(Color.hqFill3))
                    } else if waiting > 0 && size != .small {
                        Text("\(waiting)")
                            .font(Font.hq(.caption, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.hqOrange)
                            .padding(.horizontal, dp(8))
                            .padding(.vertical, dp(2))
                            .background(Capsule().fill(Color.hqOrange.opacity(0.12)))
                            .accessibilityLabel("\(waiting) waiting")
                    } else if status.openLoops > 0 && size != .small {
                        Text(isNarrow ? "\(status.openLoops)" : "\(status.openLoops) open")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.hqLabel2)
                            .padding(.horizontal, dp(8))
                            .padding(.vertical, dp(2))
                            .background(Capsule().fill(Color.hqFill3))
                    } else if status.quietHoursActive {
                        Image(systemName: "moon.fill")
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqLabel2)
                            .accessibilityLabel("Quiet hours")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func offBody(profile: String, botName: String, busy: Bool) -> some View {
        Spacer(minLength: 0)
        VStack(alignment: .leading, spacing: dp(4)) {
            Text("Proactivity Is Off")
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
            Text("Nothing is read, noted, or sent for \(botName).")
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(2)
        }
        Spacer(minLength: 0)
        if size != .small && !dimmed {
            Button { onTurnOn(profile) } label: {
                Label(busy ? "Turning On…" : "Turn On", systemImage: ProactivityBeta.symbol)
                    .font(Font.hq(.caption, weight: .semibold))
                    .foregroundStyle(Color.hqOnTintFill)
                    .padding(.horizontal, dp(10))
                    .padding(.vertical, dp(6))
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: dp(10), style: .continuous).fill(Color.hqTintFill))
            }
            .buttonStyle(.plain)
            .disabled(busy)
        }
    }

    @ViewBuilder
    private func smallReadyBody(overview: ProactivityBeta.Overview, profile: String, busy: Bool) -> some View {
        let status = overview.status
        let waiting = Self.waitingCount(overview)
        let items = Self.entries(from: overview)
        let line = statusLine(status, busy: busy)

        if waiting > 0 {
            HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                Text("\(waiting)")
                    .font(Font.hq(.title2, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.hqOrange)
                Text("waiting")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqOrange)
            }
        } else if status.openLoops > 0 {
            HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                Text("\(status.openLoops)")
                    .font(Font.hq(.title2, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.hqLabel)
                Text("open")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
        } else {
            HStack(spacing: dp(6)) {
                Image(systemName: status.checkingInNow || busy ? ProactivityBeta.symbol : "checkmark.circle.fill")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(status.checkingInNow || busy ? Color.hqTint : Color.hqGreen)
                    .accessibilityHidden(true)
                Text(status.checkingInNow || busy ? "Checking in…" : "All Caught Up")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
            }
        }

        // The first item: its title opens the chat, and its long-press menu has Not This, as on larger tiles.
        if let first = items.first {
            Button { openChat(profile) } label: {
                Text(Self.look(first).title)
                    .font(Font.hq(.caption, weight: .medium))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(NotThisMenu(enabled: !dimmed) { notThis(first, profile: profile) })
        }

        Spacer(minLength: 0)

        Text(line.text)
            .font(Font.hq(.caption2))
            .foregroundStyle(line.color)
            .lineLimit(2)
    }

    @ViewBuilder
    private func expandedReadyBody(overview: ProactivityBeta.Overview, profile: String, busy: Bool) -> some View {
        let status = overview.status
        let items = Self.entries(from: overview)
        let baseLimit = Self.visibleLimit(for: items.count, size: size)
        let limit = maxRowsOverride.map { min(baseLimit, $0) } ?? baseLimit
        let line = statusLine(status, busy: busy)
        let checking = status.checkingInNow || busy
        let zone = ProactivityBeta.gatewayZone(status)
        let showsStatStrip = size.rowSpan > 1 && !isNarrow
        let metric = Self.usageMetric(status)

        Text(line.text)
            .font(Font.hq(.caption))
            .foregroundStyle(line.color)
            .lineLimit(1)

        if showsStatStrip {
            statStrip(overview: overview, metric: metric)
        }

        if items.isEmpty {
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: dp(8)) {
                Image(systemName: checking ? ProactivityBeta.symbol : "checkmark.circle.fill")
                    .font(Font.hq(.title3))
                    .foregroundStyle(checking ? Color.hqTint : Color.hqGreen)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(checking ? "Checking in right now" : "All Caught Up")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    Text(emptyDetail(status: status, checking: checking))
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        } else {
            VStack(alignment: .leading, spacing: dp(6)) {
                ForEach(Array(items.prefix(limit))) { entry in
                    entryRow(entry, profile: profile, zone: zone)
                }
            }
            Spacer(minLength: 0)
        }

        let overflow = max(0, items.count - limit)
        HStack(spacing: dp(8)) {
            if overflow > 0 {
                Text("+\(overflow) more")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
            } else if !showsStatStrip && !status.isObserveOnly {
                Text("\(metric.label) · \(metric.value)")
                    .font(Font.hq(.caption2))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
            } else {
                Text(ProactivityBeta.chatsScannedWords(status.lastCheckAt))
                    .font(Font.hq(.caption2))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if !dimmed {
                Button { onCheckIn(profile) } label: {
                    HStack(spacing: dp(4)) {
                        Image(systemName: ProactivityBeta.symbol)
                            .font(Font.hq(.caption2, weight: .semibold))
                        Text(checking ? "Checking…" : (isNarrow ? "Check In" : "Check In Now"))
                            .font(Font.hq(.caption, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(checking ? Color.hqLabel2 : Color.hqTintText)
                    .padding(.horizontal, dp(10))
                    .padding(.vertical, dp(6))
                    .background(Capsule().fill(Color.hqFill3))
                }
                .buttonStyle(.plain)
                .disabled(checking)
                .accessibilityLabel("Check In Now")
            }
        }
    }

    private func statStrip(overview: ProactivityBeta.Overview, metric: (label: String, value: String)) -> some View {
        let status = overview.status
        let waiting = Self.waitingCount(overview)
        let open = max(status.openLoops, overview.openLoops.count)
        return HStack(spacing: dp(6)) {
            statPill("\(waiting) waiting", highlighted: waiting > 0)
            statPill("\(open) open", highlighted: false)
            if !status.isObserveOnly {
                statPill("\(metric.label) · \(metric.value)", highlighted: false)
                    .accessibilityLabel("\(metric.label), \(metric.value)")
            }
        }
    }

    private func statPill(_ text: String, highlighted: Bool) -> some View {
        Text(text)
            .font(Font.hq(.caption2, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(highlighted ? Color.hqOrange : Color.hqLabel2)
            .padding(.horizontal, dp(8))
            .padding(.vertical, dp(2))
            .background(Capsule().fill(highlighted ? Color.hqOrange.opacity(0.12) : Color.hqFill3))
            .lineLimit(1)
    }

    private func toneColor(_ tone: RowTone) -> Color {
        switch tone {
        case .waiting: Color.hqOrange
        case .info: Color.hqTint
        case .overdue: Color.hqRed
        case .quiet: Color.hqLabel3
        }
    }

    /// [proactivity-080] The one row: icon, title, why/when line, one action; tap opens the chat; Not This on long press.
    @ViewBuilder
    private func entryRow(_ entry: Entry, profile: String, zone: TimeZone) -> some View {
        let look = Self.look(entry, zone: zone)
        let acting = actingKey(entry).map { model.proactivityActingItems.contains($0) } ?? false
        let color = toneColor(look.tone)
        HStack(spacing: dp(8)) {
            RoundedRectangle(cornerRadius: dp(6), style: .continuous)
                .fill(color.opacity(0.18))
                .frame(width: HQFont.scaled(22), height: HQFont.scaled(22))
                .overlay {
                    Image(systemName: look.symbol)
                        .font(Font.hq(.caption2, weight: .semibold))
                        .foregroundStyle(color)
                }
                .accessibilityHidden(true)

            Button { openChat(profile) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(look.title)
                        .font(Font.hq(.footnote, weight: .semibold))
                        .foregroundStyle(acting ? Color.hqLabel2 : Color.hqLabel)
                        .strikethrough(acting, color: Color.hqLabel3)
                        .lineLimit(1)
                    if let detail = look.detail {
                        Text(detail)
                            .font(Font.hq(.caption2))
                            .foregroundStyle(look.tone == .overdue ? Color.hqRed : Color.hqLabel2)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the chat")

            if !dimmed {
                Button { run(look.action, entry: entry, profile: profile) } label: {
                    Text(look.action.title)
                        .font(Font.hq(.caption2, weight: .semibold))
                        .foregroundStyle(look.action == .start ? Color.hqOnTintFill : Color.hqTintText)
                        .padding(.horizontal, dp(10))
                        .padding(.vertical, dp(4))
                        .background(Capsule().fill(look.action == .start ? Color.hqTintFill : Color.hqFill3))
                }
                .buttonStyle(.plain)
                .disabled(acting)
                .accessibilityLabel("\(look.action.title) \(look.title)")
            }
        }
        .modifier(NotThisMenu(enabled: !dimmed) { notThis(entry, profile: profile) })
    }

    private func actingKey(_ entry: Entry) -> String? {
        switch entry {
        case .task: nil
        case .find(let f): "find:\(f.id)"
        case .loop(let l): "loop:\(l.id)"
        }
    }

    private func openChat(_ profile: String) {
        if let onOpenChat { onOpenChat(profile) } else { onOpenProactivity(profile) }
    }

    private func run(_ action: RowAction, entry: Entry, profile: String) {
        switch (action, entry) {
        case (.start, .task(let task)): onStartTask(profile, task)
        case (.done, .loop(let loop)): model.resolveProactiveLoop(loop.id, profile: profile)
        case (.done, .find(let find)), (.helpful, .find(let find)): model.acceptProactiveFind(find.id, profile: profile)
        default: onOpenProactivity(profile)
        }
    }

    /// [proactivity-080] Not This: an offered task is hidden (Undo for 5 seconds when the plugin can take it back), a
    /// find dismissed, an open item dropped. A find or open item says it is gone only once the plugin has taken it,
    /// says so plainly when it did not, and says nothing when the row was already being acted on (nothing was sent).
    private func notThis(_ entry: Entry, profile: String) {
        switch entry {
        case .task(let task):
            let canUndo = model.hideProactiveTask(task.id, profile: profile)
            let model = model, onNotice = onNotice
            let undo: (title: String, run: () -> Void)? = canUndo ? (ProactivityBeta.undoTitle, {
                model.undoHideProactiveTask(task.id, profile: profile) { restored in
                    if !restored { onNotice?(Notice(words: ProactivityBeta.undoFailedWords, action: nil)) }
                }
            }) : nil
            onNotice?(Notice(words: ProactivityBeta.hiddenWords, action: undo))
        case .find(let find):
            let onNotice = onNotice
            model.dismissProactiveFind(find.id, profile: profile) { done in
                onNotice?(Notice(words: done ? ProactivityBeta.hiddenWords : ProactivityBeta.notThisFailedWords, action: nil))
            }
        case .loop(let loop):
            let onNotice = onNotice
            model.dropProactiveLoop(loop.id, profile: profile) { done in
                onNotice?(Notice(words: done ? ProactivityBeta.removedFromOpenItemsWords : ProactivityBeta.notThisFailedWords, action: nil))
            }
        }
    }

    private func emptyDetail(status: ProactivityBeta.Status, checking: Bool) -> String {
        if checking { return "Looking across chats, tasks, and connected apps." }
        if status.lastCheckAt != nil {
            return "\(ProactivityBeta.chatsScannedWords(status.lastCheckAt)). Nothing waiting on you."
        }
        return "Offered tasks, finds, and open items appear here."
    }

    /// [proactivity-080] The card's one status line, in the Settings headline's order and words: a timer Hermes would
    /// not set, checking in, paused, keeping track quietly, only on the Proactivity page, quiet hours, the next
    /// check-in, heads-ups only.
    private func statusLine(_ status: ProactivityBeta.Status, busy: Bool) -> (text: String, color: Color) {
        if let problem = ProactivityBeta.scheduleProblem(status) {
            return (ProactivityBeta.scheduleTroubleWords(problem), Color.hqOrange)
        }
        if status.checkingInNow || busy {
            return ("Checking in now…", Color.hqTintText)
        }
        if let paused = ProactivityBeta.pausedWords(status) {
            return (paused, Color.hqLabel2)
        }
        if status.isObserveOnly {
            return ("Keeping track quietly", Color.hqLabel2)
        }
        // [proactivity-080] Nothing is posted in chat, so no check-in is scheduled: the choice made, not a fault.
        if ProactivityBeta.pageOnly(status) {
            return (ProactivityBeta.pageOnlyTitle, Color.hqLabel2)
        }
        let next = ProactivityBeta.nextCheckinSummary(status)
        if status.quietHoursActive {
            let until = "Quiet until \(ProactivityBeta.clockWords(status.quietEnd))"
            if let next, !isNarrow { return ("\(until) · Next \(next)", Color.hqLabel2) }
            return (until, Color.hqLabel2)
        }
        if let next {
            return ("Next check-in \(next)", Color.hqLabel2)
        }
        // A heads-up-only setup is a choice, not a fault: said plainly, not in orange.
        if ProactivityBeta.headsUpsOnly(status) { return ("Heads-ups only", Color.hqLabel2) }
        return ("No check-in scheduled", Color.hqLabel2)
    }
}

/// [proactivity-080] "Not This" in a row's long-press menu, and as a VoiceOver action, on every tile size.
private struct NotThisMenu: ViewModifier {
    var enabled: Bool
    var action: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content
                .contextMenu {
                    Button { action() } label: { Label("Not This", systemImage: "hand.thumbsdown") }
                }
                .accessibilityAction(named: "Not This") { action() }
        } else {
            content
        }
    }
}
